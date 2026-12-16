import AVFoundation
import Foundation

extension ShiftDetector {
    typealias ProgressHandler = @Sendable (Double) -> Void

    /// Local number sightings, plus an optional user-confirmed anchor. This
    /// deliberately never extrapolates an identity from jersey color alone.
    static func scan(url: URL, number: String, color: JerseyColor, interval: Double = 1,
                     padding: Double = 5, seed: PlayerBox? = nil,
                     candidatesFound: (([[PlayerBox]]) -> Void)? = nil,
                     progress: @escaping ProgressHandler = { _ in }) async throws -> [DetectedShift] {
        try Task.checkCancellation()
        guard let number = jerseyNumber(number) else { throw ShiftDetectionError.number }
        let (movie, duration) = try await open(url)
        let step = interval.isFinite ? min(5, max(0.25, interval)) : 1
        var hits: [PlayerBox] = []
        var alternatives: [[PlayerBox]] = []
        let spacing = max(0.9, duration / 90)
        var previous = -spacing

        try await read(movie: movie, from: 0, to: duration, step: step,
                       resolution: 1920, progress: { progress($0 * 0.8) }) { image, time in
            var candidates: [PlayerBox] = []
            if let hit = try recognize(image, at: time, number: number, color: color, candidatesFound:{ candidates = $0 }) {
                hits.append(hit)
            } else if candidatesFound != nil && !candidates.isEmpty && time-previous >= spacing-0.05 {
                alternatives.append(Array(candidates.prefix(9)))
                previous = time
            }
            return true
        }
        candidatesFound?(alternatives)
        if var seed, seed.time >= 0, seed.time < duration {
            if !unit.contains(seed.rect) { seed.rect = seed.rect.intersection(unit) }
            if !seed.rect.isEmpty {
                hits.removeAll { abs($0.time - seed.time) < 1.0 / 30 }
                hits.append(seed)
            }
        }
        try Task.checkCancellation()
        var windows = shifts(from: hits, duration: duration, interval: step,
                             padding: padding.isFinite ? padding : 5)
        for i in windows.indices {
            try Task.checkCancellation()
            let base = Double(i), total = Double(windows.count)
            let extra = try await refine(movie, duration: duration, window: windows[i],
                                         color: color) { fraction in
                progress(0.8 + 0.2 * (base + fraction) / total)
            }
            windows[i].boxes = refinedPositions(anchors: windows[i].boxes, extra: extra)
        }
        progress(1)
        return windows
    }

    static func continuousRuns(_ boxes: [PlayerBox]) -> [PlayerBox] {
        var ordered = boxes.sorted { $0.time < $1.time }
        // 12 Hz plus rounding to the source frame. A missing sample splits
        // the trajectory, even when both endpoints have a legible number.
        for i in ordered.indices {
            if i > 0 && ordered[i].time - ordered[i-1].time > 0.145 {
                ordered[i].breakBefore = true
            }
        }
        return ordered
    }

    /// Reduce skate-line and size jitter without smoothing across an
    /// occlusion, a new body crop or a player selected by the reviewer.
    private static func refinedPositions(anchors: [PlayerBox], extra: [PlayerBox]) -> [PlayerBox] {
        smooth(continuousRuns(anchors + extra), fixed: Set(anchors.map(\.time)))
    }

    /// Use the same appearance and motion checks for manual and automatic tracks.
    static func track(url: URL, seed: PlayerBox, end: Double, color: JerseyColor = .any,
                      progress: @escaping ProgressHandler = { _ in }) async throws -> [PlayerBox] {
        try Task.checkCancellation()
        let (movie, duration) = try await open(url)
        return try await follow(movie, duration: duration, seed: seed, end: end,
                                color: color, progress: progress)
    }

    /// Reuse independent number readings on either side of a manual fix.
    static func retrack(url: URL, seed: PlayerBox, clip: Highlight, color: JerseyColor,
                        progress: @escaping ProgressHandler) async throws -> [PlayerBox] {
        let (movie, duration) = try await open(url)
        guard (clip.start...clip.end).contains(seed.time), seed.time < duration,
              unit.contains(seed.rect), !seed.rect.isEmpty else { throw ShiftDetectionError.clip }
        var selection = seed
        if !selection.numberSeen { selection.selected = true }
        let anchors = clip.boxes.filter {
            ($0.numberSeen || $0.selected == true) && $0.confidence >= 0.55 &&
            (clip.start...clip.end).contains($0.time) && abs($0.time - seed.time) > 0.15
        } + [selection]
        // Previous gaps only describe the old search; rediscover them here.
        let clean = anchors.map { point -> PlayerBox in
            var point = point
            point.breakBefore = nil
            return point
        }
        let window = DetectedShift(start: clip.start, end: clip.end, confidence: 1,
                                   boxes: clean.sorted { $0.time < $1.time })
        let extra = try await refine(movie, duration: duration, window: window, color: color,
                                     reach: 12, progress: progress)
        try Task.checkCancellation()
        if extra.isEmpty && clip.boxes.count > anchors.count {
            throw LocalError("未能追踪到相邻画面，已保留原轨迹。请在球员轮廓清晰时重新框选。")
        }
        return refinedPositions(anchors: clean, extra: extra)
    }

    private static func follow(_ movie: AVAsset, duration: Double, seed: PlayerBox,
                               end: Double, color: JerseyColor,
                               progress: @escaping ProgressHandler) async throws -> [PlayerBox] {
        let target = max(0, min(duration, end))
        let rect = unit.contains(seed.rect) ? seed.rect : seed.rect.intersection(unit)
        guard end.isFinite, seed.time >= 0, seed.time < duration, abs(target - seed.time) > 0.001,
              rect.width >= 0.003, rect.height >= 0.003, !rect.isEmpty
        else { throw ShiftDetectionError.clip }
        var anchor = seed
        anchor.rect = rect
        var tracker = SkaterTracker(seed: anchor, color: color)
        var boxes: [PlayerBox] = []
        var frame = 0
        var trusted: PlayerBox?
        try await read(movie: movie, from: seed.time, to: target, step: 1.0 / 12,
                       resolution: 1280, progress: progress) { image, time in
            if boxes.isEmpty && abs(time - seed.time) > 0.12 { throw ShiftDetectionError.noFrames }
            frame += 1
            if tracker.lost {
                // Lost in a crowd or behind another skater: look for him again
                // near where he disappeared, for a few seconds at most.
                guard seed.upperBodyOnly != true, let last = trusted, abs(time - last.time) <= reacquireWindow
                else { return false }
                guard frame % 2 == 0 else { return true }
                if var found = reacquire(tracker, near: last, after: abs(time - last.time), in: image) {
                    found.time = time
                    found.breakBefore = true
                    tracker.resume(at: found, in: image)
                    boxes.append(found)
                    trusted = found
                }
                return true
            }
            if var box = tracker.process(image, at: time),
               (min(target, seed.time)...max(target, seed.time)).contains(box.time) {
                // The patch search drifts in size and slides along the body.
                // Every other frame, re-anchor it on a detected person when
                // exactly one plausible person sits where the tracker is.
                if box.time != seed.time, frame % 2 == 0, seed.upperBodyOnly != true,
                   let person = match(box.rect, among: people(near: box.rect, in: image)) {
                    box.rect = tracker.correct(to: person)
                }
                boxes.append(box)
                trusted = box
            }
            return true
        }
        let ordered = target < seed.time ? boxes.reversed() : boxes
        return smooth(ordered, fixed: [seed.time])
    }

    /// Search from both known numbers. When they disagree, discard the
    /// disputed section rather than letting the two paths switch identities.
    struct TrackSpan {
        let seed: PlayerBox
        let end: Double
        let destination: PlayerBox?

        func accepts(_ boxes: [PlayerBox]) -> Bool {
            guard let destination else { return true }
            guard let last = boxes.last, abs(destination.time - last.time) <= 0.14
            else { return false }
            return ShiftDetector.overlap(last.rect, destination.rect) >= 0.18
        }

        func merge(forward: [PlayerBox], backward: [PlayerBox]) -> [PlayerBox] {
            guard let destination else { return forward }
            // A track can finish just before the opposite anchor, outside
            // the timestamp pairing tolerance, and still visibly miss it.
            let missesEnd = forward.last.map { abs($0.time - end) <= 0.14 && !accepts(forward) } ?? false
            let missesStart = backward.first.map {
                abs($0.time - seed.time) <= 0.14 && ShiftDetector.overlap($0.rect,seed.rect) < 0.18
            } ?? false
            if missesEnd && missesStart { return [] }
            if missesEnd { return backward }
            if missesStart { return forward }
            let midpoint = (seed.time + destination.time) / 2
            var i = 0, j = 0
            var agreed: [PlayerBox] = []
            var firstConflict = Double.infinity, lastConflict = -Double.infinity
            // The decoder may give the two scans different frame timestamps.
            while i < forward.count || j < backward.count {
                if j == backward.count || (i < forward.count && forward[i].time < backward[j].time - 0.045) {
                    agreed.append(forward[i])
                    i += 1
                } else if i == forward.count || backward[j].time < forward[i].time - 0.045 {
                    agreed.append(backward[j])
                    j += 1
                } else {
                    let a = forward[i], b = backward[j]
                    let x = abs(a.rect.midX-b.rect.midX)/min(a.rect.width,b.rect.width)
                    let y = abs(a.rect.minY-b.rect.minY)/min(a.rect.height,b.rect.height)
                    if x > 0.60 || y > 0.32 {
                        firstConflict = min(firstConflict, a.time, b.time)
                        lastConflict = max(lastConflict, a.time, b.time)
                    } else {
                        agreed.append(a.time < midpoint ? a : b)
                    }
                    i += 1
                    j += 1
                }
            }
            if firstConflict.isFinite {
                return forward.filter { $0.time < firstConflict } + backward.filter { $0.time > lastConflict }
            }
            return agreed
        }
    }

    static func spans(in window: DetectedShift, reach: Double = 5) -> [TrackSpan] {
        let anchors = window.boxes
        var jobs: [TrackSpan] = []
        for (i, anchor) in anchors.enumerated() {
            let gapBefore = i == 0 ? .infinity : anchor.time - anchors[i-1].time
            let next = i + 1 < anchors.count ? anchors[i+1] : nil
            let gapAfter = next.map { $0.time - anchor.time } ?? .infinity
            if gapBefore > 2*reach, anchor.time - window.start > 0.1 {
                jobs.append(.init(seed: anchor, end: max(window.start, anchor.time - reach), destination: nil))
            }
            if gapAfter <= 2*reach, let next {
                if gapAfter > 0.1 {
                    jobs.append(.init(seed: anchor, end: next.time, destination: next))
                }
            } else if window.end - anchor.time > 0.1 {
                jobs.append(.init(seed: anchor, end: min(window.end, anchor.time + reach), destination: nil))
            }
        }
        return jobs
    }

    private static func refine(_ movie: AVAsset, duration: Double, window: DetectedShift,
                               color: JerseyColor, reach: Double = 5,
                               progress: @escaping ProgressHandler) async throws -> [PlayerBox] {
        let jobs = spans(in: window, reach: reach)
        var extra: [PlayerBox] = []
        for (index, job) in jobs.enumerated() {
            try Task.checkCancellation()
            func run(_ seed: PlayerBox, _ end: Double) async throws -> [PlayerBox] {
                do {
                    return try await follow(movie, duration: duration, seed: seed, end: end,
                                            color: color, progress: { _ in })
                } catch {
                    try Task.checkCancellation()
                    return [seed]
                }
            }
            let forward = try await run(job.seed, job.end)
            var track = forward
            if let next = job.destination,
               next.time - job.seed.time > 0.35 || !job.accepts(forward) {
                let backward = try await run(next, job.seed.time)
                track = job.merge(forward: forward, backward: backward)
            }
            extra += track.filter { abs($0.time - job.seed.time) > 0.025
                && (job.destination == nil || abs($0.time - job.end) > 0.025) }
            progress(Double(index + 1) / Double(jobs.count))
        }
        return extra
    }

    private static func open(_ url: URL) async throws -> (AVAsset, Double) {
        let movie = try await AnalysisMedia.asset(url)
        let duration = try await movie.load(.duration).seconds
        guard duration.isFinite, duration > 0,
              try await !movie.loadTracks(withMediaType: .video).isEmpty
        else { throw ShiftDetectionError.unreadable }
        return (movie, duration)
    }

    /// Bound decoded memory independently of movie duration. The generator may
    /// deliver frames out of order, so each small batch is sorted before it is
    /// passed to a sequential tracker. Downscale after applying phone rotation.
    static func read(movie: AVAsset, from start: Double, to end: Double, step: Double,
                             resolution: Int, progress: @escaping ProgressHandler,
                             consume: (CGImage, Double) throws -> Bool) async throws {
        let generator = AVAssetImageGenerator(asset: movie)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: resolution, height: resolution)
        let tolerance = step < 0.2 ? CMTime.zero : CMTime(seconds: min(0.12, step * 0.25),
                                                          preferredTimescale: 60000)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        defer { generator.cancelAllCGImageGeneration() }
        let forward = start < end
        let frameCount = max(1, Int(ceil(abs(end - start) / step)))
        let batchSize = resolution > 1280 ? 5 : 10
        var previous: Double?
        var failures = 0
        progress(0)
        for base in stride(from: 0, to: frameCount, by: batchSize) {
            try Task.checkCancellation()
            let limit = min(base + batchSize, frameCount)
            let times = (base..<limit).map {
                CMTime(seconds: start + Double($0) * (forward ? step : -step),
                       preferredTimescale: 60000)
            }
            var frames: [(Double, CGImage)] = []
            for await element in generator.images(for: times) {
                try Task.checkCancellation()
                switch element {
                case let .success(requested, image, actual):
                    let timestamp = actual.seconds.isFinite ? actual.seconds : requested.seconds
                    frames.append((max(0, timestamp), image))
                    failures = 0
                case let .failure(_, error):
                    failures += 1
                    if failures > 5 || frameCount == 1 { throw error }
                }
            }
            frames.sort { forward ? $0.0 < $1.0 : $0.0 > $1.0 }
            for (time, image) in frames {
                try Task.checkCancellation()
                if let previous, forward ? time <= previous : time >= previous { continue }
                previous = time
                guard try autoreleasepool(invoking: { try consume(image, time) }) else {
                    progress(1)
                    return
                }
            }
            progress(Double(limit) / Double(frameCount))
        }
        try Task.checkCancellation()
        guard previous != nil else { throw ShiftDetectionError.noFrames }
    }
}
