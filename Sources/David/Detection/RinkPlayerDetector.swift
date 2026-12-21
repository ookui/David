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
        var uniform = TeamJersey(color:color)
        var background: Background?
        try await ShiftDetector.read(movie: asset, from: start, to: stop, step: interval,
                                     resolution: 1920, progress: progress) { image, time in
            guard time < stop else { return true }
            let current = Background(image)
            let motion = current?.motion(from: background)
            background = current
            let time = max(start, time)
            let selected = target.rect(at:time)
            if let selected, target.foot(at:time) != nil { uniform.observe(image,rect:selected) }
            let people = try observations(image, color: uniform.color, focus: selected, reference:uniform.reference, accent:uniform.accent)
            linker.add(people, time: time, drift: motion?.drift ?? .zero, cut: motion?.cut ?? false)
            return true
        }
        try Task.checkCancellation()
        return linker.tokens(minimum: stop-start < 0.5 ? 1 : 2)
    }

    static func observations(_ image: CGImage, color: JerseyColor, focus: CGRect?,
                             reference: SIMD3<Double>? = nil, accent: SIMD3<Double>? = nil) throws -> [Observation] {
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
        guard let surface = Surface(image) else { return [] }
        return skaterBoxes(boxes, focus: focus, width: w, height: h).compactMap { box in
            guard surface.supports(box,focus:focus),
                  let crop = image.cropping(to: box.applying(scale).integral),
                  let person = Observation(crop, rect: box, color: color, reference:reference, accent:accent),
                  person.hasSkates else { return nil }
            return person
        }
    }

    // Ignore bodies cut off at the skates and duplicate detections on tile seams.
    static func skaterBoxes(_ boxes: [CGRect], focus: CGRect?, width: Double, height: Double) -> [CGRect] {
        var kept: [CGRect] = []
        for b in boxes.sorted(by: { $0.height > $1.height }) {
            guard !b.isEmpty, b.maxY < 0.997, b.height * height >= 40, b.width * width >= 11,
                  (0.14...1.22).contains((b.width * width)/(b.height * height)) else { continue }
            if let f = focus {
                let sameCenter = abs(b.midX - f.midX) < 0.68 * max(b.width, f.width)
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
    static func rgb(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: 4*width, space: space,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: 4*width*height))
    }

    /// Use the tracked player's cloth as a second check, never a nearby
    /// candidate. An explicit jersey colour always takes precedence. When
    /// no colour was entered, require two clear readings before classifying.
    struct TeamJersey {
        private let preferred: JerseyColor
        private var readings: [(JerseyColor,SIMD3<Double>)] = []
        private(set) var color: JerseyColor
        private(set) var reference: SIMD3<Double>?
        private var trim = [SIMD3<Double>]()
        private(set) var accent: SIMD3<Double>?

        init(color: JerseyColor) { self.preferred = color; self.color = color }

        mutating func observe(_ image: CGImage, rect: CGRect) {
            let cropRect = rect.applying(CGAffineTransform(scaleX:CGFloat(image.width),y:CGFloat(image.height)))
            guard cropRect.width >= 11, cropRect.height >= 32,
                  let crop = image.cropping(to:cropRect.integral),
                  let pixels = rgb(crop,width:16,height:32) else { return }
            var peak = 0, jersey = preferred, cloth = SIMD3<Double>.zero
            let colors = preferred == .any ? JerseyColor.allCases.filter { $0 != .any } : [preferred]
            for candidate in colors {
                var count = 0, total = SIMD3<Double>.zero
                for y in 6...16 {
                    for x in 4..<12 {
                        let k = (16*y+x)*4
                        let p = SIMD3(Double(pixels[k]), Double(pixels[k+1]), Double(pixels[k+2])) / 255
                        if Observation.matches(p, color:candidate) { count += 1; total += p }
                    }
                }
                if count > peak { peak = count; jersey = candidate; cloth = total/Double(count) }
            }
            // Outlined numbers frequently occupy more of the torso than
            // the cloth. Learn that second colour only when the primary
            // colour is also visible, and only on the target player.
            if jersey != .white && jersey != .black && jersey != .any && peak >= 12 {
                var total = SIMD3<Double>.zero, count = 0
                for y in 6...16 {
                    for x in 4..<12 {
                        let k = (16*y+x)*4
                        let p = SIMD3(Double(pixels[k]), Double(pixels[k+1]), Double(pixels[k+2])) / 255
                        if !Observation.matches(p,color:jersey), p.max()-p.min() > 0.085,
                           p.max()-p.min() > p.max()*0.30, p.max() > 0.16 {
                            total += p
                            count += 1
                        }
                    }
                }
                if count >= 8 {
                    let value = total / Double(count)
                    trim.append(value)
                    if trim.count > 10 { trim.removeFirst() }
                    let agreeing = trim.filter { ($0-value).absoluteMax < 0.18 }
                    if agreeing.count >= 2 {
                        accent = agreeing.reduce(.zero,+) / Double(agreeing.count)
                    }
                }
            }
            // An explicit colour still needs two readings. Allow less
            // exposed cloth on a numbered shirt than when inferring a colour.
            let minimum = jersey == .white || jersey == .black ? 40 : (preferred == .any ? 28 : 19)
            guard peak >= minimum else { return }
            readings.append((jersey,cloth))
            if readings.count > 9 { readings.removeFirst() }
            let confirmed = readings.filter { $0.0 == jersey }
            guard confirmed.count >= 2 && confirmed.count*3 >= readings.count*2 else { return }
            color = jersey
            reference = confirmed.reduce(SIMD3<Double>.zero) { $0 + $1.1 } / Double(confirmed.count)
        }
    }

    struct Observation {
        let rect: CGRect
        let role: RinkRole
        let shirt: SIMD3<Double>
        let helmet: SIMD3<Double>
        var hasSkates = true
        var foot: CGPoint { CGPoint(x: rect.midX, y: rect.maxY) }

        init(rect: CGRect, role: RinkRole, shirt: SIMD3<Double>, helmet: SIMD3<Double>) {
            self.rect = rect
            self.role = role
            self.shirt = shirt
            self.helmet = helmet
        }

        static func matches(_ p: SIMD3<Double>, color: JerseyColor) -> Bool {
            let brightness = p.max(), chroma = brightness - p.min()
            if color == .white { return brightness > 0.46 && chroma < 0.21*brightness }
            if color == .blue && brightness < 0.5 {
                // Distant navy shifts towards violet in shadow. A small
                // absolute blue cast also occurs on grey referee stripes.
                return p.z >= 0.085 && p.z >= p.y+max(0.023,0.18*p.z) && p.z >= p.x-0.04
            }
            if color == .black {
                // Black coats, dark blue sleeves and black jerseys can all be
                // dim. Reject a clear blue hue even in shadow.
                if p.z > p.x + 0.045 && p.z > p.y + 0.035 { return false }
            }
            return color != .any && color.matches(red:p.x,green:p.y,blue:p.z)
        }

        init?(_ image: CGImage, rect: CGRect, color: JerseyColor, reference: SIMD3<Double>? = nil,
              accent: SIMD3<Double>? = nil) {
            guard let pixels = rgb(image, width: 16, height: 32) else { return nil }
            var shirt = SIMD3<Double>.zero, helmet = SIMD3<Double>.zero, cloth = SIMD3<Double>.zero
            var own = 0, light = 0, saturated = 0, dark = 0, clothRows = 0
            var trim = 0, uniformRows = 0
            for y in 1...16 {
                var matching = 0, secondary = 0
                for x in 4..<12 {
                    let k = (16*y+x)*4
                    let p = SIMD3(Double(pixels[k]), Double(pixels[k+1]), Double(pixels[k+2])) / 255
                    if y <= 5 { helmet += p; continue }
                    shirt += p
                    let chroma = p.max() - p.min()
                    if Self.matches(p,color:color) { own += 1; cloth += p; matching += 1 }
                    else if let accent, chroma > 0.07, chroma > p.max()*0.28,
                            (p-accent).absoluteMax < 0.17,
                            ((p-SIMD3(repeating:p.min())) - (accent-SIMD3(repeating:accent.min()))).absoluteMax < 0.13 {
                        secondary += 1
                        trim += 1
                    }
                    if p.max() > 0.46 && chroma < 0.21 * p.max() { light += 1 }
                    if chroma > 0.26 * p.max() && chroma > 0.06 { saturated += 1 }
                    if p.max() < 0.34 { dark += 1 }
                }
                if matching >= 3 { clothRows += 1 }
                if matching + secondary >= 3 { uniformRows += 1 }
            }
            // A shoulder stripe or a logo cannot set team membership.
            var team: RinkRole = .unknown
            if Self.striped(image) || RefereeUniform.matches(image,rect:ShiftDetector.unit) {
                team = .referee
            } else if color == .white {
                if light >= 40 && clothRows >= 6 { team = .teammate }
                else if light < 16 && (dark >= 36 || saturated >= 32) { team = .opponent }
            } else if color != .any {
                let primary = own >= (color == .black ? 32 : 24) && clothRows >= 5 && light < 39
                let mixed = reference != nil && own >= 10 && trim >= 8 && own + trim >= 34 &&
                    uniformRows >= 6 && light < 32
                if primary || mixed { team = .teammate }
                else if (light >= 42 && own < 26) || (own < 5 && saturated >= 36 && trim < 10) { team = .opponent }
            }
            if team == .teammate, let reference, own > 0 {
                let matched = cloth/Double(own)
                let tolerance = color == .black ? 0.145 : 0.32
                if (matched-reference).absoluteMax > tolerance { team = .unknown }
            }
            self.init(rect: rect, role: team, shirt: shirt / 88, helmet: helmet / 40)
            // Look for a dark skate or sole below the shin, with visible ice
            // on at least one side. A clipped spectator behind a light board
            // often has a valid human rectangle and nothing below the waist.
            var soles = 0, ice = 0
            for y in 24..<32 {
                for x in 0..<16 {
                    let k = (16*y+x)*4
                    let r = Int(pixels[k]), g = Int(pixels[k+1]), b = Int(pixels[k+2])
                    let brightness = (r+2*g+b)/4
                    if y >= 26 && brightness < 118 { soles += 1 }
                    if (x < 5 || x >= 11) && brightness >= 108 && max(r,g,b)-min(r,g,b) < 50 { ice += 1 }
                }
            }
            hasSkates = soles >= 3 && ice >= 4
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
        var averageShirt: SIMD3<Double>
        var averageHelmet: SIMD3<Double>
        var missed = 0
        var clearGap = true
        var votes: Int
        var officials = 0
        let id = UUID()

        init(_ person: Observation, time: Double) {
            last = person
            averageShirt = person.shirt
            averageHelmet = person.helmet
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
            // One ambiguous frame must not turn a striped official into a teammate.
            guard abs(votes) > officials, abs(votes)*5 >= samples.count*2 else { return .unknown }
            return votes > 0 ? .teammate : .opponent
        }

        // Compare displacements after camera compensation, in body units.
        // A wide stick or two people in a single rectangle must not increase
        // how far one skater is allowed to move.
        private func error(_ person: Observation, at now: Double) -> (dx: Double, dy: Double, scale: Double) {
            let dt = now - time
            let a = last.rect, b = person.rect
            let h = max(0.035, (a.height+b.height)/2)
            let w = max(0.012, min((a.width+b.width)/2, h*0.34))
            return ((person.foot.x-last.foot.x-camera.x-velocity.x*dt)/w,
                    (person.foot.y-last.foot.y-camera.y-velocity.y*dt)/h,
                    abs(log(b.height/a.height)))
        }

        func cost(_ person: Observation, at now: Double) -> Double {
            let dt = now - time
            guard dt > 0 else { return 99 }
            let a = last.rect, b = person.rect
            let residual = error(person, at:now)
            let dx = abs(residual.dx), dy = abs(residual.dy)
            let scale = residual.scale
            let h = max(0.035, (a.height+b.height)/2)
            let rate = max(0.56, dt/interval)
            let limit = min(1.55, 0.55 + 0.45*rate)
            let speedX = abs(person.foot.x-last.foot.x-camera.x)
            let speedY = abs(person.foot.y-last.foot.y-camera.y)
            guard dx < (samples.count < 2 ? 2.15 : 1.65)*limit, dy < 0.45*limit, scale < 0.43,
                  speedX < min(0.14,0.66*h+0.012)*rate,
                  speedY < min(0.106,0.39*h+0.009)*rate else { return 99 }
            let shirt = (person.shirt-averageShirt).absoluteMax
            let helmet = (person.helmet-averageHelmet).absoluteMax
            let different = team != .unknown && person.role != .unknown && person.role != team
            // Crossing two clearly different team colours never transfers an
            // identity, even when their average pixel brightness is similar.
            if different && (shirt > 0.21 || (team != .referee && person.role != .referee)) { return 99 }
            if shirt > 0.40 || (helmet > 0.48 && (shirt > 0.18 || dx > 0.58 || dy > 0.16 || missed > 0)) { return 99 }
            if missed > 0 && (dx > 1.28 || dy > 0.34 || scale > 0.34) { return 99 }
            let appearance = 1.25*shirt + 0.62*helmet + (different ? 0.48 : 0)
            return (dx*0.32 + dy*1.09)/limit + 0.65*scale + appearance + max(0, dt-interval)*0.52
        }

        mutating func recordMiss(near people: [Observation], at now: Double) {
            missed += 1
            for other in people {
                let d = error(other,at:now)
                if abs(d.dx) < 1.1 && abs(d.dy) < 0.55 {
                    clearGap = false
                    break
                }
            }
        }

        mutating func update(_ person: Observation, at now: Double) {
            let dt = now-time
            let residual = error(person, at:now)
            // Only bridge a single missed detection with observations on both
            // sides of the gap. A nearby skater means a possible occlusion.
            // No synthetic sample enters the decision-time list.
            if missed == 1, clearGap, samples.count >= 2, dt > 0.40, dt <= 0.59,
               team == person.role, team != .unknown, person.role == last.role,
               abs(residual.dx) < 0.65, abs(residual.dy) < 0.16, residual.scale < 0.19,
               (person.shirt-averageShirt).absoluteMax < 0.16,
               (person.helmet-averageHelmet).absoluteMax < 0.21 {
                samples[samples.count-1].bridgedUntil = now
            }
            missed = 0
            clearGap = true
            let alpha = samples.count == 1 ? 0.8 : 0.55
            velocity.x += alpha * ((person.foot.x - last.foot.x - camera.x)/dt - velocity.x)
            velocity.y += alpha * ((person.foot.y - last.foot.y - camera.y)/dt - velocity.y)
            averageShirt += (person.shirt-averageShirt)*0.24
            averageHelmet += (person.helmet-averageHelmet)*0.24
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
            for i in active.indices {
                guard matches.indices.contains(i), people.indices.contains(matches[i]) else {
                    active[i].recordMiss(near:people, at:time)
                    continue
                }
                let j = matches[i]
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
