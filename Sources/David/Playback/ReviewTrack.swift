import Foundation

/// Video-space coordinates, normalized from the top left. Playback and export
/// share this lookup so that a missing observation stays missing in both.
struct ReviewTrack: Sendable {
    let boxes: [PlayerBox]

    init(boxes: [PlayerBox]) {
        let sorted = boxes.filter { $0.time.isFinite }.sorted { $0.time < $1.time }
        var samples: [PlayerBox] = []
        for box in sorted {
            if let last = samples.last, last.time == box.time {
                if (last.selected == true) != (box.selected == true),
                   min(last.confidence, box.confidence) >= 0.55 {
                    if box.selected == true { samples[samples.count - 1] = box }
                    continue
                }
                if (last.numberSeen == box.numberSeen && last.confidence <= box.confidence)
                    || (!last.numberSeen && box.numberSeen && box.confidence >= 0.55)
                    || (last.confidence < 0.55 && box.confidence >= 0.55) {
                    samples[samples.count - 1] = box
                }
            } else {
                samples.append(box)
            }
        }
        self.boxes = MotionContinuity.checked(samples)
    }

    func rect(at time: Double) -> CGRect? { location(at: time)?.rect }

    func foot(at time: Double) -> CGPoint? {
        guard let sample = location(at: time), sample.upperBodyOnly != true,
              sample.rect.maxY < 0.999 else { return nil }
        return CGPoint(x: sample.rect.midX, y: sample.rect.maxY)
    }

    private func location(at time: Double) -> PlayerBox? {
        guard time.isFinite, !boxes.isEmpty else { return nil }
        let index = firstIndex(after: time)
        let before = index == 0 ? nil : boxes[index - 1]
        let after = index >= boxes.count ? nil : boxes[index]
        if let before, let after,
           let a = accepted(before), let b = accepted(after),
           continuous(before, after, a, b) {
            let t = CGFloat((time - before.time) / (after.time - before.time))
            var sample = before
            sample.rect = CGRect(x: a.minX + (b.minX - a.minX) * t,
                          y: a.minY + (b.minY - a.minY) * t,
                          width: a.width + (b.width - a.width) * t,
                          height: a.height + (b.height - a.height) * t)
            return sample
        }
        // Never jump across a low-confidence detection or bridge a camera cut.
        let nearest: PlayerBox?
        if let before, let after {
            nearest = (time - before.time <= after.time - time) ? before : after
        } else {
            nearest = before ?? after
        }
        let tolerance = before != nil && after != nil ? 0.035 : 0.075
        guard var nearest, abs(nearest.time - time) <= tolerance,
              let visible = accepted(nearest) else { return nil }
        nearest.rect = visible
        return nearest
    }

    /// Only the most recent continuous run is drawn. A previous identity after
    /// an occlusion must never be connected to a new one with a straight line.
    func trail(at time: Double, duration: Double = 3) -> [CGPoint] {
        guard let sample = location(at: time), sample.upperBodyOnly != true, sample.rect.maxY < 0.999
        else { return [] }
        let current = sample.rect
        var feet = [CGPoint(x: current.midX, y: current.maxY)]
        var index = firstIndex(after: time)
        guard index > 0 else { return feet }
        let previous = boxes[index - 1]
        if index < boxes.count, boxes[index].time - time < time - previous.time {
            let next = boxes[index]
            guard let a = accepted(previous), let b = accepted(next),
                  continuous(previous, next, a, b) else { return feet }
        }
        var next = PlayerBox(time: time, rect: current, numberSeen: previous.numberSeen, upperBodyOnly: previous.upperBodyOnly)
        while index > 0 {
            index -= 1
            let sample = boxes[index]
            guard sample.time >= time - duration, let box = accepted(sample), box.maxY < 0.999,
                  continuous(sample, next, box, next.rect) else { break }
            if sample.time < time {
                feet.append(CGPoint(x: box.midX, y: box.maxY))
            }
            next = sample
        }
        return feet.reversed()
    }

    /// Preserve the same rejected boxes and trajectory breaks when building
    /// timelines for the board. Removing a rejected box alone bridges a gap.
    func skateObservations(in range: ClosedRange<Double>) -> [PlayerBox] {
        var samples = [PlayerBox]()
        var previous: PlayerBox?
        for var box in boxes where range.contains(box.time) {
            guard let rect = accepted(box), box.upperBodyOnly != true, rect.maxY < 0.999 else {
                previous = nil
                continue
            }
            box.rect = rect
            if let previous {
                if !continuous(previous,box,previous.rect,rect) { box.breakBefore = true }
            } else if !samples.isEmpty { box.breakBefore = true }
            previous = box
            samples.append(box)
        }
        return samples
    }

    private func firstIndex(after time: Double) -> Int {
        var low = 0
        var high = boxes.count
        while low < high {
            let mid = low + (high - low) / 2
            if boxes[mid].time <= time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func accepted(_ sample: PlayerBox) -> CGRect? {
        let box = sample.rect
        guard !sample.unresolvedClick, sample.confidence.isFinite, sample.confidence >= 0.55,
              box.minX.isFinite, box.minY.isFinite, box.width.isFinite, box.height.isFinite,
              box.size.width > 0, box.size.height > 0 else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        if bounds.contains(box) { return box }
        let visible = box.intersection(bounds)
        guard !visible.isEmpty, visible.width * visible.height >= box.width * box.height * 0.6 else { return nil }
        return visible
    }

    private func continuous(_ from: PlayerBox, _ to: PlayerBox, _ a: CGRect, _ b: CGRect) -> Bool {
        (from.upperBodyOnly == true) == (to.upperBodyOnly == true) &&
        to.time - from.time <= (from.numberSeen && to.numberSeen ? 1.05 : 0.145) &&
        to.breakBefore != true &&
        max(a.width, b.width) <= 2 * min(a.width, b.width) &&
        max(a.height, b.height) <= 2 * min(a.height, b.height) &&
        abs(a.midX - b.midX) <= (to.time - from.time > 0.2 ? 1.5 : 0.95) * min(a.width, b.width) &&
        abs(a.midY - b.midY) <= 0.42 * min(a.height, b.height)
    }
}
