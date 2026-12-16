import Foundation
import CoreGraphics

/// A local patch search in units of the player's size. The original jersey
/// and helmet stay fixed as identity evidence, even when the pose changes.
/// Time is absolute distance from the seed, so the same model runs backwards.
struct SkaterTracker {
    private let seed: PlayerBox
    private var last: PlayerBox
    private let color: JerseyColor
    private var velocity = CGPoint.zero
    private var reference: [RGB] = []
    private var recent: [RGB] = []
    private(set) var lost = false
    /// Body size in the current frame; detections correct it over time.
    private var body: CGSize

    init(seed: PlayerBox, color: JerseyColor = .any) {
        self.seed = seed
        last = seed
        self.color = color
        body = seed.rect.size
    }

    private struct RGB {
        let r, g, b: Int

        func difference(_ other: RGB) -> Int {
            let dr = r - other.r, dg = g - other.g, db = b - other.b
            return (abs(dr) + abs(dg) + abs(db) + abs(dr - dg) + abs(db - dg)) / 3
        }
    }

    /// Render a small region around the motion prediction. A normalized player
    /// covers 24 × 48 pixels here regardless of source resolution.
    private func pixels(_ image: CGImage, around box: CGRect) -> [RGB]? {
        let width = 72, height = 96
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height,
                  bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        let sx = 24 / box.width, sy = 48 / box.height
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 36 - box.midX * sx, y: 48 - (1 - box.midY) * sy,
                                       width: sx, height: sy))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return stride(from: 0, to: width * height * 4, by: 4).map {
            RGB(r: Int(bytes[$0]), g: Int(bytes[$0+1]), b: Int(bytes[$0+2]))
        }
    }

    private struct Sample {
        let x, y, weight: Int
    }
    private static let grid: [Sample] = {
        var grid: [Sample] = []
        for y in stride(from: -23, to: 24, by: 2) {
            let radius = y < -14 ? 6 : 10
            let weight = y < -14 ? 4 : (y < 4 ? 3 : 1)
            for x in stride(from: -radius + 1, to: radius, by: 2) {
                grid.append(Sample(x: x, y: y, weight: weight))
            }
        }
        return grid
    }()
    private static let weights = grid.reduce(0) { $0 + $1.weight }
    private static let scaleFactors = [0.955, 1.0, 1.045]
    private static let scales = scaleFactors.map { scale in
        grid.map { Int((Double($0.x)*scale).rounded()) + 72 * Int((Double($0.y)*scale).rounded()) }
    }

    // A full box sometimes contains a strip of ice. Near its base, use a
    // dark-to-light transition across several columns to refine the skate line.
    // Do not feed this offset back into the appearance or velocity estimates.
    private func skateOffset(_ frame: [RGB], center: Int) -> Double {
        var edges = [Int]()
        for x in -8...8 {
            func luminance(_ y: Int) -> Int {
                let p = frame[center + y*72 + x]
                return (p.r + 2*p.g + p.b) / 4
            }
            for y in stride(from: 28, through: 13, by: -1) {
                let ice = (luminance(y+1) + luminance(y+2) + luminance(y+3))/3
                let blade = (luminance(y) + luminance(y-1))/2
                if ice > 108, blade < 104, ice - blade > 30 {
                    edges.append(y+1)
                    break
                }
            }
        }
        guard edges.count >= 4 else { return 0 }
        edges.sort()
        return Double(edges[edges.count*2/3] - 24)/48
    }

    private func jerseyFraction(_ patch: [RGB]) -> Double {
        if color == .any { return 1 }
        var hits = 0, count = 0
        for (i, value) in patch.enumerated() where (-14...2).contains(Self.grid[i].y) {
            count += 1
            if color.matches(red: Double(value.r)/255, green: Double(value.g)/255, blue: Double(value.b)/255) { hits += 1 }
        }
        return Double(hits)/Double(count)
    }

    mutating func process(_ image: CGImage, at time: Double) -> PlayerBox? {
        guard !lost else { return nil }
        let dt = abs(time - last.time)
        if reference.isEmpty {
            guard let frame = pixels(image, around: seed.rect) else { lost = true; return nil }
            reference = Self.scales[1].map { frame[48*72 + 36 + $0] }
            recent = reference
            // Blank ice, e.g. after a bad manual selection, has no trackable features.
            let light = reference.map { ($0.r + $0.g + $0.b)/3 }
            if (light.max() ?? 0) - (light.min() ?? 0) < 14 { lost = true }
            return seed
        }
        guard dt > 0.0001 else { return nil }
        guard dt <= 0.86 else { lost = true; return nil }
        let predicted = last.rect.offsetBy(dx: velocity.x * dt, dy: velocity.y * dt)
        guard let frame = pixels(image, around: predicted) else { lost = true; return nil }
        var best = Double.infinity, fit = 0.0, original = 0.0
        var coarse: [(Int, Int, Double)] = []
        var dx = 0, dy = 0, scale = 1
        let penalty = last.time == seed.time ? 0.25 : min(1, 0.09/dt)
        func evaluate(_ x: Int, _ y: Int, _ s: Int) {
            let offset = (48+y)*72 + 36+x
            var fixed = 0, moving = 0
            let mask = Self.scales[s]
            for i in mask.indices {
                let value = frame[offset + mask[i]]
                let w = Self.grid[i].weight
                fixed += w * value.difference(reference[i])
                moving += w * value.difference(recent[i])
            }
            // After a missed frame, give the original appearance greater weight.
            let loss = dt > 0.2 ? (3*fixed + 2*moving) : (2*fixed + 3*moving)
            let appearance = Double(loss) / Double(5*Self.weights)
            let motion = penalty * (0.052 * Double(x*x) + 0.17 * Double(y*y))
            let score = appearance + motion + (s == 1 ? 0 : 0.42)
            if s == 1 { coarse.append((x, y, score)) }
            if score < best {
                original = Double(fixed) / Double(Self.weights)
                best = score; fit = appearance
                dx = x; dy = y; scale = s
            }
        }
        // Coarse translation, followed by sub-step translation and scale.
        for y in stride(from: -12, through: 12, by: 2) {
            for x in stride(from: -20, through: 20, by: 2) { evaluate(x,y,1) }
        }
        let x0 = dx, y0 = dy
        for y in (y0-1)...(y0+1) {
            for x in (x0-1)...(x0+1) {
                for s in 0...2 { evaluate(x,y,s) }
            }
        }
        let k = Self.scaleFactors[scale]
        let cx = predicted.midX + Double(dx)*predicted.width/24
        let cy = predicted.midY + Double(dy)*predicted.height/48
        let h = min(body.height*1.35, max(body.height*0.78, predicted.height*k))
        let w = body.width * h/body.height
        let rect = CGRect(x: cx-w/2, y: cy-h/2, width: w, height: h)
        // Reject competing matches a substantial distance apart. While
        // occluded, keep the last trusted template and predict for a short
        // time only. Guesses are never published as observations.
        let contested = coarse.contains { (abs($0.0-dx) >= 12 || abs($0.1-dy) >= 10) && $0.2 < best + 2 }
        let center = (48 + dy)*72 + 36 + dx
        let patch = Self.scales[scale].map { frame[center + $0] }
        guard !contested, best < 42, fit < 38, original < 54,
              jerseyFraction(patch) >= min(0.075, jerseyFraction(reference)*0.45),
              ShiftDetector.unit.contains(rect) else { return nil }
        let alpha = last.time == seed.time ? 1.0 : 0.58
        velocity.x += alpha * ((cx-last.rect.midX)/dt-velocity.x)
        velocity.y += alpha * ((cy-last.rect.midY)/dt-velocity.y)
        recent = patch
        last = PlayerBox(time: time, rect: rect, confidence: 1-fit/100, upperBodyOnly: seed.upperBodyOnly)
        var observation = last
        if seed.upperBodyOnly != true, rect.maxY < 0.999 {
            observation.rect.size.height = min(1 - rect.minY, h * (1 + skateOffset(frame, center: center)))
        }
        return observation
    }

    /// Move the current estimate toward a matched person detection and adopt
    /// its size gradually. The appearance templates stay as they are.
    mutating func correct(to person: CGRect) -> CGRect {
        let r = last.rect
        let h = r.height + 0.5 * (person.height - r.height)
        let w = r.width + 0.5 * (person.width - r.width)
        let foot = CGPoint(x: r.midX + 0.7 * (person.midX - r.midX), y: r.maxY + 0.7 * (person.maxY - r.maxY))
        let rect = CGRect(x: foot.x - w / 2, y: foot.y - h, width: w, height: h)
        body = CGSize(width: body.width + 0.35 * (w - body.width), height: body.height + 0.35 * (h - body.height))
        last.rect = rect
        return rect
    }

    /// How closely a candidate box matches the appearance captured at the
    /// selection, using the fixed template only. Lower is closer; nil means
    /// the jersey colour does not fit or the frame cannot be sampled.
    func appearance(_ image: CGImage, at rect: CGRect) -> Double? {
        guard !reference.isEmpty, let frame = pixels(image, around: rect) else { return nil }
        let mask = Self.scales[1]
        var best = Double.infinity, bestOffset = 48*72 + 36
        for dy in stride(from: -4, through: 4, by: 2) {
            for dx in stride(from: -4, through: 4, by: 2) {
                let offset = (48+dy)*72 + 36+dx
                var total = 0
                for i in mask.indices { total += Self.grid[i].weight * frame[offset + mask[i]].difference(reference[i]) }
                let score = Double(total) / Double(Self.weights)
                if score < best { best = score; bestOffset = offset }
            }
        }
        let patch = mask.map { frame[bestOffset + $0] }
        guard jerseyFraction(patch) >= min(0.075, jerseyFraction(reference)*0.45) else { return nil }
        return best
    }

    /// Continue after an occlusion from a re-identified box. The original
    /// template is kept so the identity cannot drift to whoever was nearby.
    mutating func resume(at box: PlayerBox, in image: CGImage) {
        last = box
        velocity = .zero
        body = box.rect.size
        lost = false
        if let frame = pixels(image, around: box.rect) {
            recent = Self.scales[1].map { frame[48*72 + 36 + $0] }
        }
    }
}
