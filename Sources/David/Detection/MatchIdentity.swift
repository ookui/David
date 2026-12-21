import AVFoundation
import Foundation

extension Highlight {
    /// In older tracks an unrelated backward pass could land on top of a
    /// manual point. Look for two consecutive steps away, then verify on
    /// actual frames so a fast camera pan alone never initiates a repair.
    var suspectedSwitch: (anchor: PlayerBox, later: PlayerBox)? {
        guard status == .kept, boxes.count > 3 else { return nil }
        let path = boxes.sorted { $0.time < $1.time }
        for i in path.indices where path[i].selected == true && path[i].upperBodyOnly != true {
            let a = path[i]
            guard a.rect.width > 0, (start...end).contains(a.time) else { continue }
            for direction in [1, -1] {
                guard path.indices.contains(i + 2 * direction) else { continue }
                let b = path[i + direction], c = path[i + 2 * direction]
                guard !b.numberSeen, !c.numberSeen, b.selected != true, c.selected != true,
                      abs(b.time - a.time) <= 0.11, abs(c.time - a.time) <= 0.21,
                      abs(b.rect.midX - a.rect.midX) > a.rect.width,
                      abs(c.rect.midX - a.rect.midX) > 2 * a.rect.width else { continue }
                let target = a.time + Double(direction) * 0.5
                if let later = path.first(where: { abs($0.time - target) < 0.055 }),
                   !later.numberSeen, later.selected != true, (start...end).contains(later.time),
                   abs(later.rect.midX - a.rect.midX) > 2 * a.rect.width {
                    return (a, later)
                }
            }
        }
        return nil
    }

    func trackingAnchor(near time: Double) -> PlayerBox? {
        let valid = boxes.filter {
            (start...end).contains($0.time) && $0.confidence >= 0.55 && !$0.unresolvedClick &&
            ($0.selected == true || $0.numberSeen)
        }
        return valid.min {
            if ($0.selected == true) != ($1.selected == true) { return $0.selected == true }
            return abs($0.time - time) < abs($1.time - time)
        }
    }
}

extension Match {
    /// Rebuild from the current match only. Reopening, correcting a
    /// selection or changing a decision never leaves a stale visual model.
    func kitProfile() async throws -> SkaterKitProfile {
        var references = [(URL, PlayerBox)]()
        for clip in kept where clip.independentCut != true {
            guard let movie = playbackSource(clip) else { continue }
            let points = clip.boxes.filter {
                ($0.selected == true || $0.numberSeen) && $0.upperBodyOnly != true &&
                $0.time >= (clip.reviewedFrom ?? clip.start) && $0.time <= (clip.reviewedThrough ?? clip.end) &&
                (clip.start...clip.end).contains($0.time) && $0.confidence >= 0.55
            }
            references += points.map { (movie.url, $0) }
        }
        var samples = [SkaterKit]()
        var readers = [URL: AVAssetImageGenerator]()
        for (url, box) in references.suffix(12) {
            try Task.checkCancellation()
            if readers[url] == nil, let asset = try? await AnalysisMedia.asset(url) {
                readers[url] = ShiftDetector.kitReader(asset)
            }
            guard let reader = readers[url], let kit = await ShiftDetector.kit(at: box, reader: reader) else { continue }
            samples.append(kit)
        }
        try Task.checkCancellation()
        return SkaterKitProfile(samples)
    }
}

extension ShiftDetector {
    static func kitReader(_ asset: AVAsset) -> AVAssetImageGenerator {
        let reader = AVAssetImageGenerator(asset: asset)
        reader.appliesPreferredTrackTransform = true
        reader.maximumSize = CGSize(width: 1920, height: 1920)
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        return reader
    }

    static func kit(at box: PlayerBox, reader: AVAssetImageGenerator) async -> SkaterKit? {
        guard box.upperBodyOnly != true, box.time.isFinite,
              let frame = try? await reader.image(at: frameTime(box.time)),
              abs(frame.actualTime.seconds - box.time) < 0.05,
              JerseyRegion.isPlayer(frame.image, rect: box.rect),
              !RefereeUniform.matches(frame.image, rect: box.rect) else { return nil }
        return SkaterKit.sample(frame.image, rect: box.rect)
    }

    struct KitCandidate {
        var box: PlayerBox
        let kit: SkaterKit
    }

    /// The same person reported by two overlapping Vision tiles is one
    /// candidate. A different, similarly dressed teammate is a reason to wait.
    static func equipmentMatch(_ people: [KitCandidate], profile: SkaterKitProfile,
                               presence: ((Double, Bool) -> Void)? = nil) -> PlayerBox? {
        let ranked = people.compactMap { candidate -> (KitCandidate, Double)? in
            guard !profile.contradicts(candidate.kit),
                  let score = profile.similarity(to: candidate.kit) else { return nil }
            return (candidate, score)
        }.sorted { $0.1 > $1.1 }
        guard let (winner, score) = ranked.first, score >= 0.80,
              profile.distinctiveMatch(to: winner.kit) else { return nil }
        // A close contest does not locate a particular player. Record
        // only a time, never a coordinate, to support an already known shift.
        let contested = ranked.dropFirst().contains(where: {
            let margin = profile.distinctiveMatch(to: $0.0.kit) ? 0.055 : 0.035
            return score - $0.1 < margin && overlap(winner.box.rect, $0.0.box.rect) < 0.40
        })
        presence?(winner.box.time, !contested)
        guard !contested else { return nil }
        var point = winner.box
        point.numberSeen = false
        point.selected = nil
        point.confidence = min(0.74, 0.65 + (score - 0.80) * 0.50)
        return point
    }

    static func compatibleMotion(_ a: PlayerBox, _ b: PlayerBox) -> Bool {
        let dt = abs(a.time - b.time)
        guard dt > 0, dt <= 3.1, (0.45...2.2).contains(a.rect.height / max(0.001,b.rect.height)) else { return false }
        let scale = max(a.rect.height, b.rect.height)
        return abs(a.rect.midX - b.rect.midX) <= max(a.rect.width,b.rect.width) + min(0.38, dt * max(0.14, 2.6 * scale))
            && abs(a.rect.midY - b.rect.midY) <= scale * 0.55 + min(0.17, dt * 0.09)
    }
}

extension ShiftDetector {
    /// Appearance cannot start an unprompted detection. In a global pass it
    /// can only extend a verified number. During a recovery the identity has
    /// already been established by the adjoining track or a manual selection.
    static func supported(_ candidates: [PlayerBox], numbers: [PlayerBox], recovery: Bool) -> [PlayerBox] {
        let ordered = (numbers + candidates).sorted { $0.time < $1.time }
        guard !ordered.isEmpty else { return [] }
        var keep = Set<Double>()
        for sequence in [ordered, Array(ordered.reversed())] {
            var distance = Double.infinity
            for i in sequence.indices {
                let p = sequence[i]
                if p.numberSeen { distance = 0; keep.insert(p.time); continue }
                guard i > 0, compatibleMotion(sequence[i-1], p) else {
                    distance = .infinity
                    continue
                }
                distance += abs(p.time - sequence[i-1].time)
                if distance <= 12 || recovery {
                    keep.insert(p.time)
                    if recovery { keep.insert(sequence[i-1].time) }
                }
            }
        }
        return ordered.filter { keep.contains($0.time) }
    }

    /// Pairs of similar jerseys anywhere on the rink can support the *timing*
    /// of a shift. For drawing a label they need a path to the person we
    /// actually followed. Walk from both sides, discarding disconnected runs.
    static func linkedPositions(_ hits: [PlayerBox], between left: PlayerBox?, and right: PlayerBox?) -> [PlayerBox] {
        let ordered = hits.sorted { $0.time < $1.time }
        var keep = Set<Double>()
        func walk(_ points: [PlayerBox], from edge: PlayerBox?) {
            var previous = edge
            var anchor = edge
            for point in points {
                if point.numberSeen || point.selected == true {
                    anchor = point
                } else {
                    guard let start = anchor, let last = previous,
                          abs(point.time - start.time) <= 6,
                          abs(point.time - last.time) <= 1.6,
                          compatibleMotion(last, point) else {
                        // Do not jump over an incompatible observation just
                        // because a later, wider time window admits it.
                        previous = nil
                        continue
                    }
                }
                keep.insert(point.time)
                previous = point
            }
        }
        walk(ordered, from: left)
        walk(ordered.reversed(), from: right)
        return ordered.filter { keep.contains($0.time) }
    }

    static func bridgeSupported(from end: Double, to start: Double, by hits: [PlayerBox],
                                presence: [Double] = [], distinct: [Double] = []) -> Bool {
        guard start > end else { return true }
        let inGap = hits.filter { $0.time >= end - 0.5 && $0.time <= start + 0.5 }
        if inGap.contains(where: \.numberSeen) { return true }
        func reachesAcross(_ times: [Double]) -> Bool {
            guard let first = times.first, let last = times.last, last - first >= 1,
                  first <= end + 6.1, last >= start - 6.1 else { return false }
            return zip(times,times.dropFirst()).allSatisfy { $1 - $0 <= 10 }
        }
        let interval = (end - 4)...(start + 4)
        let times = hits.map(\.time).filter(interval.contains).sorted()
        if !inGap.isEmpty && reachesAcross(times) { return true }

        // The question for a cut is whether play continued. An isolated
        // distinctive observation, confirmed by a second view of the same
        // equipment, can support timing but never becomes a marker. Require
        // an actual track, observations on both sides and a visible middle.
        let middle = (end + start) / 2
        let sightings = Set(presence.filter(interval.contains)).sorted()
        let repeated = distinct.filter { time in
            presence.contains { abs($0 - time) >= 0.25 && abs($0 - time) <= 3.1 }
        }
        let edges = hits.map(\.time) + repeated
        guard times.count >= 2, sightings.count >= 3, reachesAcross(sightings),
              sightings.contains(where: { abs($0 - middle) <= min(3, (start-end)/2) }),
              edges.contains(where: { $0 >= end - 6.1 && $0 < middle }),
              edges.contains(where: { $0 > middle && $0 <= start + 6.1 })
        else { return false }
        return true
    }
}

extension ShiftDetector {
    /// A turn can destroy the patch match while two independent body
    /// regions remain visible. Search between the two known positions, but
    /// only draw live human detections. Never render the predicted line.
    static func fillCrossings(in movie: AVAsset, path: [PlayerBox], number: String,
                              color: JerseyColor, profile: SkaterKitProfile) async throws -> [PlayerBox] {
        guard profile.helmetColour != nil else { return [] }
        var extra = [PlayerBox]()
        for (left, right) in zip(path, path.dropFirst()) {
            let span = right.time - left.time
            if span >= 0.65 && span <= 5.5 {
                let observed = try await observedGap(in: movie, left: left, right: right, number: number,
                                                     color: color, profile: profile, wide: false)
                if !observed.isEmpty {
                    extra += observed
                    continue
                }
            }
            guard span >= 0.22, span <= reacquireWindow, compatibleMotion(left, right),
                  left.upperBodyOnly != true, right.upperBodyOnly != true else { continue }
            var observations = [PlayerBox]()
            try await read(movie: movie, from: left.time + 1.0/12, to: right.time - 0.04,
                           step: 1.0/12, resolution: 1920, progress: { _ in }) { image, time in
                guard time > left.time + 0.04, time < right.time - 0.04 else { return true }
                let a = left.rect, b = right.rect, f = (time - left.time) / span
                let expected = CGRect(x: a.minX + f * (b.minX - a.minX), y: a.minY + f * (b.minY - a.minY),
                                      width: a.width + f * (b.width - a.width), height: a.height + f * (b.height - a.height))
                let matches = people(near: expected, in: image).filter { body in
                    abs(body.midX - expected.midX) < 2.0 * expected.width &&
                    abs(body.midY - expected.midY) < 0.55 * expected.height &&
                    (0.65...1.5).contains(body.height / expected.height) &&
                    JerseyRegion.isPlayer(image, rect: body) && !RefereeUniform.matches(image, rect: body) &&
                    SkaterKit.sample(image, rect: body).map { profile.confirmsEquipment($0) && !profile.contradicts($0) } == true
                }
                guard matches.count == 1, let rect = matches.first else { return true }
                var conflict = false
                _ = try? recognizeJerseys(in: image, people: [rect], at: time, number: number,
                                          color: color, otherNumber: { _ in conflict = true })
                if !conflict { observations.append(PlayerBox(time: time, rect: rect, confidence: 0.69)) }
                return true
            }
            // Keep only runs connected to an endpoint in at least one
            // direction. An isolated person in the middle cannot restart.
            for (edge, pass) in [(left, observations), (right, Array(observations.reversed()))] {
                var previous = edge
                for point in pass {
                    guard abs(point.time - previous.time) <= 0.145,
                          compatibleMotion(previous, point) else { break }
                    extra.append(point)
                    previous = point
                }
            }
        }
        return ReviewTrack(boxes: extra).boxes
    }
}
