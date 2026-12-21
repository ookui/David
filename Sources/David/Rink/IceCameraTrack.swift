import Foundation

/// A relative view has no measured goal or blue line. Its centre and scale
/// belong to the shot, rather than to each independently classified frame.
/// Kept with saved advice so an older diagram still maps back to its frame.
struct RelativeIceView: Codable, Equatable {
    let shift: CGPoint
    let far: CGFloat?
    let mid: CGFloat
}

/// Stabilize image coordinates before converting them to board positions.
/// Positive camera motion means a stationary mark moved right or down on
/// screen. Subtract exactly that motion from all players together.
struct IceCameraTrack: Equatable {
    static let verticalLimit: CGFloat = 0.12
    let zone: IceZone
    private let offsets: [CGPoint]
    private let far: CGFloat?
    private let mid: CGFloat

    init?(samples: [IceZoneSample], area: IceZone?, depth: CGRect) {
        guard samples.count > 1,
              samples.contains(where: { $0.zone == .unknown || $0.confidence < 0.75 }) else { return nil }

        // A red stripe or a single weak end-zone vote cannot move the
        // entire team to the other end of the rink. A manual area wins.
        let groups = Dictionary(grouping:samples.filter { $0.zone != .unknown },by:\.zone)
        let dominant = groups.first { _, hits in hits.count * 3 >= samples.count * 2 }
        let zone = area ?? dominant?.key ?? .unknown
        self.zone = zone
        let maxHorizontal: CGFloat
        switch zone {
        case .full: maxHorizontal = 0.025
        case .left,.right: maxHorizontal = 0.11
        case .center,.unknown: maxHorizontal = 0.39
        }

        var shifts: [CGPoint] = []
        var offset = CGPoint.zero
        var horizons: [CGFloat] = []
        for (i, sample) in samples.enumerated() {
            if i > 0 {
                let prior = samples[i-1]
                let dt = sample.time - prior.time
                if dt > 0, dt <= 0.60, let d = sample.cameraShift,
                   abs(d.x) <= 0.16, abs(d.y) <= 0.10 {
                    offset.x = max(-maxHorizontal, min(maxHorizontal, offset.x + d.x))
                    offset.y = max(-Self.verticalLimit, min(Self.verticalLimit, offset.y + d.y))
                } else if dt > 0 {
                    // No displacement evidence: let stale offsets decay
                    // slowly. A failed match is not a pan back to zero.
                    let decay = exp(-min(dt, 0.60)/2.8)
                    offset.x *= decay
                    offset.y *= decay
                }
            }
            shifts.append(offset)
            if let strip = sample.boards, strip.count > 1 {
                let horizon = strip[strip.count/2] - offset.y
                if (0.10...0.80).contains(horizon) { horizons.append(horizon) }
            }
        }
        offsets = shifts
        // The plate is also an exclusion mask. A missed plate must never
        // change the vertical scale or drag the whole team towards the boards.
        let baseline = horizons.isEmpty ? nil : horizons.sorted()[horizons.count/2]
        far = baseline
        mid = min(0.84,max(depth.midY, (baseline ?? 0.0) + 0.115))
    }

    func view(at time: Double, index: Int, samples: [IceZoneSample]) -> RelativeIceView {
        let i = min(max(index,0),offsets.count-1)
        var shift = offsets[i]
        if samples.indices.contains(i+1) {
            let dt = samples[i+1].time - samples[i].time
            if dt > 0 {
                let f = max(0,min(1,(time-samples[i].time)/dt))
                shift.x += (offsets[i+1].x-shift.x)*f
                shift.y += (offsets[i+1].y-shift.y)*f
            }
        }
        return RelativeIceView(shift:shift,far:far,mid:mid)
    }

    /// Preserve a coordinate system across brief failures only when the
    /// background independently supplies the displacement. Synthesized
    /// anchors stay weak; they do not establish reliable geometry by themselves.
    static func bridge(_ samples: [IceZoneSample]) -> [IceZoneSample] {
        guard samples.count >= 2 else { return samples }
        let motion = CameraMotion(samples:samples)
        let trusted = samples.map { $0.confidence >= 0.75 && IceMap(sample:$0).anchored }
        guard trusted.contains(true) else { return samples }
        return samples.enumerated().map { i, sample in
            if trusted[i] { return sample }
            var choices: [Int] = []
            for j in max(0,i-2)...min(samples.count-1,i+2) where trusted[j] {
                if abs(sample.time-samples[j].time) <= 1.05 { choices.append(j) }
            }
            guard let j = choices.min(by:{ abs(samples[$0].time-sample.time) < abs(samples[$1].time-sample.time) }),
                  choices.allSatisfy({ samples[$0].zone == samples[j].zone }),
                  let goal = samples[j].goal, let blue = samples[j].blue,
                  let d = motion.shift(from:samples[j].time,to:sample.time),
                  abs(d.x) < 0.17, abs(d.y) < 0.08 else { return sample }
            let moved = CGPoint(x:goal.x+d.x,y:goal.y+d.y)
            guard ShiftDetector.unit.contains(moved) else { return sample }
            var recovered = sample
            recovered.zone = samples[j].zone
            recovered.goal = moved
            recovered.blue = IceBlueLine(slope:blue.slope,intercept:blue.intercept+d.x-blue.slope*d.y)
            recovered.confidence = min(0.52,sample.confidence)
            return recovered
        }
    }
}
