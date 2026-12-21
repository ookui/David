import Foundation

extension Match {
    /// Potential neighbours of a hand-selected player, in source time.
    /// A new selection can ask for anchors before its clip has been inserted.
    func trackingNeighbors(of owner: Highlight) -> [Highlight] {
        guard owner.allowsTrackedMerge else { return [] }
        let reference = owner.technique.referenceID.flatMap(UUID.init(uuidString:))
        let selected = owner.handPositions
        let rejected = clips.filter { $0.sourceID == owner.sourceID && $0.status == .excluded }
        return clips.filter { other in
            other.id != owner.id && other.sourceID == owner.sourceID &&
            other.id != reference && other.allowsTrackedMerge &&
            (other.confidence != nil || !other.boxes.isEmpty) &&
            (other.role.isEmpty || other.role == owner.role) &&
            other.board == RinkBoard() && other.technique == TechniqueRecord() &&
            other.agrees(with: selected) && !rejected.contains { cut in
                (cut.start >= owner.end && cut.end <= other.start) ||
                (cut.end <= owner.start && cut.start >= other.end)
            }
        }.sorted { $0.start < $1.start }
    }

    /// The owner already contains the new bounds and positions. Keep its ID
    /// even if the newly tracked section reaches an earlier clip. Reconsider
    /// nested windows after each expansion, independent of storage order.
    mutating func mergeTracked(into id: UUID, refreshed: ClosedRange<Double>?) -> DetectionChanges {
        guard let index = clips.firstIndex(where: { $0.id == id }) else { return DetectionChanges() }
        var owner = clips[index]
        let candidates = trackingNeighbors(of: owner)
        var members = [owner]
        var selected = owner.handPositions
        var absorbed = [UUID: UUID]()
        var changed = true
        while changed {
            changed = false
            for other in candidates where absorbed[other.id] == nil &&
                other.start <= owner.end + 0.145 && owner.start <= other.end + 0.145 {
                guard other.agrees(with: selected) else { continue }
                selected.merge(other.handPositions) { a, _ in a }
                owner.expand(to: other.start...other.end)
                members.append(other)
                absorbed[other.id] = id
                changed = true
            }
        }
        guard !absorbed.isEmpty else { return DetectionChanges() }
        owner.boxes = Highlight.joinedPositions(members, refreshed: refreshed)
        owner.mergeReviews(members)
        owner.modified = true
        for other in members.dropFirst() {
            owner.favorite = owner.favorite || other.favorite
            owner.moments += other.moments.filter { m in !owner.moments.contains { $0.id == m.id } }
            owner.ink += other.ink.filter { s in !owner.ink.contains { $0.id == s.id } }
            owner.notes += other.notes.filter { n in !owner.notes.contains { $0.id == n.id } }
            if owner.decision == nil {
                owner.decision = other.decision
            } else if let t = other.decision, t != owner.decision, selected[t] == nil,
                      !owner.moments.contains(where: { $0.time == t }) {
                owner.moments.append(Moment(time: t))
            }
        }
        owner.moments.sort { $0.time < $1.time }
        owner.analysis = members.compactMap(\.analysis).first {
            $0.sourceID == owner.sourceID && $0.start <= owner.start && $0.end >= owner.end
        }
        clips[index] = owner
        clips.removeAll { absorbed[$0.id] != nil }
        return DetectionChanges(refreshed: 1, changed: [id], absorbed: absorbed)
    }
}

extension Highlight {
    var allowsTrackedMerge: Bool {
        guard status != .excluded, independentCut != true, start.isFinite, end.isFinite,
              start >= 0, end > start else { return false }
        // Legacy manual cuts already carried a decision and sometimes
        // inherited nearby tracking points, but no edit or detection score.
        return independentCut != nil || modified || confidence != nil || decision == nil
    }

    fileprivate var handPositions: [Double: CGRect] {
        var result = [Double: CGRect]()
        for p in boxes where p.selected == true && !p.unresolvedClick && (start...end).contains(p.time) {
            result[p.time] = p.rect
        }
        return result
    }

    fileprivate func agrees(with selections: [Double: CGRect]) -> Bool {
        boxes.allSatisfy { point in
            guard point.selected == true, !point.unresolvedClick,
                  let other = selections[point.time] else { return true }
            return point.rect == other
        }
    }

    /// Keep the latest confirmed interval as the scan checkpoint. It can be
    /// enlarged towards the front only across other confirmed material.
    fileprivate mutating func mergeReviews(_ members: [Highlight]) {
        let reviewed = members.compactMap { clip -> ClosedRange<Double>? in
            guard clip.status == .kept else { return nil }
            let a = max(clip.start, clip.reviewedFrom ?? clip.start)
            let b = min(clip.end, clip.reviewedThrough ?? clip.end)
            return a < b ? a...b : nil
        }.sorted { $0.upperBound > $1.upperBound }
        guard let latest = reviewed.first else {
            status = members.contains { $0.status == .pending } ? .pending : .unclear
            reviewedFrom = nil
            reviewedThrough = nil
            return
        }
        status = .kept
        var lower = latest.lowerBound
        for span in reviewed.dropFirst() where span.upperBound >= lower - 0.145 {
            lower = min(lower, span.lowerBound)
        }
        reviewedFrom = lower > start ? lower : nil
        reviewedThrough = latest.upperBound < end ? latest.upperBound : nil
    }

    /// Never restore a discarded guess inside the refreshed interval. Keep
    /// independent hand selections and number sightings, then resolve near-
    /// duplicate samples at the seam in favour of the new pass.
    fileprivate static func joinedPositions(_ members: [Highlight], refreshed: ClosedRange<Double>?) -> [PlayerBox] {
        var samples = [(point: PlayerBox, rank: Int)]()
        for (i, clip) in members.enumerated() {
            var previous = -Double.infinity
            for var point in clip.boxes.sorted(by: { $0.time < $1.time })
            where (clip.start...clip.end).contains(point.time) && !point.unresolvedClick {
                // Clear only a boundary inferred from the old gap. A break
                // between two adjacent samples can be a real camera cut.
                if point.time - previous > 0.145 { point.breakBefore = nil }
                previous = point.time
                let anchor = point.selected == true || point.numberSeen
                guard i == 0 || anchor || refreshed?.contains(point.time) != true else { continue }
                let rank = point.selected == true ? 3 : (point.numberSeen ? 2 : (i == 0 ? 1 : 0))
                samples.append((point, rank))
            }
        }
        samples.sort { $0.point.time < $1.point.time }
        var result = [(point: PlayerBox, rank: Int)]()
        for sample in samples {
            if let last = result.last, sample.point.time - last.point.time <= 0.04,
               sample.point.time == last.point.time || min(sample.rank, last.rank) < 2 {
                if sample.rank > last.rank { result[result.count - 1] = sample }
            } else {
                result.append(sample)
            }
        }
        return ShiftDetector.continuousRuns(result.map(\.point))
    }
}

extension Match {
    /// Only the automatic padding is negotiable. A deliberate cut or a
    /// rejection in another part of the recording must survive a correction.
    func trackingBounds(for movie: MovieSource, clip: Highlight?, time: Double) -> ClosedRange<Double> {
        let start = clip?.start ?? time
        let end = clip?.end ?? time
        if clip?.independentCut == true || clip?.status == .excluded { return start...end }
        var lower = source(movie.id)?.url == movie.url ? 0 : (clip?.analysis?.start ?? start)
        var upper = movie.duration
        for other in clips where other.sourceID == movie.id && other.status == .excluded {
            if other.end <= start { lower = max(lower, other.end) }
            if other.start >= end { upper = min(upper, other.start) }
        }
        return min(start, lower)...max(end, upper)
    }
}

extension Highlight {
    mutating func extendTrackedRange(_ bounds: ClosedRange<Double>) {
        if status == .kept {
            if bounds.lowerBound < start { reviewedFrom = reviewedFrom ?? start }
            if bounds.upperBound > end { reviewedThrough = reviewedThrough ?? end }
        }
        expand(to: bounds)
    }
}

extension Match {
    /// A later (or earlier) trusted observation on a joined clip can see
    /// beyond a crossing that stopped the first pass. Only newly absorbed
    /// anchors are considered, so each iteration consumes at least one clip.
    mutating func connectTrackedClips(into id: UUID, movie: MovieSource, refreshed: ClosedRange<Double>?,
                                      profile: SkaterKitProfile) async throws -> [UUID: UUID] {
        var joined = [UUID: UUID]()
        var reach = refreshed
        while true {
            let changes = mergeTracked(into: id, refreshed: reach)
            guard !changes.absorbed.isEmpty else { return joined }
            joined.merge(changes.absorbed) { current, _ in current }
            guard let range = reach, let index = clips.firstIndex(where: { $0.id == id }) else { return joined }
            var owner = clips[index]
            let limits = trackingBounds(for: movie, clip: owner, time: owner.start)
            let anchors = owner.boxes.filter {
                ($0.selected == true || $0.numberSeen) && $0.confidence >= 0.55 &&
                !$0.unresolvedClick && $0.upperBodyOnly != true && limits.contains($0.time)
            }
            let leading = anchors.first.flatMap { $0.time < range.lowerBound - 0.04 ? $0 : nil }
            let trailing = anchors.last.flatMap { $0.time > range.upperBound + 0.04 ? $0 : nil }
            guard leading != nil || trailing != nil else { return joined }
            let additions = try await ShiftDetector.continueJoined(movie: movie, limits: limits,
                leading: leading, trailing: trailing, number: number, color: color, profile: profile)
            guard let first = additions.first, let last = additions.last else { return joined }
            let expanded = min(range.lowerBound, first.time)...max(range.upperBound, last.time)
            let end = min(limits.upperBound, expanded.upperBound + 1.0 / 12)
            owner.extendTrackedRange(expanded.lowerBound...end)
            owner.boxes = ShiftDetector.combining(owner.boxes, with: additions)
            clips[index] = owner
            reach = expanded
        }
    }
}

extension Match {
    /// A positive identification on either side permits a search, never a
    /// merge by time alone. Only inspect the immediately adjacent excerpts.
    mutating func joinSupportedNeighbors(into id: UUID, movie: MovieSource,
                                         profile: SkaterKitProfile) async throws -> [UUID: UUID] {
        guard let clip = clips.first(where: { $0.id == id }), clip.sourceID == movie.id,
              clip.status == .kept, clip.allowsTrackedMerge, clip.hasTrackingEvidence,
              source(movie.id)?.url == movie.url, profile.helmetColour != nil else { return [:] }
        let ordered = clips.filter { $0.sourceID == movie.id }.sorted { $0.start < $1.start }
        guard let i = ordered.firstIndex(where: { $0.id == id }) else { return [:] }
        var joined = [UUID: UUID]()
        for neighbor in [i-1, i+1] where ordered.indices.contains(neighbor) {
            let other = ordered[neighbor]
            guard other.hasTrackingEvidence, other.status == .kept || other.status == .pending,
                  let index = clips.firstIndex(where: { $0.id == id }) else { continue }
            let owner = clips[index]
            guard trackingNeighbors(of: owner).contains(where: { $0.id == other.id }) else { continue }
            let (left, right) = other.start < owner.start ? (other, owner) : (owner, other)
            guard left.end < right.start, right.start - left.end <= 36,
                  let path = try await ShiftDetector.verifiedGap(movie: movie, left: left, right: right,
                      number: number, color: color, profile: profile), !path.isEmpty else { continue }
            try Task.checkCancellation()
            clips[index].extendTrackedRange(left.start...right.end)
            clips[index].boxes = ShiftDetector.combining(owner.boxes, with: path)
            let changes = mergeTracked(into: id, refreshed: nil)
            joined.merge(changes.absorbed) { current, _ in current }
        }
        return joined
    }
}

private extension Highlight {
    var hasTrackingEvidence: Bool {
        let valid = boxes.filter { !$0.unresolvedClick && $0.confidence >= 0.55 && (start...end).contains($0.time) }
        return valid.contains { $0.selected == true } || valid.filter(\.numberSeen).count >= 2
    }
}
