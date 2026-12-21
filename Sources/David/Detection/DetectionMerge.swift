import Foundation

enum SourceScanMode {
    case resume, full

    func start(in match: Match, for movie: MovieSource) -> Double {
        self == .full ? 0 : match.scanStart(for: movie)
    }
}

extension Match {
    /// Progress belongs to the recording, even when a game is split or joined.
    /// Reverting a decision to pending immediately moves its checkpoint back.
    func scanStart(for movie: MovieSource) -> Double {
        let end = clips.lazy.filter {
            $0.sourceID == movie.id && ($0.status == .kept || $0.status == .excluded)
        }.map { min($0.end, $0.reviewedThrough ?? $0.end) }.max() ?? 0
        return min(movie.duration, max(0, end))
    }

    func continuation(for movie: MovieSource, at time: Double) -> PlayerBox? {
        guard time > 0 else { return nil }
        return clips.lazy.filter {
            $0.sourceID == movie.id && $0.status == .kept && $0.start < time && $0.end >= time
        }.flatMap(\.boxes).filter {
            $0.time <= time && time - $0.time <= 0.145 && $0.confidence >= 0.55 &&
            $0.rect.width >= 0.003 && $0.rect.height >= 0.003 && ShiftDetector.unit.contains($0.rect)
        }.max { $0.time < $1.time }
    }

    /// Recheck legacy machine-only suggestions on a successful rescan.
    /// A missing detection is not proof of a false positive. Require a
    /// striped shirt at every original number sighting.
    func unreviewedAnchors(for movie: UUID, from lower: Double) -> [UUID: [PlayerBox]] {
        var anchors = [UUID: [PlayerBox]]()
        for clip in clips where clip.sourceID == movie && clip.start >= lower &&
            clip.canFoldIntoDetection && clip.moments.isEmpty && clip.notes.isEmpty && clip.ink.isEmpty &&
            !clip.favorite && clip.decision == nil && clip.reviewedThrough == nil && clip.analysis == nil {
            let hits = clip.boxes.filter(\.numberSeen)
            if !hits.isEmpty, hits.allSatisfy({ $0.time >= lower }) { anchors[clip.id] = hits }
        }
        return anchors
    }

    mutating func discardOfficials(_ officials: [PlayerBox], for movie: UUID, from lower: Double,
                                   preserving references: Set<UUID>) -> Set<UUID> {
        guard !officials.isEmpty else { return [] }
        let rejected = unreviewedAnchors(for: movie, from: lower).filter {
            !references.contains($0.key) && $0.value.allSatisfy(officials.contains)
        }
        let ids = Set(rejected.keys)
        clips.removeAll { ids.contains($0.id) }
        return ids
    }

    struct DetectionChanges {
        var added = 0
        var refreshed = 0
        var changed: [UUID] = []
        var absorbed: [UUID: UUID] = [:]
    }

    /// Only after a successful full scan may an unedited machine suggestion
    /// be replaced. Work on the live record, including notes made mid-scan.
    mutating func applyFullRescan(_ results: [DetectedShift], for movie: MovieSource,
                                  preserving references: Set<UUID>) -> (DetectionChanges, Set<UUID>) {
        let old = clips.filter { clip in
            clip.sourceID == movie.id && clip.canFoldIntoDetection && !references.contains(clip.id) &&
            !clip.favorite && clip.decision == nil && clip.reviewedThrough == nil && clip.reviewedFrom == nil &&
            clip.moments.isEmpty && clip.ink.isEmpty && clip.notes.isEmpty && clip.analysis == nil
        }
        let removed = Set(old.map(\.id))
        clips.removeAll { removed.contains($0.id) }

        // The detector sees the entire movie, even when the resume clock is
        // at EOF. Do not import a second copy of a deliberately reviewed
        // interval, or connect two fresh runs through a rejected interval.
        let locked = clips.filter {
            $0.sourceID == movie.id && $0.independentCut != true && $0.start < $0.end
        }.sorted { $0.start < $1.start }
        var available = [ClosedRange<Double>]()
        var cursor = 0.0
        for clip in locked {
            if clip.start > cursor { available.append(cursor...clip.start) }
            cursor = max(cursor, clip.end)
        }
        if cursor < movie.duration { available.append(cursor...movie.duration) }

        var changes = DetectionChanges()
        for range in available {
            let pieces = results.compactMap { result -> DetectedShift? in
                let low = max(result.start, range.lowerBound), high = min(result.end, range.upperBound)
                guard high > low else { return nil }
                let points = result.boxes.filter { point in
                    (low...high).contains(point.time) &&
                    (point.time > range.lowerBound || range.lowerBound == 0) &&
                    (point.time < range.upperBound || range.upperBound == movie.duration)
                }
                guard !points.isEmpty else { return nil }
                return DetectedShift(start: low, end: high, confidence: result.confidence, boxes: points)
            }
            guard !pieces.isEmpty else { continue }
            var fresh = Match(movies: [movie])
            let added = fresh.applyDetections(pieces, for: movie.id)
            changes.changed += added.changed
            changes.added += added.added
            clips += fresh.clips
        }
        return (changes, removed)
    }

    /// Use the already reviewed clip as the owner of a continuation. A later
    /// detection can bridge older pending clips or another new window.
    mutating func applyDetections(_ results: [DetectedShift], for movie: UUID,
                                  from lower: Double = 0) -> DetectionChanges {
        var changes = DetectionChanges()
        let original = Set(clips.map(\.id))
        let limit = source(movie)?.duration ?? .infinity
        for result in results.sorted(by: { $0.start < $1.start }) {
            let start = max(lower, result.start), end = min(limit, result.end)
            guard end > start else { continue }
            let points = result.boxes.filter { (start...end).contains($0.time) }
            guard !points.isEmpty else { continue }
            let candidates = clips.indices.filter { i in
                let c = clips[i]
                guard c.sourceID == movie, c.status != .excluded, c.independentCut != true, c.end >= lower,
                      c.confidence != nil || c.status == .kept || c.boxes.contains(where: { $0.selected == true })
                else { return false }
                return c.intersects(start...end)
            }
            guard let owner = candidates.max(by: { clips[$0].mergePriority < clips[$1].mergePriority }) else {
                var new = Highlight(sourceID: movie, start: start, end: end,
                                    boxes: ShiftDetector.continuousRuns(ReviewTrack(boxes: points).boxes),
                                    confidence: result.confidence)
                if let selection = points.first(where: { $0.selected == true }) {
                    new.confidence = nil
                    new.modified = true
                    new.decision = selection.time
                    new.ink = source(movie)?.strokes ?? []
                }
                clips.append(new)
                changes.changed.append(new.id)
                continue
            }

            var clip = clips[owner]
            // A correction owns its interval. Scanning the suffix never
            // changes reviewed coordinates, including the last frame.
            let frozen = clip.modified || clip.confidence == nil || clip.end <= lower
            let protectedEnd = max(clip.start, min(clip.reviewedThrough ?? clip.end, clip.end))
            let protectedRange = frozen ? clip.start...protectedEnd : nil
            let incoming = points.filter { !frozen || $0.time < clip.start || $0.time > protectedEnd }
            guard !incoming.isEmpty else { continue }
            clip.boxes = frozen ? ShiftDetector.combining(clip.boxes, with: incoming)
                                : ShiftDetector.combining(incoming, with: clip.boxes)
            if clip.status == .kept, let boundary = clip.reviewedThrough, start <= boundary + 0.145 {
                clip.reviewedThrough = end >= clip.end ? nil : max(boundary, end)
            }
            clip.expand(to: start...end)
            if !frozen {
                let hits = clip.boxes.filter(\.numberSeen)
                if !hits.isEmpty {
                    clip.confidence = hits.reduce(0) { $0 + $1.confidence } / Double(hits.count)
                }
            }
            if incoming.contains(where: { $0.selected == true }) { clip.modified = true }
            clips[owner] = clip
            if !changes.changed.contains(clip.id) { changes.changed.append(clip.id) }
            let absorbed = foldPending(into: clip.id, from: lower, protecting: protectedRange)
            for old in absorbed {
                for (id, target) in changes.absorbed where target == old { changes.absorbed[id] = clip.id }
                changes.absorbed[old] = clip.id
            }
        }
        changes.changed.removeAll { changes.absorbed[$0] != nil }
        changes.refreshed = changes.changed.filter { original.contains($0) }.count
        changes.added = changes.changed.count - changes.refreshed
        return changes
    }

    /// An explicit trim and a new detection share the same joining rules.
    /// Never delete independent edits, exclusions or a second tactical board.
    mutating func foldPending(into id: UUID, from lower: Double, protecting range: ClosedRange<Double>?) -> [UUID] {
        guard let index = clips.firstIndex(where: { $0.id == id }), clips[index].status != .excluded else { return [] }
        var owner = clips[index]
        var folded = Set<UUID>()
        for other in clips where other.sourceID == owner.sourceID && other.id != id &&
            other.end > lower && other.start >= min(lower, owner.start) &&
            other.intersects(owner.start...owner.end) && other.canFoldIntoDetection {
            let preserved = other.boxes.filter { $0.time >= lower && range?.contains($0.time) != true }
            owner.boxes = ShiftDetector.combining(owner.boxes, with: preserved)
            if owner.status == .kept, other.end > owner.end, owner.reviewedThrough == nil {
                // An older pending clip can extend beyond the fresh evidence.
                // Keep that tail eligible for the next scan.
                owner.reviewedThrough = owner.end
            }
            owner.expand(to: max(lower, other.start)...other.end)
            owner.favorite = owner.favorite || other.favorite
            if owner.decision == nil { owner.decision = other.decision }
            owner.moments += other.moments.filter { m in !owner.moments.contains { $0.id == m.id } }
            owner.moments.sort { $0.time < $1.time }
            owner.notes += other.notes.filter { n in !owner.notes.contains { $0.id == n.id } }
            owner.ink += other.ink.filter { s in !owner.ink.contains { $0.id == s.id } }
            folded.insert(other.id)
        }
        if !folded.isEmpty {
            clips[index] = owner
            clips.removeAll { folded.contains($0.id) }
        }
        return Array(folded)
    }
}

extension Highlight {
    fileprivate var mergePriority: (Int, Double) {
        (status == .kept ? 3 : (modified ? 2 : (canFoldIntoDetection ? 0 : 1)), length)
    }

    fileprivate var canFoldIntoDetection: Bool {
        independentCut != true && confidence != nil && status == .pending && !modified && role.isEmpty &&
        !boxes.contains { $0.selected == true } && board == RinkBoard() && technique == TechniqueRecord()
    }

    fileprivate func intersects(_ range: ClosedRange<Double>) -> Bool {
        // One tracking sample plus source-frame rounding.
        start <= range.upperBound + 0.145 && range.lowerBound <= end + 0.145
    }

    mutating func expand(to range: ClosedRange<Double>) {
        if range.lowerBound < start, technique.leftOffset != 0 {
            technique.leftOffset += start - range.lowerBound
        }
        start = min(start, range.lowerBound)
        end = max(end, range.upperBound)
    }
}

extension ShiftDetector {
    /// Different scans may sample the same frame at slightly different times.
    /// Replace only observations for which a new one exists, never a whole
    /// padded time range. Existing hand selections have highest priority.
    static func combining(_ preferred: [PlayerBox], with existing: [PlayerBox]) -> [PlayerBox] {
        let fresh = preferred.sorted { $0.time < $1.time }
        let old = existing.sorted { $0.time < $1.time }
        var i = 0, samples = [PlayerBox]()
        for point in old {
            while i < fresh.count && fresh[i].time < point.time - 0.04 {
                samples.append(fresh[i])
                i += 1
            }
            if i == fresh.count || fresh[i].time > point.time + 0.04 {
                samples.append(point)
            } else if point.selected == true {
                samples.append(point)
                i += 1
            }
        }
        samples += fresh.dropFirst(i)
        return continuousRuns(ReviewTrack(boxes: samples).boxes)
    }
}
