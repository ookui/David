import AVFoundation
import Foundation

extension ShiftDetector {
    typealias ProgressHandler = @Sendable (Double) -> Void

    /// Local number sightings, plus an optional user-confirmed anchor. This
    /// deliberately never extrapolates an identity from jersey color alone.
    static func scan(url: URL, number: String, color: JerseyColor, interval: Double = 1,
                     padding: Double = 5, from start: Double = 0, to end: Double? = nil,
                     seed: PlayerBox? = nil,
                     continuation: PlayerBox? = nil, profile: SkaterKitProfile = SkaterKitProfile([]),
                     candidatesFound: (([[PlayerBox]]) -> Void)? = nil,
                     progress: @escaping ProgressHandler = { _ in }) async throws -> [DetectedShift] {
        try Task.checkCancellation()
        guard let number = jerseyNumber(number) else { throw ShiftDetectionError.number }
        let (movie, fullDuration) = try await open(url)
        let duration = min(fullDuration, end ?? fullDuration)
        let lower = min(duration, max(0, start))
        guard lower < duration else { candidatesFound?([]); progress(1); return [] }
        let step = interval.isFinite ? min(5, max(0.25, interval)) : 1
        var learned = profile
        var hits = try await sightings(in: movie, range: lower...duration, step: step, number: number,
                                       color: color, profile: profile, learned: { learned = $0 },
                                       candidatesFound: candidatesFound) { progress($0 * 0.8) }
        if var seed, seed.time >= lower, seed.time < duration {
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
            // Padding may meet the preceding clip. Never refine backwards
            // into the part of the recording the reviewer already checked.
            windows[i].start = max(lower, windows[i].start)
            let base = Double(i), total = Double(windows.count)
            // The padding is a minimum. A skater who remains visible after
            // turning away from the camera should not be cut at that limit.
            let left = i == 0 ? lower : windows[i-1].end
            let right = i+1 == windows.count ? duration : windows[i+1].start
            let extra = try await refine(movie, duration: duration, window: windows[i],
                                         color: color, search: left...right, recoverNumber: number,
                                         localRecoveryOnly: true, profile: learned) { fraction in
                progress(0.8 + 0.2 * (base + fraction) / total)
            }
            let result = refinedPositions(anchors: windows[i].boxes, extra: extra)
            windows[i].boxes = try await followCovered(in: movie,
                boxes: try await verifyResumptions(in: movie, boxes: result, profile: learned), profile: learned)
            if let first = windows[i].boxes.first, let last = windows[i].boxes.last {
                windows[i].start = min(windows[i].start, first.time)
                windows[i].end = max(windows[i].end, min(right, last.time + 1.0 / 12))
            }
        }
        // A still-visible player may never show the number in the remaining
        // frames. Decode the old boundary sample once as an appearance seed.
        // The first padded window can start exactly at the cursor even when
        // the backwards pass did not find the player there. Fill up to the
        // first actual observation, not the edge of that padding.
        let next = windows.first?.boxes.first
        let stop = next?.time ?? duration
        if let anchor = continuation, anchor.time <= lower, lower - anchor.time <= 0.145,
           stop - lower > 1.0 / 12 {
            let path = try await follow(movie, duration: duration, seed: anchor, end: stop,
                                        color: color, profile: learned, number: number, progress: { _ in })
            let fresh = path.filter { $0.time >= lower && $0.time > anchor.time && $0.time < stop }
            if fresh.count >= 2, let last = fresh.last {
                let end = min(stop, last.time + 1.0 / 12)
                if let first = windows.first, first.start <= end + 0.145 {
                    let span = TrackSpan(seed: anchor, end: stop, destination: next)
                    if stop - last.time > 0.14 || span.accepts(fresh) {
                        windows[0].start = lower
                        windows[0].boxes = combining(first.boxes, with: fresh)
                    }
                } else {
                    windows.insert(DetectedShift(start: lower, end: end, confidence: anchor.confidence, boxes: fresh), at: 0)
                }
            }
        }
        progress(1)
        return windows
    }

    static func sightings(in movie: AVAsset, range: ClosedRange<Double>, step: Double,
                          number: String, color: JerseyColor, profile: SkaterKitProfile = SkaterKitProfile([]),
                          recovery: Bool = false, presence: ((Double, Bool) -> Void)? = nil,
                          learned: ((SkaterKitProfile) -> Void)? = nil,
                          candidatesFound: (([[PlayerBox]]) -> Void)? = nil,
                          progress: @escaping ProgressHandler = { _ in }) async throws -> [PlayerBox] {
        let lower = range.lowerBound, duration = range.upperBound
        var hits: [PlayerBox] = []
        var alternatives: [[PlayerBox]] = []
        var samples = [Double: SkaterKit]()
        var appearances = [[KitCandidate]]()
        let spacing = max(0.9, (duration - lower) / 90)
        var previous = lower - spacing

        try await read(movie: movie, from: lower, to: duration, step: step,
                       resolution: 1920, progress: progress) { image, time in
            guard range.contains(time), time < duration else { return true }
            var candidates: [PlayerBox] = []
            var conflicts = [CGRect]()
            if let hit = try recognize(image, at: time, number: number, color: color,
                                       conflictsFound: { conflicts = $0 }, candidatesFound: { candidates = $0 }) {
                hits.append(hit)
                if hit.upperBodyOnly != true { samples[time] = SkaterKit.sample(image, rect: hit.rect) }
            } else if !profile.isEmpty || !hits.isEmpty {
                // Keep only small descriptors, never decoded frames. A rejected
                // OCR read must not teach the tracker a new appearance.
                let options = candidates.compactMap { box -> KitCandidate? in
                    guard box.upperBodyOnly != true,
                          !conflicts.contains(where: { overlap($0, box.rect) > 0.4 }),
                          let kit = SkaterKit.sample(image, rect: box.rect) else { return nil }
                    return KitCandidate(box: box, kit: kit)
                }
                if !options.isEmpty { appearances.append(options) }
            }
            if candidatesFound != nil && !candidates.isEmpty && time-previous >= spacing-0.05 {
                alternatives.append(Array(candidates.prefix(9)))
                previous = time
            }
            return true
        }
        hits = try await verified(hits, in: movie, range: range, number: number, color: color)
        let confirmed = profile.adding(hits.compactMap { samples[$0.time] })
        learned?(confirmed)
        if !confirmed.isEmpty && (recovery || !hits.isEmpty) {
            var support = [PlayerBox]()
            for options in appearances {
                try Task.checkCancellation()
                if let point = equipmentMatch(options, profile: confirmed, presence: presence) { support.append(point) }
            }
            hits = supported(support, numbers: hits, recovery: recovery)
        }
        let accepted = Set(hits.filter(\.numberSeen).map(\.time))
        candidatesFound?(alternatives.filter { !accepted.contains($0[0].time) })
        return hits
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
        // A backwards pass may have filled a gap in the forward pass.
        // Only the holes left in the combined observations are real breaks.
        let samples = extra.map { box -> PlayerBox in
            var value = box
            value.breakBefore = nil
            return value
        }
        let fixed = anchors + extra.filter { $0.numberSeen || $0.selected == true }
        return smooth(MotionContinuity.checked(continuousRuns(anchors + samples)), fixed: Set(fixed.map(\.time)))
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
    static func retrack(url: URL, seed: PlayerBox, clip: Highlight, color: JerseyColor, number: String = "",
                        followOutside: Bool = false, searchLimits: ClosedRange<Double>? = nil,
                        profile: SkaterKitProfile = SkaterKitProfile([]),
                        progress: @escaping ProgressHandler) async throws -> [PlayerBox] {
        let (movie, duration) = try await open(url)
        guard (clip.start...clip.end).contains(seed.time), seed.time < duration,
              unit.contains(seed.rect), !seed.rect.isEmpty else { throw ShiftDetectionError.clip }
        var selection = seed
        if !selection.numberSeen { selection.selected = true }
        let saved = clip.boxes.filter {
            ($0.numberSeen || $0.selected == true) && $0.confidence >= 0.55 &&
            (clip.start...clip.end).contains($0.time) && !$0.unresolvedClick &&
            ($0.selected == true ? $0.time != seed.time : abs($0.time - seed.time) > 0.15)
        }
        // Validate even an already selected candidate. Older archives can
        // contain raw tap windows and oversized drags around a score display.
        let reader = kitReader(movie)
        var anchors = [PlayerBox]()
        var references = [SkaterKit]()
        var selectedFrame: CMTime?
        for point in [selection] + saved {
            try Task.checkCancellation()
            guard let frame = try? await reader.image(at: frameTime(point.time)) else {
                try Task.checkCancellation()
                if point == selection || point.selected == true { throw ShiftDetectionError.noFrames }
                continue
            }
            // A new click replaces a correction on this exact decoded frame,
            // never a separate manual correction on the next frame.
            if point == selection { selectedFrame = frame.actualTime }
            else if selectedFrame == frame.actualTime { continue }
            let partial = point.upperBodyOnly == true
            guard !point.unresolvedClick, abs(frame.actualTime.seconds - point.time) < 0.05,
                  JerseyRegion.isPlayer(frame.image, rect: point.rect, upperBodyOnly: partial),
                  !RefereeUniform.matches(frame.image, rect: point.rect, upperBodyOnly: partial) else {
                if point == selection { throw SelectionError.noPlayer }
                continue
            }
            if !partial, let sample = SkaterKit.sample(frame.image, rect: point.rect) {
                references.append(sample)
            }
            anchors.append(point)
        }
        // Previous gaps only describe the old search; rediscover them here.
        let clean = anchors.map { point -> PlayerBox in
            var point = point
            point.breakBefore = nil
            return point
        }
        let window = DetectedShift(start: clip.start, end: clip.end, confidence: 1,
                                   boxes: clean.sorted { $0.time < $1.time })
        let localProfile = profile.adding(references)
        var extra = try await refine(movie, duration: duration, window: window, color: color,
                                     search: followOutside ? (searchLimits ?? 0...duration) : nil,
                                     recoverNumber: jerseyNumber(number), profile: localProfile) { progress(0.92 * $0) }
        if let target = jerseyNumber(number), !extra.isEmpty {
            let path = ReviewTrack(boxes: clean + extra).boxes
            let trusted = Set(clean.map(\.time))
            extra = path.filter { !trusted.contains($0.time) }
            do {
                extra += try await fillCrossings(in: movie, path: path, number: target,
                                                 color: color, profile: localProfile)
            } catch {
                try Task.checkCancellation()
            }
        }
        progress(1)
        try Task.checkCancellation()
        if extra.isEmpty && clip.boxes.count > anchors.count {
            throw LocalError("未能追踪到相邻画面，已保留原轨迹。请在球员轮廓清晰时重新框选。")
        }
        let result = refinedPositions(anchors: clean, extra: extra)
        return try await followCovered(in: movie,
            boxes: try await verifyResumptions(in: movie, boxes: result, profile: localProfile), profile: localProfile)
    }

    private static func follow(_ movie: AVAsset, duration: Double, seed: PlayerBox,
                               end: Double, color: JerseyColor, includeEnd: Bool = false,
                               profile: SkaterKitProfile = SkaterKitProfile([]), number: String? = nil,
                               progress: @escaping ProgressHandler) async throws -> [PlayerBox] {
        let target = max(0, min(duration, end))
        let rect = unit.contains(seed.rect) ? seed.rect : seed.rect.intersection(unit)
        guard end.isFinite, seed.time >= 0, seed.time < duration, abs(target - seed.time) > 0.001,
              rect.width >= 0.003, rect.height >= 0.003, !rect.isEmpty
        else { throw ShiftDetectionError.clip }
        var anchor = seed
        anchor.rect = rect
        var tracker = SkaterTracker(seed: anchor, color: color, profile: profile)
        var boxes: [PlayerBox] = []
        var frame = 0
        var misses = 0
        var turn = TurnRecovery()
        var numberCheck = NumberCheck(start: seed.time)
        do {
            try await read(movie: movie, from: seed.time, to: target, step: 1.0 / 12,
                           resolution: seed.rect.height < 0.115 ? 1920 : 1280, includeEnd: includeEnd, progress: progress) { image, time in
                if boxes.isEmpty && abs(time - seed.time) > 0.12 { throw ShiftDetectionError.noFrames }
                frame += 1
                if let last = boxes.last, abs(time - last.time) > reacquireWindow { return false }
                if var box = tracker.process(image, at: time),
                   (min(target, seed.time)...max(target, seed.time)).contains(box.time) {
                    // The patch search drifts in size and slides along the body.
                    // Every other frame, re-anchor it on a detected person when
                    // exactly one plausible person sits where the tracker is.
                    if box.time != seed.time, frame % 2 == 0, seed.upperBodyOnly != true,
                       let person = match(box.rect, among: people(near: box.rect, in: image)),
                       !RefereeUniform.matches(image, rect: person), tracker.canCorrect(to: person, in: image) {
                        box.rect = tracker.correct(to: person)
                    }
                    boxes.append(box)
                    turn = TurnRecovery()
                    misses = 0
                } else if let last = boxes.last, (min(target, seed.time)...max(target, seed.time)).contains(time) {
                    // Check the very first miss while the motion estimate is
                    // useful, then throttle Vision during longer obstructions.
                    misses += 1
                    if misses == 1 || misses % 3 == 0 {
                        if let found = reacquire(tracker, near: last, at: time, in: image) {
                            tracker.resume(at: found, in: image)
                            boxes.append(found)
                            turn = TurnRecovery()
                            misses = 0
                        } else {
                            let candidate = turnCandidate(tracker, near: last, at: time, in: image,
                                                          number: number, color: color)
                            if let previous = turn.observe(candidate), let candidate {
                                boxes.append(previous)
                                boxes.append(candidate)
                                tracker.resume(at: candidate, in: image, turning: true)
                                turn = TurnRecovery()
                                misses = 0
                            }
                        }
                    }
                }
                if let number, let point = boxes.last, point.time == time,
                   numberCheck.due(at: time) {
                    var readings = Set<String>()
                    let partial = point.upperBodyOnly == true
                    // One torso only. Duplicate OCR modes on the same image
                    // cannot count as two independent readings.
                    _ = try? recognizeJerseys(in: image, people: partial ? [] : [point.rect], at: time,
                                               number: number, color: color, torsos: partial ? [point.rect] : [],
                                               otherNumber: { readings.insert($0) })
                    if let start = numberCheck.reject(from: readings, at: time) {
                        boxes.removeAll { abs($0.time - seed.time) >= abs(start - seed.time) }
                        return false
                    }
                }
                return !tracker.lost
            }
        } catch {
            // A bad batch at the end of a file cannot undo a successful pass.
            try Task.checkCancellation()
            if boxes.count < 2 { throw error }
        }
        // A reverse pass encounters the earlier sample last. Assign breaks
        // only in playback order, never to the earlier side of an occlusion.
        // Compare the raw track on the exact destination frame. During a
        // fast pan even one sample of lag can move a player a full body width.
        // The merged track is smoothed later, with both anchors held fixed.
        if includeEnd { return continuousRuns(boxes) }
        return smooth(continuousRuns(boxes), fixed: [seed.time])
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

    static func spans(in window: DetectedShift) -> [TrackSpan] {
        let anchors = window.boxes
        var jobs: [TrackSpan] = []
        guard let first = anchors.first, let last = anchors.last else { return [] }
        // The clip bounds limit the work. Loss of identity, not time since
        // the last readable jersey, determines when a local search ends.
        if first.time - window.start > 1.0 / 12 {
            jobs.append(.init(seed: first, end: window.start, destination: nil))
        }
        for (a, b) in zip(anchors, anchors.dropFirst()) where b.time - a.time > 1.0 / 12 {
            jobs.append(.init(seed: a, end: b.time, destination: b))
        }
        if window.end - last.time > 1.0 / 12 {
            jobs.append(.init(seed: last, end: window.end, destination: nil))
        }
        return jobs
    }

    private static func refine(_ movie: AVAsset, duration: Double, window: DetectedShift,
                               color: JerseyColor, search: ClosedRange<Double>? = nil, recoverNumber: String? = nil,
                               localRecoveryOnly: Bool = false, profile: SkaterKitProfile = SkaterKitProfile([]),
                               verifyNumber: String? = nil,
                               progress: @escaping ProgressHandler) async throws -> [PlayerBox] {
        var local = window
        if let search {
            local.start = search.lowerBound
            local.end = search.upperBound
        }
        let jobs = spans(in: local)
        let localShare = recoverNumber == nil ? 1.0 : 0.8
        var extra: [PlayerBox] = []
        for (index, job) in jobs.enumerated() {
            try Task.checkCancellation()
            func run(_ seed: PlayerBox, _ end: Double) async throws -> [PlayerBox] {
                do {
                    return try await follow(movie, duration: duration, seed: seed, end: end,
                                            color: color, includeEnd: job.destination != nil || end < seed.time,
                                            profile: profile, number: verifyNumber ?? recoverNumber, progress: { _ in })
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
            progress(localShare * Double(index + 1) / Double(jobs.count))
        }
        if let number = recoverNumber {
            let positions = MotionContinuity.checked((window.boxes + extra).sorted { $0.time < $1.time })
            let holes = gaps(in: window.start...window.end, positions: positions)
            for (i, gap) in holes.enumerated() {
                try Task.checkCancellation()
                var hits = [PlayerBox]()
                if !localRecoveryOnly {
                    hits = try await sightings(in: movie, range: gap, step: 0.5, number: number, color: color,
                                               profile: profile, recovery: true)
                        .filter { $0.confidence >= 0.55 }
                }
                let left = positions.last { $0.time < gap.lowerBound }
                let right = positions.first { $0.time > gap.upperBound }
                hits = linkedPositions(hits, between: left, and: right)
                if hits.isEmpty {
                    for edge in [left, right].compactMap({ $0 }) where edge.upperBodyOnly != true {
                        // An unreadable frame in this optional pass must not
                        // discard a verified number from the primary scan.
                        do {
                            let readings = try await nearbyNumbers(in: movie, gap: gap, near: edge,
                                                                   number: number, color: color)
                            hits = combining(hits, with: readings)
                        } catch {
                            try Task.checkCancellation()
                        }
                    }
                }
                if !hits.isEmpty {
                    let part = DetectedShift(start: gap.lowerBound, end: gap.upperBound,
                                             confidence: 1, boxes: hits)
                    extra += hits
                    extra += try await refine(movie, duration: duration, window: part, color: color,
                                              profile: profile, verifyNumber: number, progress: { _ in })
                }
                progress(localShare + (1-localShare) * Double(i+1) / Double(holes.count))
            }
        }
        progress(1)
        return extra
    }

    /// Both neighbours are already confirmed. Verify the intervening
    /// pictures before combining them, then track between real sightings.
    /// A gap in the marker remains a gap even inside one continuous shift.
    static func verifiedGap(movie: MovieSource, left: Highlight, right: Highlight, number: String,
                            color: JerseyColor, profile: SkaterKitProfile) async throws -> [PlayerBox]? {
        guard let value = jerseyNumber(number), profile.helmetColour != nil,
              let a = left.boxes.last(where: { $0.confidence >= 0.55 && !$0.unresolvedClick && $0.time <= left.end }),
              let b = right.boxes.first(where: { $0.confidence >= 0.55 && !$0.unresolvedClick && $0.time >= right.start }),
              (3...36).contains(b.time - a.time) else { return nil }
        let asset = try await AnalysisMedia.asset(movie.url)
        let hits = try await observedGap(in: asset, left: a, right: b, number: value, color: color,
                                         profile: profile, wide: true)
        guard MotionContinuity.spansGap(hits, from: a.time, to: b.time) else { return nil }
        let part = DetectedShift(start: a.time, end: b.time, confidence: 1, boxes: [a] + hits + [b])
        let extra = try await refine(asset, duration: movie.duration, window: part, color: color,
                                     profile: profile, verifyNumber: value, progress: { _ in })
        return refinedPositions(anchors: hits, extra: extra).filter { $0.time > a.time && $0.time < b.time }
    }

    static func bridge(movie: MovieSource, left: Highlight, right: Highlight, number: String,
                       color: JerseyColor, profile: SkaterKitProfile,
                       progress: @escaping ProgressHandler) async throws -> [PlayerBox]? {
        guard let a = left.fusionAnchors.last, let b = right.fusionAnchors.first,
              a.time < b.time, let value = jerseyNumber(number) else { return nil }
        let observedEnd = left.boxes.last { $0.time >= a.time && $0.time <= left.end && $0.confidence >= 0.55 } ?? a
        let observedStart = right.boxes.first { $0.time <= b.time && $0.time >= right.start && $0.confidence >= 0.55 } ?? b
        if observedStart.time - observedEnd.time > 12 && profile.helmetColour != nil {
            return try await verifiedGap(movie: movie, left: left, right: right, number: number,
                                         color: color, profile: profile)
        }
        let asset = try await AnalysisMedia.asset(movie.url)
        let step = min(1.5, (b.time-a.time)/4)
        var presence = [Double](), distinct = [Double]()
        let hits = try await sightings(in: asset, range: (a.time+step)...(b.time-step/2),
                                       step: step, number: value, color: color, profile: profile,
                                       recovery: true, presence: { time, unique in
            presence.append(time)
            if unique { distinct.append(time) }
        }, progress: { progress(0.25 * $0) })
        guard bridgeSupported(from: left.end, to: right.start, by: hits,
                              presence: presence, distinct: distinct) else { return nil }

        let first = observedEnd, last = observedStart
        let inside = hits.filter { first.time + 0.08 < $0.time && $0.time < last.time - 0.08 }
        let middle = linkedPositions(inside, between: first, and: last)
        let part = DetectedShift(start: first.time, end: last.time, confidence: 1, boxes: [first] + middle + [last])
        let extra = try await refine(asset, duration: movie.duration, window: part, color: color,
                                     profile: profile, verifyNumber: value) { progress(0.25 + 0.75 * $0) }
        return refinedPositions(anchors: middle, extra: extra)
    }

    /// Only run the more expensive full-frame recognition where the original
    /// scan has no evidence. Keep one sample of clearance from both endpoints.
    static func gaps(in range: ClosedRange<Double>, positions: [PlayerBox]) -> [ClosedRange<Double>] {
        var result: [ClosedRange<Double>] = []
        var start = range.lowerBound
        for point in positions where range.contains(point.time) && point.confidence >= 0.55 {
            if point.time - start >= 0.5 { result.append(start...(point.time - 1.0 / 12)) }
            start = point.time + 1.0 / 12
        }
        if range.upperBound - start >= 0.5 { result.append(start...range.upperBound) }
        return result
    }

    static func continueJoined(movie: MovieSource, limits: ClosedRange<Double>,
                               leading: PlayerBox?, trailing: PlayerBox?, number: String,
                               color: JerseyColor, profile: SkaterKitProfile) async throws -> [PlayerBox] {
        let (asset, duration) = try await open(movie.url)
        let reader = kitReader(asset)
        var additions = [PlayerBox]()
        for (point, limit) in [(leading, limits.lowerBound), (trailing, limits.upperBound)] {
            try Task.checkCancellation()
            guard let point, abs(point.time - limit) > 1.0/12,
                  let sample = await kit(at: point, reader: reader) else { continue }
            let path = try await follow(asset, duration: duration, seed: point, end: limit,
                                        color: color, includeEnd: limit < point.time,
                                        profile: profile.adding([sample]), number: jerseyNumber(number),
                                        progress: { _ in })
            additions += path.filter { abs($0.time - point.time) > 0.04 }
        }
        return additions.sorted { $0.time < $1.time }
    }

    /// Close gaps at a splice by decoding from both real endpoints. Never
    /// interpolate a missing player across a cut, even inside one clip.
    static func repairJoins(url: URL, positions: [PlayerBox], seams: [Double],
                            color: JerseyColor, number: String, profile: SkaterKitProfile) async throws -> [PlayerBox] {
        let points = positions.filter { $0.confidence >= 0.55 && !$0.unresolvedClick }
        let gaps = zip(points, points.dropFirst()).filter { left, right in
            right.time - left.time > 0.145 &&
            seams.contains { $0 >= left.time - 0.04 && $0 <= right.time + 0.04 }
        }
        guard !gaps.isEmpty else { return positions }
        let (movie, duration) = try await open(url)
        var inserted = [PlayerBox]()
        var retries = Set<Double>()
        for (left, right) in gaps {
            try Task.checkCancellation()
            let part = DetectedShift(start: left.time, end: right.time, confidence: 1, boxes: [left, right])
            let samples = try await refine(movie, duration: duration, window: part, color: color,
                                           profile: profile, verifyNumber: jerseyNumber(number), progress: { _ in })
            let inside = samples.filter { $0.time > left.time + 0.04 && $0.time < right.time - 0.04 }
            inserted += refinedPositions(anchors: [], extra: inside)
            retries.insert(right.time)
        }
        guard !inserted.isEmpty else { return positions }
        let existing = positions.map { sample -> PlayerBox in
            var value = sample
            if retries.contains(sample.time) { value.breakBefore = nil }
            return value
        }
        return combining(inserted, with: existing)
    }

    /// Grow from the nearest trusted observation, including an uncovered tail
    /// between that observation and the old cut. Keep manual edits intact.
    static func extend(url: URL, clip: Highlight, to range: ClosedRange<Double>,
                       number: String, color: JerseyColor, profile: SkaterKitProfile = SkaterKitProfile([]),
                       progress: @escaping ProgressHandler = { _ in }) async throws -> [PlayerBox] {
        try Task.checkCancellation()
        let (movie, duration) = try await open(url)
        guard range.lowerBound <= clip.start, clip.end <= range.upperBound,
              range.lowerBound >= 0, clip.start < clip.end else { throw ShiftDetectionError.clip }
        let usable = ReviewTrack(boxes: clip.boxes)
        let points = usable.boxes.filter {
            (clip.start...clip.end).contains($0.time) && $0.time < duration && usable.rect(at: $0.time) != nil
        }
        let trusted = points.filter { $0.numberSeen || $0.selected == true }
        var anchorKits = [SkaterKit]()
        let reader = kitReader(movie)
        for box in [trusted.first, trusted.last].compactMap({ $0 }) {
            if let sample = await kit(at: box, reader: reader) { anchorKits.append(sample) }
        }
        let localProfile = profile.adding(anchorKits)
        var windows: [DetectedShift] = []
        if range.lowerBound < clip.start {
            windows.append(.init(start: range.lowerBound, end: points.first?.time ?? clip.start,
                                 confidence: 1, boxes: Array(points.prefix(1))))
        }
        if range.upperBound > clip.end {
            windows.append(.init(start: points.last?.time ?? clip.end, end: min(duration,range.upperBound),
                                 confidence: 1, boxes: Array(points.suffix(1))))
        }
        var added = [PlayerBox]()
        for (index, window) in windows.enumerated() where window.end > window.start {
            let total = Double(windows.count)
            let extra = try await refine(movie, duration: duration, window: window, color: color,
                                         recoverNumber: jerseyNumber(number), profile: localProfile) {
                progress((Double(index) + $0) / total)
            }
            added += refinedPositions(anchors: [], extra: extra)
        }
        try Task.checkCancellation()
        // Trim controls keep the original positions outside the visible range.
        // Re-extending a trimmed clip must not create a second set of samples.
        progress(1)
        return combining(usable.boxes, with: added)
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
                             resolution: Int, includeEnd: Bool = false, progress: @escaping ProgressHandler,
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
        let frameCount = max(1, Int(ceil(abs(end - start) / step))) + (includeEnd ? 1 : 0)
        let batchSize = resolution > 1280 ? 5 : 10
        var previous: Double?
        var failures = 0
        progress(0)
        for base in stride(from: 0, to: frameCount, by: batchSize) {
            try Task.checkCancellation()
            let limit = min(base + batchSize, frameCount)
            let times = (base..<limit).map {
                if includeEnd && $0 == frameCount - 1 { return frameTime(end) }
                let seconds = start + Double($0) * (forward ? step : -step)
                return frameTime(seconds)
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
