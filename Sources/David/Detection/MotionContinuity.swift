import Foundation

/// Compare positions in body widths and heights. A pan can move everyone
/// very quickly, but it cannot explain an excursion to another player and
/// back while the two outer tracks continue on their original course.
enum MotionContinuity {
    private static func distance(_ a: PlayerBox, _ b: PlayerBox) -> Double {
        let w = max(0.001, max(a.rect.width, b.rect.width))
        let h = max(0.001, max(a.rect.height, b.rect.height))
        return hypot((a.rect.midX - b.rect.midX) / w, 2 * (a.rect.midY - b.rect.midY) / h)
    }

    /// Ordered, unique input. Preserve explicit clicks and verified numbers
    /// even when a later recording has a different camera position.
    static func checked(_ points: [PlayerBox]) -> [PlayerBox] {
        guard points.count > 2 else { return points }
        var cuts = [Int]()
        for i in 1..<points.count {
            let a = points[i-1], b = points[i]
            if b.time - a.time > 0.145 || distance(a,b) > 1.45 { cuts.append(i) }
        }
        guard cuts.count >= 2 else { return points }
        var discarded = IndexSet()
        for (n, lo) in cuts.enumerated() {
            let left = points[lo-1], first = points[lo]
            let entering = distance(left, first)
            guard entering > 1.45, first.time - left.time < 1.6 else { continue }
            var cursor = lo
            for hi in cuts.dropFirst(n+1) {
                let last = points[hi-1], right = points[hi]
                guard last.time - first.time <= 5, right.time - left.time <= 6 else { break }
                guard !points[cursor..<hi].contains(where: { $0.selected == true || $0.numberSeen }) else { break }
                cursor = hi
                let leaving = distance(last, right)
                guard leaving > 1.45, right.time - last.time < 1.6 else { continue }
                let dx = first.rect.midX - left.rect.midX, dy = first.rect.midY - left.rect.midY
                let ex = right.rect.midX - last.rect.midX, ey = right.rect.midY - last.rect.midY
                let reversal = dx * ex + dy * ey < -0.35 * hypot(dx,dy) * hypot(ex,ey)
                let short = right.time - left.time < 0.6
                let jump = (first.time - left.time < 0.22 && entering > 2.8) ||
                           (right.time - last.time < 0.22 && leaving > 2.8)
                guard reversal, jump || (short && min(entering, leaving) > 1.7) ||
                      min(entering, leaving) > 3.4 else { continue }
                // The excursion must lie outside the direct path. In
                // particular keep a sustained high-speed pan through a gap.
                let direct = distance(left, right)
                guard direct < (entering + leaving) * 0.86 else { continue }
                discarded.insert(integersIn: lo..<hi)
                break
            }
        }
        guard !discarded.isEmpty else { return points }
        var result = [PlayerBox]()
        for (i, var point) in points.enumerated() where !discarded.contains(i) {
            if i > 0 && discarded.contains(i - 1) { point.breakBefore = true }
            result.append(point)
        }
        return result
    }
}

extension MotionContinuity {
    /// One visible player on either side of an empty rink is not continuous
    /// evidence. Require coverage through the middle of the missing interval.
    static func spansGap(_ observations: [PlayerBox], from start: Double, to end: Double) -> Bool {
        let ordered = observations.filter { $0.time > start && $0.time < end }.sorted { $0.time < $1.time }
        let times = ordered.map(\.time)
        guard end - start >= 3, end - start <= 36, let first = times.first, let last = times.last,
              first - start <= 3, end - last <= 3, first < (start + end) / 2, last > (start + end) / 2,
              times.count >= max(4, Int((end - start) * 0.75)) else { return false }
        return zip(ordered, ordered.dropFirst()).allSatisfy { a, b in
            let dt = b.time - a.time
            guard dt >= 0.035, dt <= 4.1 else { return false }
            // Two separate groups of similarly dressed skaters are not
            // a bridge just because each has its own supporting frames.
            return dt > 1.6 || ShiftDetector.compatibleMotion(a, b)
        }
    }

    static func supported(_ observations: [PlayerBox], cadence: Double) -> [PlayerBox] {
        func near(_ a: PlayerBox, _ b: PlayerBox) -> Bool {
            let dt = abs(a.time - b.time)
            let horizon = cadence >= 0.5 ? 1.6 : cadence * 2.2 + 0.04
            return dt >= 0.035 && dt <= horizon && ShiftDetector.compatibleMotion(a,b)
        }
        return observations.indices.compactMap { i in
            let point = observations[i]
            if i > 0 && near(observations[i-1], point) { return point }
            if i + 1 < observations.count && near(point, observations[i+1]) { return point }
            return nil
        }
    }
}
