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
        var camera = CameraPath(), aspect = 16.0/9
        var uniform = TeamJersey(color:color)
        var background: Background?
        var perspective = Perspective()
        var batch: [(CGImage, Double)] = []
        // Vision dominates the cost and each frame is independent, so detect
        // a batch of frames concurrently. Colour learning, camera motion and
        // identity linking stay strictly in time order.
        func flush() throws {
            guard !batch.isEmpty else { return }
            let frames = batch
            batch.removeAll(keepingCapacity: true)
            var found = [Result<Look, Error>?](repeating: nil, count: frames.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: frames.count) { i in
                let result = Result { try Look(frames[i].0) }
                lock.lock(); found[i] = result; lock.unlock()
            }
            for (i, (image, raw)) in frames.enumerated() {
                try Task.checkCancellation()
                let time = max(start, raw)
                let current = Background(image)
                let motion = current?.motion(from: background)
                background = current
                let selected = target.rect(at:time)
                if let selected, target.foot(at:time) != nil { uniform.observe(image,rect:selected) }
                guard let found = found[i] else { continue }
                let look = try found.get()
                perspective.learn(look.boxes + (selected.map { [$0] } ?? []))
                let seen = try candidates(image, look, focus: selected, perspective: perspective)
                var people = classify(image, seen, color: uniform.color,
                                      reference: uniform.reference, accent: uniform.accent)
                aspect = Double(image.width)/Double(image.height)
                // A fast pan also rolls and zooms: near the edge of the picture
                // the plain shift is wrong by more than a body.
                linker.aspect = aspect
                linker.advance(to: time, drift: motion?.drift ?? .zero, cut: motion?.cut ?? false,
                               move: camera.add(image, at: time))
                // Look again, closely, where a known skater should be.
                let again = rescue(image, at: linker.missing(people, at: time), known: people.map(\.rect), focus: selected)
                people += classify(image, Candidates(boxes: [], loose: again), color: uniform.color,
                                   reference: uniform.reference, accent: uniform.accent)
                people += partial(image, seen, focus: selected, known: people, perspective: perspective, color: uniform.color,
                                  reference: uniform.reference, accent: uniform.accent)
                linker.match(people, at: time)
            }
        }
        // The second look at covered skaters takes about a third of the time.
        try await ShiftDetector.read(movie: asset, from: start, to: stop, step: interval,
                                     resolution: 1920, progress: { progress(0.66*$0) }) { image, time in
            guard time < stop else { return true }
            batch.append((image, time))
            if batch.count >= Self.parallelFrames { try flush() }
            return true
        }
        try flush()
        try Task.checkCancellation()
        var paths = linker.paths(minimum: stop-start < 0.5 ? 1 : (stop-start < 3 ? 2 : 3))
        try await followCovered(&paths, in: asset, focus: focus, camera: camera, aspect: aspect,
                                times: linker.times) { progress(0.66+0.34*$0) }
        progress(1)
        return paths.map(\.token)
    }

    /// One skater's path with the body of every observation.
    struct Path {
        var token: RinkToken
        /// Same count and times as `token.samples`.
        var bodies: [CGRect]
        var shirt = SIMD3<Double>.zero
        var helmet = SIMD3<Double>.zero
    }

    /// Continue each skater behind other players. The path is searched only
    /// between two sightings of the same skater; nothing is added where the
    /// picture does not show a matching part of the body.
    static func followCovered(_ paths: inout [Path], in movie: AVAsset, focus: [PlayerBox], camera: CameraPath, aspect: Double,
                              times: [Double], progress: @escaping (Double) -> Void) async throws {
        final class Job { let path: Int, sample: Int, search: CoveredSearch; var places: [CoveredSearch.Place] = []
            /// The path that would continue this one, when they are still two.
            let next: Int?
            init(path: Int, sample: Int, search: CoveredSearch, next: Int? = nil) {
                self.path = path; self.sample = sample; self.search = search; self.next = next } }
        var jobs: [Job] = []
        for (p, path) in paths.enumerated() {
            let samples = path.token.samples
            guard samples.count >= 3, path.bodies.count == samples.count else { continue }
            func near(_ range: ClosedRange<Int>, _ end: Int) -> [CoveredSearch.Sighting] {
                range.filter { samples.indices.contains($0) && abs(samples[$0].time-samples[end].time) < 0.8 }
                    .map { .init(time: samples[$0].time, rect: path.bodies[$0]) }
            }
            for i in samples.indices.dropLast() {
                let gap = samples[i+1].time-samples[i].time
                guard gap > 0.32, gap <= 2.6,
                      let search = CoveredSearch(left: near((i-2)...i, i), right: near((i+1)...(i+3), i+1),
                                                 hue: nil, camera: camera, aspect: aspect) else { continue }
                jobs.append(Job(path: p, sample: i, search: search))
            }
        }
        // A path that ends in the middle of the picture may go on in another
        // one. Longer than the linker bridges, only the picture can tell.
        for (p, path) in paths.enumerated() {
            guard let end = path.token.samples.last, let body = path.bodies.last, path.token.samples.count >= 3 else { continue }
            var following: [(cost: Double, job: Job)] = []
            for (q, other) in paths.enumerated() where q != p {
                guard let start = other.token.samples.first, let there = other.bodies.first, other.token.samples.count >= 3 else { continue }
                let gap = start.time-end.time, a = path.token.role, b = other.token.role
                guard gap > 0.2, gap <= joinGap, a == b || (a == .unknown && b != .referee) || (b == .unknown && a != .referee),
                      (path.shirt-other.shirt).absoluteMax < 0.2, (path.helmet-other.helmet).absoluteMax < 0.3,
                      abs(log(there.height/body.height)) < 0.55,
                      let last = end.point, let first = start.point,
                      let from = camera.carry(CGPoint(x: last.x*aspect, y: last.y), from: end.time, to: start.time) else { continue }
                let h = (body.height+there.height)/2
                let dx = abs(first.x*aspect-from.x)/h, dy = abs(first.y-from.y)/h
                guard dx < 0.8+2.4*gap, dy < 0.25+0.35*gap,
                      let search = CoveredSearch(left: path.bodies.indices.suffix(3).filter { end.time-path.token.samples[$0].time < 0.8 }
                                                    .map { .init(time: path.token.samples[$0].time, rect: path.bodies[$0]) },
                                                 right: other.bodies.indices.prefix(3).filter { other.token.samples[$0].time-start.time < 0.8 }
                                                    .map { .init(time: other.token.samples[$0].time, rect: other.bodies[$0]) },
                                                 hue: nil, camera: camera, aspect: aspect) else { continue }
                following.append((dx+2*dy+gap, Job(path: p, sample: path.bodies.count-1, search: search, next: q)))
            }
            jobs += following.sorted { $0.cost < $1.cost }.prefix(3).map(\.job)
        }
        guard !jobs.isEmpty else { return }
        jobs.sort { $0.search.first < $1.search.first }
        // Two more frames in every sampling interval.
        var grid: [Double] = []
        for (a, b) in zip(times, times.dropFirst()) {
            grid.append(a)
            if b-a < 0.4 { grid += [a+(b-a)/3, a+(b-a)*2/3] }
        }
        if let last = times.last { grid.append(last) }
        grid = grid.filter { t in jobs.contains { $0.search.first <= t+0.01 && $0.search.last >= t-0.01 } }
        guard !grid.isEmpty else { return }
        var open: [Job] = [], next = 0, done = 0
        func finish(_ ready: [Job]) {
            guard !ready.isEmpty else { return }
            DispatchQueue.concurrentPerform(iterations: ready.count) { ready[$0].places = ready[$0].search.solve() }
        }
        try await ShiftDetector.frames(of: movie, at: grid, resolution: 1920) { image, time in
            while next < jobs.count, jobs[next].search.first <= time+0.01 { open.append(jobs[next]); next += 1 }
            let active = open
            DispatchQueue.concurrentPerform(iterations: active.count) { active[$0].search.add(image, at: time) }
            done += 1
            if done % 12 == 0 {
                finish(open.filter { $0.search.last < time+0.01 })
                open.removeAll { $0.search.last < time+0.01 }
                progress(Double(done)/Double(grid.count))
            }
        }
        finish(open)

        // The search must not end up on somebody who is seen at that moment.
        let target = ReviewTrack(boxes: focus)
        func occupied(_ place: CoveredSearch.Place, except own: Int, _ next: Int? = nil) -> Bool? {
            var checked = false
            func same(_ r: CGRect) -> Bool {
                checked = true
                let h = max(r.height, place.rect.height)
                return hypot((r.midX-place.rect.midX)*aspect, r.minY-place.rect.minY) < 0.17*h
            }
            if let r = target.rect(at: place.time), same(r) { return true }
            for (p, path) in paths.enumerated() where p != own && p != next {
                let samples = path.token.samples
                guard let i = samples.firstIndex(where: { $0.time >= place.time-0.01 }) else { continue }
                if abs(samples[i].time-place.time) < 0.02 { if same(path.bodies[i]) { return true } }
                else if i > 0, samples[i].time-samples[i-1].time < 0.32 {
                    let f = (place.time-samples[i-1].time)/(samples[i].time-samples[i-1].time)
                    let a = path.bodies[i-1], b = path.bodies[i]
                    if same(CGRect(x: a.minX+(b.minX-a.minX)*f, y: a.minY+(b.minY-a.minY)*f,
                                   width: a.width+(b.width-a.width)*f, height: a.height+(b.height-a.height)*f)) { return true }
                }
            }
            return checked ? false : nil
        }
        // Six positions a second are enough between the regular samples.
        func thinned(_ job: Job) -> [CoveredSearch.Place] {
            var kept: [CoveredSearch.Place] = []
            for place in job.places where place.time-(kept.last?.time ?? job.search.from) > 0.15 && job.search.to-place.time > 0.05 { kept.append(place) }
            return kept
        }
        var added: [Int: [(after: Int, places: [CoveredSearch.Place])]] = [:]
        var joins: [(score: Double, job: Job)] = []
        for job in jobs where !job.places.isEmpty {
            let taken = job.places.filter { occupied($0, except: job.path, job.next) == true }.count
            if job.next != nil {
                // Two paths become one only if the skater is seen nearly all the way.
                let seen = Double(job.places.count)/Double(max(1, job.search.frames))
                guard seen >= 0.75, taken*5 <= job.places.count,
                      // At the edge of the picture somebody may as well have left it.
                      job.places.allSatisfy({ $0.rect.midX > 0.03 && $0.rect.midX < 0.97 }) else { continue }
                joins.append((seen - job.places.reduce(0) { $0+$1.cost }/Double(job.places.count)/40 - 0.05*(job.search.to-job.search.from), job))
                continue
            }
            guard taken*5 < job.places.count*2 else { continue }
            added[job.path, default: []].append((job.sample, thinned(job)))
        }
        for (p, passages) in added {
            var path = paths[p]
            for passage in passages.sorted(by: { $0.after > $1.after }) {
                path.token.samples[passage.after].bridgedUntil = nil
                path.token.samples.insert(contentsOf: passage.places.map {
                    RinkSample(time: $0.time, point: CGPoint(x: $0.rect.midX, y: $0.rect.maxY), detected: true)
                }, at: passage.after+1)
                path.bodies.insert(contentsOf: passage.places.map(\.rect), at: passage.after+1)
            }
            paths[p] = path
        }
        // The most convincing continuation first; nobody has two.
        var follower: [Int: Job] = [:], continued = Set<Int>()
        for (_, job) in joins.sorted(by: { $0.score > $1.score }) {
            guard let q = job.next, follower[job.path] == nil, !continued.contains(q) else { continue }
            follower[job.path] = job
            continued.insert(q)
        }
        guard !follower.isEmpty else { return }
        let all = paths
        paths = all.indices.filter { !continued.contains($0) }.map { (p: Int) -> Path in
            var path = all[p], k = p, longest = path.token.role == .unknown ? 0 : path.bodies.count
            while let job = follower[k], let q = job.next {
                let other = all[q], between = thinned(job)
                path.token.samples[path.token.samples.count-1].bridgedUntil = nil
                path.token.samples += between.map {
                    RinkSample(time: $0.time, point: CGPoint(x: $0.rect.midX, y: $0.rect.maxY), detected: true)
                } + other.token.samples
                path.bodies += between.map(\.rect) + other.bodies
                if other.token.role != .unknown, other.bodies.count > longest {
                    path.token.role = other.token.role
                    longest = other.bodies.count
                }
                k = q
            }
            return path
        }
    }

    /// Paths of one skater are joined over a hidden stretch of this length.
    static let joinGap = 3.2

    static let parallelFrames = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 2))

    /// Bodies on the ice for one frame, before team classification.
    struct Candidates {
        let boxes: [CGRect]
        /// Bodies without clear ice around the skates. They only continue the
        /// path of somebody already seen on the ice.
        var loose: [CGRect] = []
        /// Boxes given up because our own player is in them. Somebody right
        /// beside or in front of him is often inside the same box.
        var shared: [CGRect] = []
        /// Somebody told apart from our player by the joints.
        var beside: [CGRect] = []
        /// People close to the camera whose skates are below the picture.
        var cut: [CGRect] = []
    }

    /// Height of a skater by the place of the skates in the picture. All on
    /// one flat surface, so it grows in proportion to the distance below the
    /// horizon. The rate belongs to the camera position, the horizon to the frame.
    struct Perspective {
        private(set) var rate = 0.40
        private(set) var horizon: Double?
        private var pairs: [Double] = []

        mutating func learn(_ bodies: [CGRect]) {
            let whole = bodies.filter { $0.maxY < 0.985 && $0.height > 0.03 }
            for (i, a) in whole.enumerated() { for b in whole[(i+1)...] where abs(a.maxY-b.maxY) > 0.20 {
                let slope = Double((a.height-b.height)/(a.maxY-b.maxY))
                if (0.15...0.7).contains(slope) { pairs.append(slope) }
            } }
            if pairs.count > 400 { pairs.removeFirst(pairs.count-400) }
            // One child is a head shorter than the next, so a single pair says little.
            if pairs.count >= 30 { rate = min(0.48, max(0.32, pairs.sorted()[pairs.count/2])) }
            let lines = whole.map { Double($0.maxY) - Double($0.height)/rate }.sorted()
            if lines.count >= 2 { horizon = lines[lines.count/2] }
        }
        func height(skates y: Double) -> Double? { horizon.map { max(0, rate*(y-$0)) } }
        /// Where the skates of a skater are whose head is at `top`. Skaters
        /// bend their knees and lean forward: a fifth less than standing.
        func skates(top: Double) -> Double? { horizon.map { (top-0.8*rate*$0)/(1-0.8*rate) } }
    }

    /// People the full-body search cannot give as one clean box. They only
    /// continue the path of somebody already seen whole.
    static func partial(_ image: CGImage, _ found: Candidates, focus: CGRect?, known: [Observation], perspective: Perspective,
                        color: JerseyColor, reference: SIMD3<Double>?, accent: SIMD3<Double>?) -> [Observation] {
        let scale = CGAffineTransform(scaleX: Double(image.width), y: Double(image.height))
        let aspect = Double(image.width)/Double(image.height)
        func observe(_ visible: CGRect, as body: CGRect) -> Observation? {
            guard let crop = image.cropping(to: visible.applying(scale).integral),
                  let seen = Observation(crop, rect: visible, color: color, reference: reference, accent: accent) else { return nil }
            var person = Observation(rect: body, role: seen.role, shirt: seen.shirt, helmet: seen.helmet)
            person.chest = seen.chest
            person.darkest = seen.darkest
            person.hasSkates = false
            return person
        }
        var result: [Observation] = []
        for box in found.cut {
            guard let place = perspective.skates(top: box.minY), place > 0.95, place < 1.16 else { continue }
            let foot = max(place, box.maxY+0.004)
            let full = foot-box.minY
            // At least the helmet and the shirt.
            guard box.height > 0.5*full, !known.contains(where: { ShiftDetector.overlap($0.rect, box) > 0.4 }),
                  !result.contains(where: { samePerson($0.rect, CGRect(x: box.minX, y: box.minY, width: box.width, height: full), aspect: aspect) }) else { continue }
            if var person = observe(box, as: CGRect(x: box.minX, y: box.minY, width: box.width, height: full)) {
                person.cut = true
                result.append(person)
            }
        }
        if let focus {
            for body in found.beside where !(known+result).contains(where: { samePerson($0.rect, body, aspect: aspect) }) {
                guard var person = observe(body, as: body) else { continue }
                person.beside = person.role == .opponent
                let apart = abs(body.midX-focus.midX)*aspect/body.height
                if person.role == .opponent || person.role == .referee || apart > 0.5 { result.append(person) }
            }
            for box in found.shared where box.maxY > focus.maxY + 0.18*focus.height {
                // Somebody nearer to the camera than our player.
                guard let height = perspective.height(skates: box.maxY), height > 0.035, height < 1.5*box.height else { continue }
                let width = 0.42*height/aspect
                let left = focus.minX-box.minX, right = box.maxX-focus.maxX
                let x = max(left, right) < 0.25*box.width ? box.midX : (left > right ? box.minX+width/2 : box.maxX-width/2)
                let body = CGRect(x: x-width/2, y: box.maxY-height, width: width, height: height).intersection(ShiftDetector.unit)
                guard !body.isEmpty, !(known+result).contains(where: { ShiftDetector.overlap($0.rect, body) > 0.35 }),
                      let person = observe(body, as: body), person.role == .opponent || person.role == .referee else { continue }
                result.append(person)
            }
        }
        return result
    }

    /// The full picture misses a small skater now and then, mostly for one or
    /// two samples. A crop centred on the expected place finds most of them.
    static func rescue(_ image: CGImage, at places: [CGRect], known: [CGRect], focus: CGRect?) -> [CGRect] {
        guard !places.isEmpty else { return [] }
        let W = Double(image.width), H = Double(image.height)
        var found = [[CGRect]](repeating: [], count: places.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: places.count) { i in
            let place = places[i], side = min(H, max(120, 4.5*place.height*H))
            let view = CGRect(x: place.midX*W - side/2, y: place.midY*H - side/2, width: side, height: side)
                .integral.intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard view.width > 40, view.height > 40, let crop = image.cropping(to: view) else { return }
            let request = VNDetectHumanRectanglesRequest()
            request.upperBodyOnly = false
            guard (try? VNImageRequestHandler(cgImage: crop).perform([request])) != nil else { return }
            let boxes = (request.results ?? []).filter { $0.confidence >= 0.4 }.map { person -> CGRect in
                let r = ShiftDetector.flipY(person.boundingBox)
                return CGRect(x: (view.minX + r.minX*view.width)/W, y: (view.minY + r.minY*view.height)/H,
                              width: r.width*view.width/W, height: r.height*view.height/H).intersection(ShiftDetector.unit)
            }.filter { b in
                abs(b.midX-place.midX) < max(0.02, 0.5*place.height) && abs(b.maxY-place.maxY) < 0.4*place.height
            }
            lock.lock(); found[i] = boxes; lock.unlock()
        }
        var kept: [CGRect] = []
        for box in skaterBoxes(found.flatMap { $0 }, focus: focus, width: W, height: H)
        where !(known + kept).contains(where: { ShiftDetector.overlap($0, box) >= 0.42 }) { kept.append(box) }
        return kept
    }

    static func candidates(_ image: CGImage, focus: CGRect?) throws -> Candidates {
        let look = try Look(image)
        var perspective = Perspective()
        perspective.learn(look.boxes)
        return try candidates(image, look, focus: focus, perspective: perspective)
    }

    /// Everything Vision finds in one frame, before anything is sorted out.
    struct Look {
        let boxes: [CGRect]
        let surface: Surface?

        /// Small windows with half of each shared by the next one. The human
        /// detector scales its input down, and in a large window it misses a
        /// white shirt on white boards or gives two skaters as one.
        private static let windows: [CGRect] = {
            func row(_ y: Double, _ w: Double, _ h: Double, _ n: Int) -> [CGRect] {
                (0..<n).map { CGRect(x: Double($0)*(1-w)/Double(n-1), y: y, width: w, height: h) }
            }
            return row(0.24, 0.14, 0.25, 11) + row(0.40, 0.16, 0.34, 9) + row(0.62, 0.22, 0.38, 7) + row(0.55, 0.28, 0.45, 5)
        }()

        init(_ image: CGImage) throws {
            surface = Surface(image)
            let W = Double(image.width), H = Double(image.height)
            var all: [CGRect] = []
            for (n, window) in ([ShiftDetector.unit] + (image.width >= 1000 ? Self.windows : [])).enumerated() {
                try Task.checkCancellation()
                let view = CGRect(x: window.minX*W, y: window.minY*H, width: window.width*W, height: window.height*H).integral
                    .intersection(CGRect(x: 0, y: 0, width: W, height: H))
                guard let crop = n == 0 ? image : image.cropping(to: view) else { continue }
                let request = VNDetectHumanRectanglesRequest()
                request.upperBodyOnly = false
                try VNImageRequestHandler(cgImage: crop).perform([request])
                for person in request.results ?? [] where person.confidence >= (n == 0 ? 0.45 : 0.4) {
                    let r = ShiftDetector.flipY(person.boundingBox)
                    let b = CGRect(x: (view.minX+r.minX*view.width)/W, y: (view.minY+r.minY*view.height)/H,
                                   width: r.width*view.width/W, height: r.height*view.height/H).intersection(ShiftDetector.unit)
                    // Half a body at the edge of a window is whole in the next one.
                    let slack = 3.0
                    if n > 0, view.minX > 1 && b.minX*W < view.minX+slack || view.maxX < W-1 && b.maxX*W > view.maxX-slack
                        || b.minY*H < view.minY+slack || view.maxY < H-1 && b.maxY*H > view.maxY-slack { continue }
                    guard b.height*H >= 32, b.width*W >= 10, n == 0 || b.height < 0.45 else { continue }
                    all.append(b)
                }
            }
            boxes = all
        }
    }

    static func candidates(_ image: CGImage, _ look: Look, focus: CGRect?, perspective: Perspective) throws -> Candidates {
        guard let surface = look.surface else { return Candidates(boxes: []) }
        let w = Double(image.width), h = Double(image.height)
        var whole = separate(look.boxes.filter { $0.maxY < 0.99 }, perspective: perspective, aspect: w/h)
        // A box much taller than anybody at that place holds two people.
        if perspective.horizon != nil {
            for box in whole {
                guard let expected = perspective.height(skates: box.maxY), expected > 0.03,
                      box.height > 1.2*expected || box.width*w > 0.8*box.height*h else { continue }
                let people = try poses(image, in: box, perspective: perspective)
                guard people.count >= 2 else { continue }
                whole.removeAll { $0 == box }
                for body in people where !whole.contains(where: { samePerson($0, body, aspect: w/h) }) { whole.append(body) }
            }
        }
        let bodies = skaterBoxes(whole, focus: focus, width: w, height: h)
        let clear = bodies.map { surface.supports($0, focus: focus) }
        var shared: [CGRect] = [], beside: [CGRect] = []
        if let focus {
            shared = look.boxes.filter { b in
                b.maxY < 0.99 && abs(b.midX-focus.midX) < 0.68*max(b.width, focus.width) && b.minY < focus.maxY && b.maxY > focus.minY
                    && !bodies.contains { ShiftDetector.overlap($0, b) > 0.5 }
            }.sorted { $0.width > $1.width }
            // Our player hidden behind somebody: one box, but two sets of joints.
            if shared.contains(where: { $0.maxY > focus.maxY+0.12*focus.height || $0.width > 1.5*focus.width }) {
                let area = shared.reduce(focus) { $0.union($1) }
                beside = try poses(image, in: area, perspective: perspective).filter { p in
                    (abs(p.midX-focus.midX)*w/h > 0.22*p.height || abs(p.maxY-focus.maxY) > 0.14*p.height)
                        && !bodies.contains { samePerson($0, p, aspect: w/h) || ShiftDetector.overlap($0, p) > 0.5 }
                }
            }
        }
        return Candidates(boxes: zip(bodies, clear).filter(\.1).map(\.0),
                          loose: zip(bodies, clear).filter { body, ok in
                              !ok && body.maxY >= (surface.farEdge(at: body.midX) ?? 0) - 0.003
                          }.map(\.0),
                          shared: shared, beside: beside,
                          cut: look.boxes.filter { $0.maxY >= 0.99 && $0.height > 0.08 && $0.width > 0.02 })
    }

    static func samePerson(_ a: CGRect, _ b: CGRect, aspect: Double) -> Bool {
        let h = max(a.height, b.height)
        return abs(a.midX-b.midX)*aspect < 0.26*h && abs(a.maxY-b.maxY) < 0.2*h && abs(a.minY-b.minY) < 0.3*h
    }

    /// One box per person out of the findings of overlapping windows.
    static func separate(_ found: [CGRect], perspective: Perspective, aspect: Double) -> [CGRect] {
        // Findings of the same person: keep the middle one.
        var groups: [[CGRect]] = []
        for box in found.sorted(by: { $0.height > $1.height }) {
            if let i = groups.firstIndex(where: { samePerson($0[0], box, aspect: aspect) }) { groups[i].append(box) }
            else { groups.append([box]) }
        }
        /// 1 is the usual height at that place.
        func size(_ b: CGRect) -> Double {
            perspective.height(skates: b.maxY).map { $0 > 0.02 ? b.height/$0 : 1 } ?? 1
        }
        let people = groups.map { g -> CGRect in
            // A box that also takes in the head of somebody behind is too tall.
            let plain = g.filter { size($0) <= 1.2 }
            let g = plain.isEmpty ? g : plain
            return g.count < 3 ? g[0] : g.sorted { $0.width*$0.height < $1.width*$1.height }[g.count/2]
        }
        func inside(_ a: CGRect, _ b: CGRect) -> Double {
            let i = a.intersection(b)
            return i.isNull ? 0 : Double(i.width*i.height/(a.width*a.height))
        }
        return people.filter { box in
            let own = size(box)
            for other in people where other != box {
                // Legs or a torso alone, with the whole body in another box.
                if box.height < other.height, own < 0.72, inside(box, other) > 0.75, size(other) < 1.3 { return false }
                // Two people in one box, and one of them also found alone.
                if other.height < box.height, own > 1.2, (0.72...1.2).contains(size(other)), inside(other, box) > 0.8 { return false }
            }
            return true
        }
    }

    /// The people in a box by their joints, which stay apart when bodies overlap.
    static func poses(_ image: CGImage, in box: CGRect, perspective: Perspective) throws -> [CGRect] {
        let W = Double(image.width), H = Double(image.height)
        let side = max(1.5*box.height*H, 1.3*box.width*W)
        let view = CGRect(x: box.midX*W-side/2, y: box.midY*H-side/2, width: side, height: side).integral
            .intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard view.width > 40, view.height > 40, let crop = image.cropping(to: view) else { return [] }
        let request = VNDetectHumanBodyPoseRequest()
        try VNImageRequestHandler(cgImage: crop).perform([request])
        var people: [CGRect] = []
        for body in request.results ?? [] {
            func point(_ j: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
                guard let p = try? body.recognizedPoint(j), p.confidence > 0.2 else { return nil }
                return CGPoint(x: (view.minX+p.location.x*view.width)/W, y: (view.minY+(1-p.location.y)*view.height)/H)
            }
            let hips = [point(.leftHip), point(.rightHip), point(.root)].compactMap { $0 }
            guard let neck = point(.neck) ?? point(.nose), !hips.isEmpty, let horizon = perspective.horizon else { continue }
            let ankles = [point(.leftAnkle), point(.rightAnkle)].compactMap { $0 }
            // Without ankles the neck tells the place: it is a sixth below the top.
            let byNeck = (neck.y - 0.83*perspective.rate*horizon)/(1-0.83*perspective.rate)
            guard let atNeck = perspective.height(skates: byNeck) else { continue }
            let foot = ankles.map { Double($0.y) + 0.05*atNeck }.max().map { abs($0-byNeck) < 0.3*atNeck ? $0 : byNeck } ?? byNeck
            guard let height = perspective.height(skates: foot), height > 0.03 else { continue }
            let x = (neck.x + hips.map(\.x).reduce(0, +)/Double(hips.count))/2, width = 0.44*height*H/W
            let r = CGRect(x: x-width/2, y: foot-height, width: width, height: height).intersection(ShiftDetector.unit)
            // The crop shows neighbours too; they have boxes of their own.
            guard box.insetBy(dx: -0.1*box.width, dy: -0.1*box.height).contains(CGPoint(x: r.midX, y: r.midY)),
                  !people.contains(where: { abs($0.midX-r.midX)*W/H < 0.2*height && abs($0.maxY-r.maxY) < 0.15*height }) else { continue }
            people.append(r)
        }
        return people
    }

    /// Bodies whose skates are hidden (a crowd at the feet, the bottom of a
    /// board) are kept with `hasSkates == false`. They may continue an
    /// existing path but never start one, which still rejects spectators.
    static func classify(_ image: CGImage, _ found: Candidates, color: JerseyColor,
                         reference: SIMD3<Double>?, accent: SIMD3<Double>?) -> [Observation] {
        let scale = CGAffineTransform(scaleX: Double(image.width), y: Double(image.height))
        return (found.boxes.map { ($0, true) } + found.loose.map { ($0, false) }).compactMap { box, clear in
            guard let crop = image.cropping(to: box.applying(scale).integral),
                  var person = Observation(crop, rect: box, color: color, reference: reference, accent: accent) else { return nil }
            if !clear { person.hasSkates = false }
            return person
        }
    }

    static func observations(_ image: CGImage, color: JerseyColor, focus: CGRect?,
                             reference: SIMD3<Double>? = nil, accent: SIMD3<Double>? = nil) throws -> [Observation] {
        classify(image, try candidates(image, focus: focus), color: color, reference: reference, accent: accent)
            .filter(\.hasSkates)
    }

    // Ignore bodies cut off at the skates and duplicate detections on tile seams.
    static func skaterBoxes(_ boxes: [CGRect], focus: CGRect?, width: Double, height: Double) -> [CGRect] {
        var kept: [CGRect] = []
        for b in boxes.sorted(by: { $0.height > $1.height }) {
            guard !b.isEmpty, b.maxY < 0.997, b.height * height >= 32, b.width * width >= 9,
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
        /// Brightness of the cloth on the chest, 0 to 1. Black trousers under a
        /// white shirt or the white pads of a goalkeeper are left out, and a
        /// large number or badge counts half.
        var chest = 0.5
        /// The darkest twentieth of the body. Nobody is without dark gloves,
        /// skates or shadow; a reflection in the glass is.
        var darkest = 0.0
        var hasSkates = true
        /// Standing partly below the picture; the skates are estimated.
        var cut = false
        /// Told apart from our player by the joints. May start a path, which
        /// has to last to count.
        var beside = false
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
            var front = [Double](), levels = [Double]()
            for y in 2..<31 { for x in 3..<13 {
                let k = (16*y+x)*4
                let v = Double(max(pixels[k], pixels[k+1], pixels[k+2]))/255
                levels.append(v)
                if (7...11).contains(y) && (5..<11).contains(x) { front.append(v) }
            } }
            levels.sort()
            front.sort()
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
            chest = (front[front.count*2/3] + front.reduce(0,+)/Double(front.count))/2
            darkest = levels[levels.count/20]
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

        /// Mean absolute difference of the upper picture (boards and stands)
        /// after shifting the new frame by (x, y) cells of the 96 × 54 grid.
        private func loss(_ old: Background, _ x: Int, _ y: Int, step: Int) -> Double {
            var total = 0, count = 0
            for row in stride(from: max(4, -y), through: min(32, 53 - y), by: step) {
                for col in stride(from: max(2, -x), through: min(93, 95 - x), by: step) {
                    let i = row*96 + col
                    total += min(50, abs(gray[i+y*96+x] - old.gray[i]))
                    count += 1
                }
            }
            return count < 60 ? .infinity : Double(total) / Double(count)
        }

        func motion(from old: Background?) -> (drift: CGPoint, cut: Bool) {
            guard let old else { return (.zero, false) }
            // A quarter-second pan that follows a rush can move the picture by
            // a quarter of its width. Search that range coarsely, then refine.
            // A false cut ends every identity on the ice at once.
            let penalty = 0.068
            var best = Double.infinity, raw = Double.infinity, shift = (0, 0)
            for y in stride(from: -10, through: 10, by: 2) {
                for x in stride(from: -24, through: 24, by: 2) {
                    let value = loss(old, x, y, step: 4)
                    let score = value + penalty * Double(abs(x) + abs(y))
                    if score < best { best = score; raw = value; shift = (x, y) }
                }
            }
            let coarse = shift
            best = .infinity
            for y in (coarse.1-2)...(coarse.1+2) where abs(y) <= 12 {
                for x in (coarse.0-2)...(coarse.0+2) where abs(x) <= 26 {
                    let value = loss(old, x, y, step: 2)
                    let score = value + penalty * Double(abs(x) + abs(y))
                    if score < best { best = score; raw = value; shift = (x, y) }
                }
            }
            let stationary = loss(old, 0, 0, step: 2)
            // If no pan aligns even the boards, start new identities. A cut
            // can otherwise transfer a track to a similar shirt in a new shot.
            let cut = raw > 35
            let drift = best * 10 < stationary * 9
                ? CGPoint(x: Double(shift.0)/96, y: Double(shift.1)/54) : .zero
            return (drift, cut)
        }
    }

    private struct Track {
        var last: Observation
        let first: Observation
        var time: Double
        let start: Double
        var samples: [RinkSample]
        var bodies: [CGRect]
        var velocity = CGPoint.zero
        var camera = CGPoint.zero
        var averageShirt: SIMD3<Double>
        var averageHelmet: SIMD3<Double>
        var chests: [Double]
        var darkest: [Double]
        var missed = 0
        var clearGap = true
        var votes: Int
        var officials = 0
        var id = UUID()

        init(_ person: Observation, time: Double) {
            last = person
            first = person
            averageShirt = person.shirt
            averageHelmet = person.helmet
            chests = [person.chest]
            darkest = [person.darkest]
            self.time = time
            start = time
            samples = [RinkSample(time: time, point: person.foot, detected: true)]
            bodies = [person.rect]
            votes = Self.vote(person)
            officials = person.role == .referee ? 1 : 0
        }

        static func vote(_ person: Observation) -> Int {
            person.role == .teammate ? 1 : (person.role == .opponent ? -1 : 0)
        }

        /// Set after the pass, from the shirts of all skaters.
        var settled: RinkRole?
        var chest: Double { chests.sorted()[chests.count/2] }

        var team: RinkRole {
            if let settled { return settled }
            // Stripes are only visible when the official faces the camera.
            if officials >= 2 && officials*5 >= samples.count*2 { return .referee }
            // One ambiguous frame must not turn a striped official into a teammate.
            guard abs(votes) > officials, abs(votes)*5 >= samples.count*2 else { return .unknown }
            return votes > 0 ? .teammate : .opponent
        }

        /// Velocity is reliable over one sampling interval. Over a longer
        /// gap the skater turns or stops, so extend the prediction at half weight.
        static func reach(_ dt: Double) -> Double { dt <= 0.5 ? dt : 0.5 + 0.5 * (dt - 0.5) }

        // Compare displacements after camera compensation, in body units.
        // A wide stick or two people in a single rectangle must not increase
        // how far one skater is allowed to move.
        private func error(_ person: Observation, at now: Double) -> (dx: Double, dy: Double, scale: Double) {
            let dt = Self.reach(now - time)
            let a = last.rect, b = person.rect
            let h = max(0.035, (a.height+b.height)/2)
            let w = max(0.012, min((a.width+b.width)/2, h*0.34))
            return ((person.foot.x-last.foot.x-camera.x-velocity.x*dt)/w,
                    (person.foot.y-last.foot.y-camera.y-velocity.y*dt)/h,
                    abs(log(b.height/a.height)))
        }

        func expected(at now: Double) -> CGRect {
            let dt = Self.reach(now - time)
            return last.rect.offsetBy(dx: camera.x + velocity.x*dt, dy: camera.y + velocity.y*dt)
        }

        func cost(_ person: Observation, at now: Double) -> Double {
            let dt = now - time
            guard dt > 0 else { return 99 }
            // A body without visible skates only continues an established path.
            if !person.hasSkates && samples.count < (person.cut || person.beside ? 1 : 2) { return 99 }
            let a = last.rect, b = person.rect
            let residual = error(person, at:now)
            let dx = abs(residual.dx), dy = abs(residual.dy)
            let scale = residual.scale
            let h = max(0.035, (a.height+b.height)/2)
            let rate = max(0.56, dt/interval)
            let limit = min(1.55, 0.55 + 0.45*rate)
            let speedX = abs(person.foot.x-last.foot.x-camera.x)
            let speedY = abs(person.foot.y-last.foot.y-camera.y)
            // Nothing is known yet about the speed of somebody seen once. At
            // full speed a skater covers more than a body length per sample.
            let fresh = samples.count < 2
            guard dx < (fresh ? 3.4 : 1.65)*limit, dy < 0.45*limit, scale < 0.43,
                  // A child on a breakaway reaches 7 to 8 metres a second, bent
                  // low, so that the body looks shorter than it is.
                  speedX < min(0.18,1.0*h+0.016)*(fresh ? 1.15 : 1)*rate,
                  speedY < min(0.12,0.45*h+0.010)*rate else { return 99 }
            let shirt = (person.shirt-averageShirt).absoluteMax
            let helmet = (person.helmet-averageHelmet).absoluteMax
            let different = team != .unknown && person.role != .unknown && person.role != team
            var flicker = false
            if different {
                // Crossing two clearly different team colours never transfers an
                // identity. A single misread shirt on an unchanged skater (same
                // cloth, same helmet, a young path seen in the previous sample)
                // may continue at a cost.
                let established = abs(votes) >= 4
                flicker = !established && missed == 0 && samples.count >= 2 && shirt < 0.12 && helmet < 0.2 &&
                    team != .referee && person.role != .referee
                if !flicker && (shirt > 0.21 || (team != .referee && person.role != .referee)) { return 99 }
            }
            if shirt > 0.40 || (helmet > 0.48 && (shirt > 0.18 || dx > 0.58 || dy > 0.16 || missed > 0)) { return 99 }
            // The uncertainty grows with each missed sample.
            let lost = Double(min(missed, 4))
            if missed > 0 && (dx > 1.28 + 0.22*lost || dy > 0.34 + 0.04*lost || scale > 0.36) { return 99 }
            let appearance = 1.25*shirt + 0.62*helmet + (different ? (flicker ? 0.6 : 0.48) : 0)
            // A long first step costs less than its length, but always more
            // than a short one, and needs the same shirt.
            if fresh && dx > 1.65*limit && (shirt > 0.17 || different) { return 99 }
            let along = fresh && dx > 1.65*limit ? 1.65*limit+0.3*(dx-1.65*limit)+0.05 : dx
            return (along*0.32 + dy*1.09)/limit + 0.65*scale + appearance + max(0, dt-interval)*0.35
                + (person.hasSkates ? 0 : 0.2)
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
            // Bridge up to three missed detections with observations on both
            // sides of the gap. A nearby skater means a possible occlusion.
            // No synthetic sample enters the decision-time list.
            let lost = Double(max(0, missed - 1))
            // A single missed detection beside another skater is the common
            // case in a crowd at the net: bridge it only when the skater
            // reappears exactly where they were heading.
            let tight = missed == 1 && dt <= 0.55 && abs(residual.dx) < 0.4 && abs(residual.dy) < 0.1
            if (1...3).contains(missed), clearGap || tight, samples.count >= 2, dt > 0.40, dt <= 1.05,
               team == person.role, team != .unknown, person.role == last.role,
               abs(residual.dx) < 0.65 + 0.2*lost, abs(residual.dy) < 0.16 + 0.04*lost, residual.scale < 0.19,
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
            bodies.append(person.rect)
            chests.append(person.chest)
            darkest.append(person.darkest)
            votes += Self.vote(person)
            if person.role == .referee { officials += 1 }
        }

        /// Append a later fragment of the same skater.
        mutating func append(_ next: Track, bridge: Bool) {
            if bridge, !samples.isEmpty { samples[samples.count-1].bridgedUntil = next.start }
            let n = Double(samples.count), m = Double(next.samples.count)
            averageShirt = (averageShirt*n + next.averageShirt*m) / (n+m)
            averageHelmet = (averageHelmet*n + next.averageHelmet*m) / (n+m)
            samples += next.samples
            bodies += next.bodies
            chests += next.chests
            darkest += next.darkest
            votes += next.votes
            officials += next.officials
            last = next.last
            time = next.time
            velocity = next.velocity
        }

        var token: RinkToken {
            var token = RinkToken(role: team)
            token.id = id
            token.samples = samples
            return token
        }

        /// A reflection in the glass is washed out all over. Only near ones
        /// are as large as this; far away the black of a skate is a pixel or two.
        var isReflection: Bool {
            let near = zip(bodies, darkest).filter { $0.0.height > 0.1 }.map(\.1).sorted()
            return near.count*2 > bodies.count && near[near.count/2] > 0.36
        }
    }

    /// Decide the unclear skaters by comparing their shirts with those of the
    /// skaters whose team is beyond doubt. A single frame misreads a white
    /// shirt with a large black number; the whole path of a player does not.
    ///
    /// - motion: how far a path moves in a second, in body heights.
    private static func settle(_ tracks: [Track], motion: (Track) -> Double) -> [Track] {
        func sure(_ role: RinkRole) -> [Double] {
            tracks.filter { $0.team == role && $0.samples.count >= 8 && $0.officials == 0 && abs($0.votes)*10 >= $0.samples.count*8 }
                .map(\.chest).sorted()
        }
        let ours = sure(.teammate), theirs = sure(.opponent)
        guard ours.count >= 2, theirs.count >= 2 else { return tracks }
        let own = ours[ours.count/2], other = theirs[theirs.count/2]
        guard abs(other-own) > 0.18 else { return tracks }
        // A goal post in front of the lettering on the boards looks like a
        // slight figure. It wears neither team's shirt and never moves.
        func isPost(_ track: Track) -> Bool {
            track.samples.count >= 5 && track.officials == 0 && abs(track.votes)*5 < track.samples.count*2 && motion(track) < 0.3
        }
        return tracks.filter { !isPost($0) }.map { track in
            guard track.team != .referee else { return track }
            var track = track
            if track.officials*4 >= track.samples.count, track.officials > abs(track.votes) {
                track.settled = .referee
                return track
            }
            // Not one frame showed a team: an official behind the glass, whose
            // stripes run together, is as bright as a white shirt.
            guard track.votes != 0, track.officials*5 < track.samples.count else { return track }
            let side = (track.chest-own)/(other-own)
            // Half a body at the edge of the picture has ice on its chest. When
            // every frame agrees, only a plain contradiction overrules them.
            let clear = abs(track.votes)*20 >= track.samples.count*17
            if side < (clear ? 0.25 : track.team == .unknown ? 0.3 : 0.45) { track.settled = .teammate }
            else if side > (clear ? 0.75 : 0.5) { track.settled = .opponent }
            return track
        }
    }

    struct Linker {
        /// A lost skater stays available for matching this long. Positions
        /// are never inserted while they are out of view.
        static let retention = 1.6
        /// Fragments of one path separated by at most this gap are joined
        /// after the pass, when both sides of every gap are known.
        static let stitchGap = 2.2
        private var active: [Track] = []
        private var finished: [Track] = []
        /// Width of the picture over its height.
        var aspect = 16.0/9
        private var pan: [(time: Double, move: CameraPath.Move)] = []
        private var cuts: [Double] = []

        mutating func add(_ people: [Observation], time: Double, drift: CGPoint = .zero, cut: Bool = false) {
            advance(to: time, drift: drift, cut: cut)
            match(people, at: time)
        }

        /// Move every open path with the camera and close the ones lost for long.
        mutating func advance(to time: Double, drift: CGPoint, cut: Bool, move: CameraPath.Move? = nil) {
            let step = move ?? CameraPath.Move(tx: drift.x*aspect, ty: drift.y)
            pan.append((time, step.after(pan.last?.move ?? CameraPath.Move())))
            if cut { cuts.append(time) }
            for i in active.indices.reversed() {
                if cut || time - active[i].time > Self.retention {
                    finished.append(active[i])
                    active.remove(at: i)
                } else {
                    let foot = active[i].last.foot, seen = active[i].camera
                    let now = step.apply(CGPoint(x: (foot.x+seen.x)*aspect, y: foot.y+seen.y))
                    active[i].camera = CGPoint(x: now.x/aspect-foot.x, y: now.y-foot.y)
                }
            }
        }

        /// Where established skaters without a body in this frame should be.
        func missing(_ people: [Observation], at time: Double) -> [CGRect] {
            let matches = assignment(active.map { track in people.map { track.cost($0, at: time) } }, skip: 1.15)
            return active.indices.compactMap { i in
                let track = active[i]
                guard track.samples.count >= 3, !(matches.indices.contains(i) && people.indices.contains(matches[i])) else { return nil }
                let r = track.expected(at: time)
                return CGRect(x: 0.005, y: 0.1, width: 0.99, height: 0.89).contains(CGPoint(x: r.midX, y: r.maxY)) ? r : nil
            }
        }

        mutating func match(_ people: [Observation], at time: Double) {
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
            for i in people.indices where !linked.contains(i) && (people[i].hasSkates || people[i].beside) {
                active.append(Track(people[i], time: time))
            }
        }

        func tokens(minimum: Int = 2) -> [RinkToken] {
            paths(minimum: minimum).map(\.token)
        }

        func paths(minimum: Int = 2) -> [Path] {
            RinkPlayerDetector.settle(stitched().filter { $0.samples.count >= ($0.first.hasSkates ? minimum : 4) && !$0.isReflection }, motion: motion)
                .map { Path(token: $0.token, bodies: $0.bodies, shirt: $0.averageShirt, helmet: $0.averageHelmet) }
        }

        /// Times of all frames looked at.
        var times: [Double] { pan.map(\.time) }

        /// How far a path moves over the ice in about a second, in body heights.
        private func motion(_ track: Track) -> Double {
            var steps: [Double] = []
            for i in track.samples.indices {
                guard let j = track.samples.indices.first(where: { track.samples[$0].time >= track.samples[i].time+0.7 }) else { break }
                let a = track.bodies[i], b = track.bodies[j]
                let from = carry(CGPoint(x: a.midX, y: a.maxY), from: track.samples[i].time, to: track.samples[j].time)
                steps.append(hypot((b.midX-from.x)*aspect, b.maxY-from.y)/max(0.01, b.height))
            }
            return steps.isEmpty ? .infinity : steps.sorted()[steps.count/2]
        }

        /// Where a fixed point of one frame is in a later one.
        private func carry(_ p: CGPoint, from: Double, to: Double) -> CGPoint {
            func total(_ time: Double) -> CameraPath.Move { pan.last { $0.time <= time + 1e-9 }?.move ?? CameraPath.Move() }
            let q = total(to).apply(total(from).inverse.apply(CGPoint(x: p.x*aspect, y: p.y)))
            return CGPoint(x: q.x/aspect, y: q.y)
        }

        /// Join fragments broken by missed detections, a misread shirt or a
        /// longer occlusion. A later fragment must start where the earlier one
        /// was heading after camera compensation, look the same and never
        /// overlap it in time. A camera cut is never bridged.
        private func stitched() -> [Track] {
            var pieces = finished + active
            guard pieces.count > 1 else { return pieces }
            struct Link { let from, to: Int; let cost: Double; let bridge: Bool }
            var links: [Link] = []
            for (i, a) in pieces.enumerated() {
                for (j, b) in pieces.enumerated() where i != j {
                    let gap = b.start - a.time
                    guard gap > 0.001, gap <= Self.stitchGap,
                          !cuts.contains(where: { $0 > a.time && $0 <= b.start }) else { continue }
                    let ta = a.team, tb = b.team
                    if ta != .unknown && tb != .unknown && ta != tb { continue }
                    if (ta == .referee) != (tb == .referee) && ta != .unknown && tb != .unknown { continue }
                    let shirt = (a.averageShirt - b.averageShirt).absoluteMax
                    let helmet = (a.averageHelmet - b.averageHelmet).absoluteMax
                    guard shirt < 0.18, helmet < 0.28 else { continue }
                    let ra = a.last.rect, rb = b.first.rect
                    let h = max(0.035, (ra.height + rb.height)/2)
                    let w = max(0.012, min((ra.width + rb.width)/2, h*0.34))
                    let scale = abs(log(rb.height/ra.height))
                    guard scale < 0.45 else { continue }
                    let base = carry(a.last.foot, from: a.time, to: b.start)
                    let reach = Track.reach(gap)
                    func residual(_ v: CGPoint) -> (Double, Double) {
                        (abs(b.first.foot.x - base.x - v.x*reach)/w, abs(b.first.foot.y - base.y - v.y*reach)/h)
                    }
                    let moving = residual(a.velocity), still = residual(.zero)
                    let (dx, dy) = moving.0 + moving.1 <= still.0 + still.1 ? moving : still
                    guard dx < 1.2 + 1.0*gap, dy < 0.32 + 0.22*gap else { continue }
                    let cost = 0.3*dx + 1.0*dy + 1.5*shirt + 0.6*helmet + 0.65*scale + 0.25*gap
                    links.append(Link(from: i, to: j, cost: cost,
                                      bridge: gap <= 1.05 && dx < 1.0 && dy < 0.3 && ta != .unknown && ta == tb))
                }
            }
            guard !links.isEmpty else { return pieces }
            var next = [Int: Link](), hasPrevious = Set<Int>()
            for link in links.sorted(by: { $0.cost < $1.cost })
            where next[link.from] == nil && !hasPrevious.contains(link.to) {
                // Never close a loop of fragments.
                var k = link.to, loop = false
                while let n = next[k] { if n.to == link.from { loop = true; break }; k = n.to }
                if loop || link.to == link.from { continue }
                next[link.from] = link
                hasPrevious.insert(link.to)
            }
            var result: [Track] = []
            for i in pieces.indices where !hasPrevious.contains(i) {
                var chain = pieces[i]
                var k = i
                while let link = next[k] {
                    chain.append(pieces[link.to], bridge: link.bridge)
                    k = link.to
                }
                result.append(chain)
            }
            pieces = result
            return pieces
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
