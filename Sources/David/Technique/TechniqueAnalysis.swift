import Foundation

/// One source of truth for the body crop, the marker and the sampled frames.
/// A tap saved by older versions must not override a selected player's track.
struct TechniqueSubject {
    let review: ReviewTrack
    let inherited: Bool
    let manual: TechniqueTarget?

    init(boxes: [PlayerBox], manual: TechniqueTarget?, local: [PlayerBox] = []) {
        inherited = !boxes.isEmpty
        review = ReviewTrack(boxes: inherited ? boxes : local)
        self.manual = inherited ? nil : manual
    }

    func selection(at time: Double, interval: Double) -> TechniqueSelection? {
        if let rect = review.rect(at: time), review.foot(at: time) != nil {
            return .tracked(rect)
        }
        guard !inherited, review.boxes.isEmpty, let manual,
              abs(manual.seconds - time) <= interval/2 else { return nil }
        return .manual(manual.point)
    }

    func firstAnchor(in range: ClosedRange<Double>) -> Double? {
        let visible = review.boxes.filter {
            range.contains($0.time) && $0.confidence >= 0.55 && $0.upperBodyOnly != true
            && review.foot(at: $0.time) != nil
        }
        return (visible.first { $0.selected == true } ?? visible.first { $0.numberSeen } ?? visible.first)?.time
    }

    /// Do not draw an earlier skeleton at the new player's position while the
    /// next request is running. A pose must still fit the current frame's box.
    func visible(_ snapshot: TechniqueSnapshot?, at time: Double, interval: Double, playing: Bool) -> TechniqueSnapshot? {
        guard let snapshot, abs(snapshot.seconds - time) <= (playing ? min(0.060, 1.6*interval) : 0.001) else { return nil }
        guard let pose = snapshot.pose else { return snapshot }
        switch selection(at: time, interval: interval) {
        case .tracked(let rect):
            guard TechniqueMath.choose([pose], inside: rect) != nil else { return nil }
        case .manual: break
        case nil: return nil
        }
        return snapshot
    }

    func sampleTimes(in range: ClosedRange<Double>, limit: Int = 24) -> [Double] {
        let valid = review.boxes.compactMap { point -> Double? in
            guard range.contains(point.time), review.foot(at: point.time) != nil else { return nil }
            return point.time
        }
        guard limit > 1, valid.count > limit else { return valid }
        return (0..<limit).map { valid[$0 * (valid.count - 1) / (limit - 1)] }
    }
}

struct TechniqueSummary {
    var total = 0
    var processed = 0
    var poses: [TechniqueSnapshot] = []

    var text: String {
        let count = poses.count
        let state = processed < total ? "本机分析 \(processed)/\(total) 帧" : "抽样 \(processed) 帧，匹配关节 \(count) 帧"
        var items = [state]
        func add(_ title: String, values: [Double]) {
            let sorted = values.sorted()
            guard sorted.count >= 3 else { return }
            let mid = sorted.count/2
            let median = (sorted[mid] + sorted[(sorted.count-1)/2])/2
            items.append("\(title)中位数 \(Int(median.rounded()))°")
        }
        add("左膝角", values: poses.compactMap { $0.pose?.leftKnee })
        add("右膝角", values: poses.compactMap { $0.pose?.rightKnee })
        add("躯干倾角", values: poses.compactMap { $0.pose?.lean })
        if processed == total && items.count == 1 {
            items.append("有效角度不足，可暂停后手动测角")
        }
        return items.joined(separator: "  ·  ")
    }

    var bestTime: Double? {
        poses.max { ($0.pose?.points.count ?? 0) < ($1.pose?.points.count ?? 0) }?.seconds
    }
}

/// A frame used only for the current assessment. Store its timestamp, never
/// a copy of the child's image, with the eventual verdict.
struct TechniqueFrame: Sendable {
    let seconds: Double
    let target: CGRect
    let reference: Bool
    let jpeg: Data

    func caption(_ number: Int) -> String {
        let box = [target.minX, target.minY, target.maxX, target.maxY]
            .map { String(Int(($0 * 100).rounded())) }.joined(separator: ",")
        return "图\(number) · \(reference ? "对照" : "本人") · \(TechniqueMath.clock(seconds)) · 身体框 [\(box)]"
    }
}

extension TechniqueSubject {
    /// Do not combine different appearances of the player into one stride.
    /// The broader playback interpolation across two readable numbers is
    /// insufficient for judging a wrist or weight-transfer movement.
    func movementWindow(at time: Double, in range: ClosedRange<Double>) -> ClosedRange<Double>? {
        guard range.contains(time), review.foot(at: time) != nil else { return nil }
        let samples = review.skateObservations(in: range)
        guard let nearest = samples.indices.min(by: {
            abs(samples[$0].time - time) < abs(samples[$1].time - time)
        }), abs(samples[nearest].time - time) <= 0.076 else { return nil }
        func joined(_ i: Int) -> Bool {
            samples[i].breakBefore != true && samples[i].time - samples[i-1].time <= 0.145001
        }
        var a = nearest, b = nearest
        while a > 0 && joined(a) { a -= 1 }
        while b + 1 < samples.count && joined(b + 1) { b += 1 }
        let low = min(time, max(time - 1.2, samples[a].time))
        let high = max(time, min(time + 1.2, samples[b].time))
        guard high - low >= 0.20 else { return nil }
        return low...high
    }

    static func frameTimes(around time: Double, in range: ClosedRange<Double>, reference: Bool) -> [Double] {
        let steps = reference ? [0.6] : [0.12, 0.3, 0.55, 0.85, 1.2]
        var times = [time]
        for step in steps {
            for instant in [max(range.lowerBound, time-step), min(range.upperBound, time+step)] {
                if !times.contains(where:{abs($0-instant) < 0.045}) { times.append(instant) }
            }
        }
        return times.sorted()
    }
}

enum TechniqueObservation {
    static func at(in moments: [Moment], selected: UUID?, time: Double) -> Int? {
        let exact = moments.indices.filter {
            moments[$0].topic.kind == .technique && abs(moments[$0].time-time) < 0.05
        }
        return exact.first { moments[$0].id == selected } ?? exact.min {
            abs(moments[$0].time-time) < abs(moments[$1].time-time)
        }
    }

    static func active(in moments: [Moment], selected: UUID?, at time: Double) -> Int? {
        if let selected, let i = moments.firstIndex(where: { $0.id == selected && $0.topic.kind == .technique }),
           abs(moments[i].time - time) <= 1.25 { return i }
        return at(in:moments, selected:selected, time:time)
    }
}
