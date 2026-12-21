import Foundation

/// Image coordinates, not ice coordinates. A past skate moves by this amount
/// when it is drawn in a later frame. Never extrapolate or bridge a failed match.
struct CameraMotion: Sendable {
    private struct Anchor: Sendable {
        let time: Double
        let point: CGPoint
        let run: Int
    }
    private let anchors: [Anchor]

    init(samples: [IceZoneSample]) {
        var points: [Anchor] = []
        for sample in samples {
            guard sample.time.isFinite,
                  points.last.map({ $0.time < sample.time }) ?? true else {
                anchors = []
                return
            }
            if let prior = points.last, sample.time - prior.time <= 0.60,
               let d = sample.cameraShift, abs(d.x) <= 0.16, abs(d.y) <= 0.10 {
                points.append(Anchor(time: sample.time,
                                     point: CGPoint(x: prior.point.x + d.x, y: prior.point.y + d.y),
                                     run: prior.run))
            } else {
                points.append(Anchor(time: sample.time, point: .zero, run: points.count))
            }
        }
        anchors = points
    }

    func shift(from start: Double, to end: Double) -> CGPoint? {
        guard start.isFinite, end.isFinite else { return nil }
        if start == end { return .zero }
        guard let first = position(at: start), let last = position(at: end),
              first.run == last.run else { return nil }
        return CGPoint(x: last.point.x - first.point.x, y: last.point.y - first.point.y)
    }

    private func position(at t: Double) -> Anchor? {
        var lo = 0, hi = anchors.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if anchors[mid].time < t { lo = mid + 1 } else { hi = mid }
        }
        guard lo < anchors.count else { return nil }
        let b = anchors[lo]
        if b.time == t { return b }
        guard lo > 0 else { return nil }
        let a = anchors[lo-1]
        guard a.run == b.run else { return nil }
        let f = (t - a.time) / (b.time - a.time)
        return Anchor(time: t, point: CGPoint(x: a.point.x + f * (b.point.x - a.point.x),
                                              y: a.point.y + f * (b.point.y - a.point.y)), run: a.run)
    }
}

/// Match separate patches of stands and far boards, not the players on the ice.
/// Keep only a coherent translation. Zoom or a cut can leave no usable estimate.
struct CameraBackground {
    private static let w = 160, h = 90
    private let gray: [UInt8]

    init(width: Int, height: Int, rgba: [UInt8]) {
        let w = Self.w, h = Self.h
        var pixels = [UInt8](repeating: 0, count: w * h)
        // Reuse the decoded frame used for landmark detection. Four taps
        // reduce aliasing without creating a second image or colour context.
        for y in 0..<h {
            let row = (4*y+1) * height / (4*h) * width
            let next = (4*y+3) * height / (4*h) * width
            for x in 0..<w {
                let left = (4*x+1) * width / (4*w)
                let right = (4*x+3) * width / (4*w)
                func luma(_ index: Int) -> Int {
                    let i = index * 4
                    return Int(rgba[i]) + 2*Int(rgba[i+1]) + Int(rgba[i+2])
                }
                pixels[y*w+x] = UInt8((luma(row+left) + luma(row+right) +
                                        luma(next+left) + luma(next+right)) / 16)
            }
        }
        gray = pixels
    }

    func shift(from old: CameraBackground) -> CGPoint? {
        let w = Self.w, h = Self.h
        var matches: [(x: Int, d: CGPoint)] = []
        let rx = 24, ry = 8, strideX = 2*rx+1
        var errors = [Int](repeating: 0, count: strideX*(2*ry+1))
        for y in [13, 24, 35] {
            for x in stride(from: 10, to: w, by: 20) {
                let start = (y-4)*w + x-4
                var low = 255, high = 0
                for i in 0..<8 {
                    for j in 0..<8 {
                        let a = Int(old.gray[start+i*w+j])
                        low = min(low,a)
                        high = max(high,a)
                    }
                }
                guard high - low >= 32 else { continue }
                var best = Int.max, dx = 0, dy = 0
                for v in -ry...ry {
                    for u in -rx...rx {
                        let index = (v+ry)*strideX + u+rx
                        guard x+u >= 4, x+u <= w-4 else { errors[index] = Int.max; continue }
                        var loss = 0
                        let off = v*w + u
                        for i in 0..<8 {
                            let p = start + i*w
                            for j in p..<(p+8) {
                                loss += abs(Int(old.gray[j]) - Int(gray[j+off]))
                            }
                        }
                        errors[index] = loss
                        if loss < best { best = loss; dx = u; dy = v }
                    }
                }
                guard best < 64*20, abs(dx) < rx, abs(dy) < ry, x+dx > 4, x+dx < w-4 else { continue }
                // Flat patches and repeated board ads can match in many places.
                let ambiguous = errors.indices.contains { i in
                    errors[i] <= best * 6 / 5 + 32 &&
                        (abs(i % strideX - rx - dx) > 1 || abs(i / strideX - ry - dy) > 1)
                }
                guard !ambiguous else { continue }
                let center = (dy+ry)*strideX + dx+rx
                func refine(_ step: Int) -> Double {
                    let a = errors[center-step] - best, b = errors[center+step] - best
                    return 0.5 * Double(a-b) / Double(max(1,a+b))
                }
                matches.append((x, CGPoint(x: Double(dx)+refine(1), y: Double(dy)+refine(strideX))))
            }
        }
        guard matches.count >= 5 else { return nil }
        func median(_ values: [CGFloat]) -> CGFloat { values.sorted()[values.count/2] }
        let mx = median(matches.map { $0.d.x }), my = median(matches.map { $0.d.y })
        let same = matches.filter { hypot($0.d.x-mx, $0.d.y-my) <= 1.25 }
        guard same.count >= 5, same.count * 3 >= matches.count * 2,
              let left = same.map(\.x).min(), let right = same.map(\.x).max(),
              right - left >= w/3 else { return nil }
        return CGPoint(x: median(same.map { $0.d.x }) / Double(w),
                       y: median(same.map { $0.d.y }) / Double(h))
    }
}
