import Foundation
import AVFoundation
import Vision

/// Local observations in the same top-left video coordinates and source seconds as PlayerBox.
/// Only the separately verified review track may supply the focus player.
enum RinkPlayerDetector {
    static let interval = 0.25

    /// Keep edits attached to the same path after a repeat scan. A single
    /// crossing cannot transfer an ID. Each prior ID is awarded at most once.
    static func reusingIDs(_ fresh: [RinkToken], from previous: [RinkToken]) -> [RinkToken] {
        guard !fresh.isEmpty, !previous.isEmpty else { return fresh }
        var candidates: [(new: Int, old: Int, score: Double)] = []
        for (i, track) in fresh.enumerated() where track.role != .focus && track.role != .puck {
            guard let first = track.samples.first, let last = track.samples.last else { continue }
            for (j, old) in previous.enumerated() where old.role != .focus && old.role != .puck {
                guard let a = old.samples.first, let b = old.samples.last,
                      first.time <= b.time, last.time >= a.time else { continue }
                var k = 0, matched = 0, distance = 0.0
                for sample in track.samples {
                    guard let point = sample.point else { continue }
                    while k < old.samples.count && old.samples[k].time < sample.time - 0.13 { k += 1 }
                    guard k < old.samples.count else { break }
                    if k + 1 < old.samples.count &&
                        abs(old.samples[k+1].time - sample.time) < abs(old.samples[k].time - sample.time) { k += 1 }
                    guard abs(old.samples[k].time - sample.time) <= 0.13,
                          let other = old.samples[k].point else { continue }
                    let error = hypot((point.x - other.x)/0.018, (point.y - other.y)/0.030)
                    if error <= 1 { matched += 1; distance += error }
                    k += 1
                }
                guard matched >= 2, matched * 3 >= min(track.samples.count,old.samples.count) * 2 else { continue }
                candidates.append((i, j, Double(matched) - 0.5 * distance))
            }
        }
        var result = fresh
        var used = Set<UUID>(), assigned = Set<Int>()
        for match in candidates.sorted(by: { $0.score > $1.score }) {
            let id = previous[match.old].id
            guard !assigned.contains(match.new), !used.contains(id) else { continue }
            result[match.new].id = id
            assigned.insert(match.new)
            used.insert(id)
        }
        return result
    }

    static func detect(url: URL, start: Double, end: Double, color: JerseyColor,
                       focus: [PlayerBox], progress: @escaping @Sendable (Double) -> Void) async throws -> [RinkToken] {
        try Task.checkCancellation()
        let asset = try await AnalysisMedia.asset(url)
        let duration = try await asset.load(.duration).seconds
        let stop = min(end, duration)
        guard start.isFinite, end.isFinite, duration.isFinite, start >= 0, stop > start else {
            throw ShiftDetectionError.clip
        }
        let target = ReviewTrack(boxes: focus)
        var linker = Linker()
        var background: Background?
        try await ShiftDetector.read(movie: asset, from: start, to: stop, step: interval,
                                     resolution: 1920, progress: progress) { image, time in
            guard time < stop else { return true }
            let current = Background(image)
            let motion = current?.motion(from: background)
            background = current
            let time = max(start, time)
            let people = try observations(image, color: color, focus: target.rect(at: time))
            linker.add(people, time: time, drift: motion?.drift ?? .zero, cut: motion?.cut ?? false)
            return true
        }
        try Task.checkCancellation()
        return linker.tokens(minimum: stop-start < 0.5 ? 1 : 2)
    }

    static func observations(_ image: CGImage, color: JerseyColor, focus: CGRect?) throws -> [Observation] {
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        var boxes = (request.results ?? []).filter { $0.confidence >= 0.45 }
            .map { ShiftDetector.flipY($0.boundingBox).intersection(ShiftDetector.unit) }
        if image.width >= 1000 && (boxes.count < 8 || boxes.allSatisfy({ $0.height < 0.22 })) {
            boxes = try ShiftDetector.rinkPeople(image, initial: boxes)
        }
        let w = Double(image.width), h = Double(image.height)
        let scale = CGAffineTransform(scaleX: w, y: h)
        return skaterBoxes(boxes, focus: focus, width: w, height: h).compactMap { box in
            guard let crop = image.cropping(to: box.applying(scale).integral) else { return nil }
            return Observation(crop, rect: box, color: color)
        }
    }

    // Ignore bodies cut off at the skates and duplicate detections on tile seams.
    static func skaterBoxes(_ boxes: [CGRect], focus: CGRect?, width: Double, height: Double) -> [CGRect] {
        var kept: [CGRect] = []
        for b in boxes.sorted(by: { $0.height > $1.height }) {
            guard !b.isEmpty, b.maxY < 0.997, b.height * height >= 40, b.width * width >= 11,
                  (0.14...1.22).contains((b.width * width)/(b.height * height)) else { continue }
            if let f = focus {
                let sameCenter = abs(b.midX - f.midX) < 0.46 * max(b.width, f.width)
                let sameTop = abs(b.minY - f.minY) < 0.19 * max(b.height, f.height)
                let sameFeet = abs(b.maxY - f.maxY) < 0.17 * max(b.height, f.height)
                if ShiftDetector.overlap(b, f) > 0.43 || (sameCenter && (sameTop || sameFeet)) { continue }
            }
            if kept.contains(where: {
                ShiftDetector.overlap($0, b) >= 0.48 ||
                (abs($0.midX - b.midX) < 0.38 * $0.width && abs($0.maxY - b.maxY) < 0.14 * $0.height)
            }) { continue }
            kept.append(b)
            if kept.count == 24 { break }
        }
        return kept
    }

    /// Small images keep the cost of appearance and camera estimates independent of the movie size.
    private static func rgb(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: 4*width, space: space,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: 4*width*height))
    }

    struct Observation {
        let rect: CGRect
        let role: RinkRole
        let shirt: SIMD3<Double>
        let helmet: SIMD3<Double>
        var foot: CGPoint { CGPoint(x: rect.midX, y: rect.maxY) }

        init(rect: CGRect, role: RinkRole, shirt: SIMD3<Double>, helmet: SIMD3<Double>) {
            self.rect = rect
            self.role = role
            self.shirt = shirt
            self.helmet = helmet
        }

        init?(_ image: CGImage, rect: CGRect, color: JerseyColor) {
            guard let pixels = rgb(image, width: 16, height: 32) else { return nil }
            var shirt = SIMD3<Double>.zero, helmet = SIMD3<Double>.zero
            var own = 0, light = 0, saturated = 0, dark = 0
            for y in 1...16 {
                for x in 4..<12 {
                    let k = (16*y+x)*4
                    let p = SIMD3(Double(pixels[k]), Double(pixels[k+1]), Double(pixels[k+2])) / 255
                    if y <= 5 { helmet += p; continue }
                    shirt += p
                    let chroma = p.max() - p.min()
                    if color.matches(red: p.x, green: p.y, blue: p.z) { own += 1 }
                    if p.max() > 0.46 && chroma < 0.21 * p.max() { light += 1 }
                    if chroma > 0.26 * p.max() && chroma > 0.06 { saturated += 1 }
                    if p.max() < 0.34 { dark += 1 }
                }
            }
            // Over 88 central shirt pixels, count white cloth in shade too.
            // A dark sweater by itself cannot distinguish navy from black.
            var team: RinkRole = .unknown
            if Self.striped(image) {
                team = .referee
            } else if color == .white {
                if light >= 40 { team = .teammate }
                else if light < 16 && (dark >= 36 || saturated >= 32) { team = .opponent }
            } else if color != .any {
                if own >= (color == .black ? 40 : 14) && light < 39 { team = .teammate }
                else if light >= 42 || (own < 5 && saturated >= 36) { team = .opponent }
            }
            self.init(rect: rect, role: team, shirt: shirt / 88, helmet: helmet / 40)
        }

        /// A referee shirt has vertical black and white stripes: across the
        /// torso, columns alternate between dark and light, and each column
        /// keeps its shade from chest to waist. Numbers and logos on a plain
        /// jersey do not, and coloured cloth is never counted as a stripe.
        static func striped(_ image: CGImage) -> Bool {
            let w = 32, h = 64
            guard image.width >= 18, image.height >= 40, let px = rgb(image, width: w, height: h) else { return false }
            let rows = Int(Double(h) * 0.24)..<Int(Double(h) * 0.50)
            let columns = Int(Double(w) * 0.24)..<Int(Double(w) * 0.76)
            var classes: [Int] = []   // 0 dark, 1 light, -1 mixed
            for x in columns {
                var dark = 0, light = 0
                for y in rows {
                    let k = (w*y+x)*4
                    let r = Double(px[k])/255, g = Double(px[k+1])/255, b = Double(px[k+2])/255
                    guard max(r,g,b) - min(r,g,b) < 0.17 else { continue }
                    let l = 0.3*r + 0.59*g + 0.11*b
                    if l < 0.32 { dark += 1 } else if l > 0.58 { light += 1 }
                }
                let n = Double(rows.count)
                classes.append(Double(dark) >= 0.62*n ? 0 : (Double(light) >= 0.62*n ? 1 : -1))
            }
            let clear = classes.filter { $0 >= 0 }
            guard clear.count * 10 >= classes.count * 6 else { return false }
            let dark = clear.filter { $0 == 0 }.count, light = clear.count - dark
            guard dark * 4 >= clear.count, light * 4 >= clear.count else { return false }
            let changes = zip(clear, clear.dropFirst()).filter { $0.0 != $0.1 }.count
            return changes >= 3
        }
    }

    /// Estimate a common pan from the boards and stands. This motion is only a
    /// prediction for associating people. Measured positions stay in video space.
    struct Background {
        private let gray: [Int]
        init?(_ image: CGImage) {
            guard let pixels = rgb(image, width: 96, height: 54) else { return nil }
            gray = stride(from: 0, to: pixels.count, by: 4).map {
                (Int(pixels[$0]) + 2*Int(pixels[$0+1]) + Int(pixels[$0+2])) / 4
            }
        }

        func motion(from old: Background?) -> (drift: CGPoint, cut: Bool) {
            guard let old else { return (.zero, false) }
            var best = Int.max, stationary = 0
            var shift = CGPoint.zero
            for y in -4...4 {
                for x in -10...10 {
                    var loss = 0
                    for row in stride(from: 5, through: 31, by: 2) {
                        for col in stride(from: 10, through: 85, by: 2) {
                            let i = row*96 + col
                            loss += min(50, abs(gray[i+y*96+x] - old.gray[i]))
                        }
                    }
                    if x == 0 && y == 0 { stationary = loss }
                    loss += 36 * (abs(x) + abs(y))
                    if loss < best {
                        best = loss
                        shift = CGPoint(x: Double(x)/96, y: Double(y)/54)
                    }
                }
            }
            // If no pan aligns even the boards, start new identities. A cut
            // can otherwise transfer a track to a similar shirt in a new shot.
            let cut = best > 14 * 38 * 35
            return (best * 10 < stationary * 9 ? shift : .zero, cut)
        }
    }

    private struct Track {
        var last: Observation
        var time: Double
        var samples: [RinkSample]
        var velocity = CGPoint.zero
        var camera = CGPoint.zero
        var votes: Int
        var officials = 0
        let id = UUID()

        init(_ person: Observation, time: Double) {
            last = person
            self.time = time
            samples = [RinkSample(time: time, point: person.foot, detected: true)]
            votes = Self.vote(person)
            officials = person.role == .referee ? 1 : 0
        }

        static func vote(_ person: Observation) -> Int {
            person.role == .teammate ? 1 : (person.role == .opponent ? -1 : 0)
        }

        var team: RinkRole {
            // Stripes are only visible when the official faces the camera.
            if officials >= 2 && officials*5 >= samples.count*2 { return .referee }
            guard abs(votes)*4 >= samples.count else { return .unknown }
            return votes > 0 ? .teammate : .opponent
        }

        func cost(_ person: Observation, at now: Double) -> Double {
            let dt = now-time
            let a = last.rect, b = person.rect
            let scale = abs(log(b.height / a.height))
            let dx = abs(b.midX - a.midX - camera.x - velocity.x * dt) / max(0.018, (a.width+b.width)/2)
            let dy = abs(b.maxY - a.maxY - camera.y - velocity.y * dt) / max(0.04, (a.height+b.height)/2)
            let limit = 1 + min(1, max(0, dt-interval)*2)
            guard dt > 0, dx < 2.7 * limit, dy < 0.7 * limit, scale < 0.55 else { return 99 }
            let shirt = (person.shirt - last.shirt).absoluteMax
            let helmet = (person.helmet - last.helmet).absoluteMax
            let different = team != .unknown && person.role != .unknown && person.role != team
            if different && shirt > 0.21 { return 99 }
            let appearance = 1.2 * shirt + 0.55 * helmet + (different ? 0.48 : 0)
            return (dx*0.28 + dy*0.83)/limit + 0.60*scale + appearance + max(0, dt-interval)*0.45
        }

        mutating func update(_ person: Observation, at now: Double) {
            let dt = now-time
            let alpha = samples.count == 1 ? 0.8 : 0.55
            velocity.x += alpha * ((person.foot.x - last.foot.x - camera.x)/dt - velocity.x)
            velocity.y += alpha * ((person.foot.y - last.foot.y - camera.y)/dt - velocity.y)
            camera = .zero
            last = person
            time = now
            samples.append(RinkSample(time: now, point: person.foot, detected: true))
            votes += Self.vote(person)
            if person.role == .referee { officials += 1 }
        }

        var token: RinkToken {
            var token = RinkToken(role: team)
            token.id = id
            token.samples = samples
            return token
        }
    }

    struct Linker {
        private var active: [Track] = []
        private var finished: [RinkToken] = []

        mutating func add(_ people: [Observation], time: Double, drift: CGPoint = .zero, cut: Bool = false) {
            // Keep a recently lost identity available for matching, but do
            // not insert positions while the player is out of view.
            for i in active.indices.reversed() {
                if cut || time - active[i].time > 0.80 {
                    if active[i].samples.count >= 2 { finished.append(active[i].token) }
                    active.remove(at: i)
                } else {
                    active[i].camera.x += drift.x
                    active[i].camera.y += drift.y
                }
            }
            let costs = active.map { track in people.map { track.cost($0, at: time) } }
            let matches = assignment(costs, skip: 1.15)
            var linked = Set<Int>()
            for (i, j) in matches.enumerated() where people.indices.contains(j) {
                active[i].update(people[j], at: time)
                linked.insert(j)
            }
            for i in people.indices where !linked.contains(i) { active.append(Track(people[i], time: time)) }
        }

        func tokens(minimum: Int = 2) -> [RinkToken] {
            finished + active.filter { $0.samples.count >= minimum }.map(\.token)
        }

        /// Rectangular Hungarian assignment with one dummy column per track.
        /// A skater cannot be assigned to two paths when two players cross.
        private func assignment(_ costs: [[Double]], skip: Double) -> [Int] {
            guard let count = costs.first?.count, count > 0 else { return [] }
            let n = costs.count, m = count + n
            var u = Array(repeating: 0.0, count: n+1), v = Array(repeating: 0.0, count: m+1)
            var p = Array(repeating: 0, count: m+1), prev = p
            for i in 1...n {
                p[0] = i
                var j = 0
                var used = Array(repeating: false, count: m+1)
                var best = Array(repeating: Double.infinity, count: m+1)
                repeat {
                    used[j] = true
                    let row = p[j]
                    var delta = Double.infinity, next = 0
                    for col in 1...m where !used[col] {
                        let cost = col > count ? skip : costs[row-1][col-1]
                        let reduced = cost - u[row] - v[col]
                        if reduced < best[col] { best[col] = reduced; prev[col] = j }
                        if best[col] < delta { delta = best[col]; next = col }
                    }
                    for col in 0...m {
                        if used[col] { u[p[col]] += delta; v[col] -= delta }
                        else { best[col] -= delta }
                    }
                    j = next
                } while p[j] != 0
                repeat {
                    let prior = prev[j]
                    p[j] = p[prior]
                    j = prior
                } while j != 0
            }
            var result = Array(repeating: -1, count: n)
            for col in 1...count where p[col] > 0 { result[p[col]-1] = col-1 }
            return result
        }
    }
}

private extension SIMD3 where Scalar == Double {
    var absoluteMax: Double { Swift.max(abs(x), abs(y), abs(z)) }
}
