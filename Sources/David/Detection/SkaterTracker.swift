import Foundation
import CoreGraphics

/// A local patch search in units of the player's size. The original jersey
/// and helmet stay fixed as identity evidence, even when the pose changes.
/// Time is absolute distance from the seed, so the same model runs backwards.
struct SkaterTracker {
    private let seed: PlayerBox
    private var last: PlayerBox
    private let color: JerseyColor
    private var profile: SkaterKitProfile
    private var anchorKit = SkaterKitProfile([])
    private var helmetColour: Int?
    var hasHelmet: Bool { helmetColour != nil }
    private var velocity = CGPoint.zero
    private var reference: [RGB] = []
    private var recent: [RGB] = []
    // A temporary second angle, never a new number or a training sample.
    private var turnView: [RGB]?
    /// True only if there is no usable template, not just a missed frame.
    private(set) var lost = false
    /// Body size in the current frame; detections correct it over time.
    private var body: CGSize

    init(seed: PlayerBox, color: JerseyColor = .any, profile: SkaterKitProfile = SkaterKitProfile([])) {
        self.seed = seed
        last = seed
        self.color = color
        self.profile = profile
        body = seed.rect.size
    }

    /// Never learn from our own predictions. A new number or explicit
    /// selection can establish a new look even when the previous one differs.
    private mutating func rememberAnchor(_ image: CGImage) {
        guard let kit = SkaterKit.sample(image, rect: seed.rect, upperBodyOnly: seed.upperBodyOnly == true)
        else {
            if seed.numberSeen || seed.selected == true { profile = SkaterKitProfile([]) }
            return
        }
        let trusted = seed.numberSeen || seed.selected == true
        if trusted {
            if profile.contradicts(kit) || (profile.similarity(to: kit) ?? 1) < 0.58 {
                profile = SkaterKitProfile([])
            }
            anchorKit = SkaterKitProfile([kit])
        } else if profile.isEmpty {
            anchorKit = SkaterKitProfile([kit])
        } else if profile.contradicts(kit) {
            lost = true
        }
        helmetColour = anchorKit.helmetColour ?? profile.helmetColour
    }

    /// The current anchor takes precedence. Other trusted observations can
    /// support a change of angle, but cannot overrule a conflicting anchor.
    func kitEvidence(_ image: CGImage, at rect: CGRect) -> (score: Double, distinctive: Bool, equipment: Bool)? {
        guard !anchorKit.isEmpty || !profile.isEmpty,
              let candidate = SkaterKit.sample(image, rect: rect, upperBodyOnly: seed.upperBodyOnly == true)
        else { return nil }
        if anchorKit.contradicts(candidate) || (anchorKit.helmetColour == nil && profile.contradicts(candidate)) {
            return (0, false, false)
        }
        let equipment = anchorKit.confirmsEquipment(candidate) ||
            (anchorKit.helmetColour == nil && profile.confirmsEquipment(candidate))
        let prior = profile.similarity(to: candidate)
        let measured = anchorKit.similarity(to: candidate)
        if equipment { return (max(0.83, measured ?? prior ?? 0), true, true) }
        guard let local = measured else {
            return prior.map { ($0, profile.distinctiveMatch(to: candidate), false) }
        }
        if local < 0.50 && (seed.numberSeen || seed.selected == true) { return (local, false, false) }
        let score = local + 0.4 * max(0, (prior ?? local) - local)
        let distinctive = score >= 0.78 && local >= 0.60 &&
            (anchorKit.distinctiveMatch(to: candidate) || profile.distinctiveMatch(to: candidate))
        return (score, distinctive, false)
    }

    func canCorrect(to rect: CGRect, in image: CGImage) -> Bool {
        guard JerseyRegion.isPlayer(image, rect: rect, upperBodyOnly: seed.upperBodyOnly == true) else { return false }
        return (kitEvidence(image, at: rect)?.score ?? 1) >= 0.57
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

    /// Motion is measured in the direction of the current pass. Never project
    /// an old velocity indefinitely while a skater is occluded.
    func prediction(after gap: Double) -> CGRect {
        let dt = min(gap, 1.25)
        return last.rect.offsetBy(dx: max(-0.2, min(0.2, velocity.x * dt)),
                                  dy: max(-0.12, min(0.12, velocity.y * dt)))
    }

    mutating func process(_ image: CGImage, at time: Double) -> PlayerBox? {
        guard !lost else { return nil }
        let dt = abs(time - last.time)
        if reference.isEmpty {
            guard let frame = pixels(image, around: seed.rect) else { lost = true; return nil }
            rememberAnchor(image)
            if lost { return nil }
            reference = Self.scales[1].map { frame[48*72 + 36 + $0] }
            recent = reference
            // Blank ice, e.g. after a bad manual selection, has no trackable features.
            let light = reference.map { ($0.r + $0.g + $0.b)/3 }
            if (light.max() ?? 0) - (light.min() ?? 0) < 14 { lost = true }
            return seed
        }
        // Keep trying the original patch through a short obstruction even
        // when the person detector misses a distant skater. After that only
        // a fresh detection can restart this track.
        guard dt > 0.0001, dt <= 1.25 else { return nil }
        let predicted = prediction(after: dt)
        guard let frame = pixels(image, around: predicted) else { lost = true; return nil }
        // Give the helmet a vote during the search, before choosing a
        // teammate by shirt and checking the result too late. Summed areas
        // keep this independent of the number of candidate translations.
        var integral = [Int]()
        if let hue = helmetColour {
            integral = Array(repeating: 0, count: 73 * 97)
            for row in 0..<96 {
                var count = 0
                for x in 0..<72 {
                    let p = frame[row*72+x]
                    if SkaterKit.accent(p.r,p.g,p.b) == hue { count += 1 }
                    integral[(row+1)*73+x+1] = count + integral[row*73+x+1]
                }
            }
        }
        let margin = dt > 0.2 ? 5.0 : 2.0
        var best = Double.infinity, fit = 0.0, original = 0.0
        var coarse: [(Int, Int, Double)] = []
        var dx = 0, dy = 0, scale = 1
        let penalty = last.time == seed.time ? 0.25 : min(1, 0.09/dt)
        let totalWeight = Double(5 * Self.weights)
        // A candidate outside this band cannot win or invalidate the winner
        // as a near tie. Keep the full ambiguity margin even after a miss.
        var ceiling = Double.infinity
        func evaluate(_ x: Int, _ y: Int, _ s: Int, probe: Bool = false) {
            let motion = penalty * (0.052 * Double(x*x) + 0.17 * Double(y*y))
            var missingHelmet = 0.0
            if !integral.isEmpty {
                let top = (24 + y)*73 + 25 + x
                let bottom = top + 11*73
                let hits = integral[bottom+22] - integral[bottom] - integral[top+22] + integral[top]
                missingHelmet = Double(max(0, 16 - hits)) * 0.55
            }
            let scalePenalty = s == 1 ? 0.0 : 0.42
            guard motion + missingHelmet + scalePenalty < ceiling else { return }
            let offset = (48+y)*72 + 36+x
            var fixed = 0, moving = 0, alternate = 0
            let mask = Self.scales[s]
            func loss() -> (anchor: Int, appearance: Double) {
                let anchor = turnView == nil ? fixed : min(fixed, (fixed + 3 * alternate) / 4)
                let value = dt > 0.2 ? (3*anchor + 2*moving) : (2*anchor + 3*moving)
                return (anchor, Double(value) / totalWeight)
            }
            for i in mask.indices {
                let value = frame[offset + mask[i]]
                let w = Self.grid[i].weight
                fixed += w * value.difference(reference[i])
                moving += w * value.difference(recent[i])
                if let turnView { alternate += w * value.difference(turnView[i]) }
                // All differences are nonnegative. Even the minimum of
                // the two anchor losses can only grow with more samples.
                if i & 31 == 31, loss().appearance + motion + missingHelmet + scalePenalty >= ceiling {
                    return
                }
            }
            let (anchor, appearance) = loss()
            let score = appearance + motion + missingHelmet + scalePenalty
            if probe { ceiling = min(ceiling, score + margin); return }
            if s == 1 { coarse.append((x, y, score)) }
            if score < best {
                original = Double(anchor) / Double(Self.weights)
                best = score; fit = appearance
                ceiling = min(ceiling, score + margin)
                dx = x; dy = y; scale = s
            }
        }
        // The prediction is often close. Use it only to tighten the bound,
        // leaving the original traversal order intact for equal scores.
        evaluate(0, 0, 1, probe: true)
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
        let contested = coarse.contains { (abs($0.0-dx) >= 12 || abs($0.1-dy) >= 10) && $0.2 < best + margin }
        let center = (48 + dy)*72 + 36 + dx
        let patch = Self.scales[scale].map { frame[center + $0] }
        guard !contested, best < 54, fit < 50, original < 67,
              jerseyFraction(patch) >= min(0.075, jerseyFraction(reference)*0.45),
              ShiftDetector.unit.contains(rect),
              !RefereeUniform.matches(image, rect: rect, upperBodyOnly: seed.upperBodyOnly == true) else { return nil }
        let kit = kitEvidence(image, at: rect)
        if turnView != nil && kit?.distinctive != true { return nil }
        let allowance = kit?.equipment == true ? 12.0 : (kit?.distinctive == true ? 4.0 : 0.0)
        guard (kit?.score ?? 1) >= (dt > 0.2 ? 0.62 : 0.50), best < 42 + allowance, fit < 38 + allowance, original < 54 + allowance,
              dt <= 0.86 || (best < 25 + allowance && original < 30 + allowance) else { return nil }
        // A turn can change the patch while helmet and socks still match.
        // Use that independent evidence in the score the player displays.
        let appearance = 1 - fit / 100
        let confidence = kit?.equipment == true ? 0.7 * appearance + 0.3 * (kit?.score ?? appearance) : appearance
        guard confidence >= 0.55 else { return nil }
        let alpha = last.time == seed.time ? 1.0 : 0.58
        velocity.x += alpha * ((cx-last.rect.midX)/dt-velocity.x)
        velocity.y += alpha * ((cy-last.rect.midY)/dt-velocity.y)
        recent = patch
        last = PlayerBox(time: time, rect: rect, confidence: confidence, upperBodyOnly: seed.upperBodyOnly)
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
    mutating func resume(at box: PlayerBox, in image: CGImage, turning: Bool = false) {
        let dt = abs(box.time - last.time)
        if dt > 0.001 && dt <= 0.3 {
            velocity.x = (velocity.x + (box.rect.midX - last.rect.midX) / dt) / 2
            velocity.y = (velocity.y + (box.rect.midY - last.rect.midY) / dt) / 2
        } else {
            velocity = .zero
        }
        last = box
        body = box.rect.size
        lost = false
        if let frame = pixels(image, around: box.rect) {
            recent = Self.scales[1].map { frame[48*72 + 36 + $0] }
            turnView = turning ? recent : nil
        }
    }
}
