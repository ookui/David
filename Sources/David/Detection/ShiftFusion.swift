import Foundation

extension Match {
    /// Candidate thumbnails in long recordings can be tens of seconds apart.
    /// The cut padding is neither evidence of a new shift nor proof that the
    /// skater stayed on the ice. Only propose nearby gaps for video inspection.
    func fusionPairs(for sourceID: UUID) -> [(Highlight, Highlight)] {
        let ordered = clips.filter { $0.sourceID == sourceID }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.end != $1.end { return $0.end > $1.end }
            return $0.id.uuidString < $1.id.uuidString
        }
        var pairs = [(Highlight, Highlight)]()
        var previous: Highlight?
        for next in ordered {
            guard let first = next.fusionAnchors.first else {
                // An intervening rejection, unresolved review or independent
                // cut must not become part of an automatically accepted gap.
                previous = nil
                continue
            }
            if let left = previous, let last = left.fusionAnchors.last {
                let gap = next.start - left.end
                if gap <= 0.145 || (gap <= 20 && first.time - last.time <= 50) {
                    pairs.append((left, next))
                }
                // A short, fully contained selection must not hide a longer
                // interval that also overlaps the following selection.
                if left.end >= next.end { continue }
            }
            previous = next
        }
        return pairs
    }

    /// Recompute eligibility after asynchronous analysis. The right ID is
    /// present only for verified gaps. An empty path signifies identity
    /// evidence without publishable positions during the occlusion.
    mutating func fuseShifts(for sourceID: UUID, bridges: [UUID: [PlayerBox]], eligible: Set<UUID>? = nil) -> DetectionChanges {
        var changes = DetectionChanges()
        let indices = Dictionary(uniqueKeysWithValues: clips.indices.map { (clips[$0].id, $0) })
        for (left, right) in fusionPairs(for: sourceID) {
            guard eligible?.contains(right.id) != false else { continue }
            let owner = changes.absorbed[left.id] ?? left.id
            guard let index = indices[owner],
                  right.start <= left.end + 0.145 || bridges[right.id] != nil else { continue }
            let path = bridges[right.id] ?? []
            guard clips[index].joinShift(right, path: path) else { continue }
            changes.absorbed[right.id] = owner
            if !changes.changed.contains(owner) { changes.changed.append(owner) }
        }
        if !changes.absorbed.isEmpty {
            clips.removeAll { changes.absorbed[$0.id] != nil }
            changes.refreshed = changes.changed.count
        }
        return changes
    }
}

extension Highlight {
    var fusionAnchors: [PlayerBox] {
        guard status == .kept, reviewedFrom == nil, reviewedThrough == nil, independentCut != true,
              start.isFinite, end.isFinite, end > start,
              role.isEmpty, board == RinkBoard(), technique == TechniqueRecord() else { return [] }
        // Legacy explicit cuts inherited nearby player boxes. They set a
        // decision time but had neither a detection score nor a tracking edit.
        if independentCut == nil && !modified && confidence == nil && decision != nil { return [] }
        return boxes.filter {
            !$0.unresolvedClick && ($0.selected == true || $0.numberSeen) && $0.confidence >= 0.55 &&
            (start...end).contains($0.time) && !$0.rect.isEmpty && ShiftDetector.unit.contains($0.rect)
        }.sorted { $0.time < $1.time }
    }

    fileprivate mutating func joinShift(_ other: Highlight, path: [PlayerBox]) -> Bool {
        var selections = [Double: PlayerBox]()
        for point in boxes + other.boxes where point.selected == true {
            if let prior = selections[point.time], prior.rect != point.rect { return false }
            selections[point.time] = point
        }
        let span = start...max(end, other.end)
        let after = fusionAnchors.last?.time ?? end
        let before = other.fusionAnchors.first?.time ?? other.start
        let extra = path.filter { $0.time > after && $0.time < before && $0.confidence >= 0.55 &&
            !$0.rect.isEmpty && ShiftDetector.unit.contains($0.rect) }
        // Do not mark the first sample after a gap as discontinuous before
        // the bridge is applied. It may now have an immediate predecessor.
        let observations = other.start < end
            ? ShiftDetector.combining(boxes, with: other.boxes) : boxes + other.boxes
        let combined = ShiftDetector.combining(observations, with: extra)
        // The usual 40 ms duplicate tolerance must never drop two distinct
        // hand selections or replace either with a computed position.
        var byTime = Dictionary(uniqueKeysWithValues: combined.map { ($0.time, $0) })
        for point in boxes + other.boxes where point.numberSeen && byTime[point.time]?.numberSeen != true {
            byTime[point.time] = point
        }
        byTime.merge(selections) { _, selected in selected }
        boxes = ShiftDetector.continuousRuns(Array(byTime.values))

        expand(to: span)
        modified = modified || other.modified
        favorite = favorite || other.favorite
        if other.confidence == nil { confidence = nil }
        moments += other.moments.filter { item in !moments.contains { $0.id == item.id } }
        notes += other.notes.filter { item in !notes.contains { $0.id == item.id } }
        ink += other.ink.filter { item in !ink.contains { $0.id == item.id } }
        if decision == nil {
            decision = other.decision
        } else if let time = other.decision, decision != time, selections[time] == nil,
                  !moments.contains(where: { $0.time == time }) {
            // A non-selection decision without its own record is still a
            // deliberate observation. Keep it addressable in the joined clip.
            moments.append(Moment(time: time))
        }
        moments.sort { $0.time < $1.time }
        // Never advertise a short cached excerpt as the entire joined shift.
        // The store can export a new file without overwriting either original.
        analysis = [analysis, other.analysis].compactMap { $0 }.first {
            $0.sourceID == sourceID && $0.start <= start && $0.end >= end
        }
        return true
    }
}

/// Identity inputs and boundaries of a previously inspected gap. The same
/// clip ID can acquire a different neighbour as the reviewer makes edits.
struct ShiftPair: Equatable {
    let source: URL
    let match: UUID
    let number: String
    let color: JerseyColor
    let leftID, rightID: UUID
    let end, start: Double
    let leftAnchor, rightAnchor: PlayerBox?

    init(_ movie: MovieSource, _ left: Highlight, _ right: Highlight, _ game: Match) {
        source = movie.url
        match = game.id
        number = game.number
        color = game.color
        leftID = left.id
        rightID = right.id
        end = left.end
        start = right.start
        leftAnchor = left.fusionAnchors.last
        rightAnchor = right.fusionAnchors.first
    }
}
