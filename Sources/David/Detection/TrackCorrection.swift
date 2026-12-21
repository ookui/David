import CoreGraphics
import Vision

extension ShiftDetector {
    /// People in a window around the tracked box. Cropping first makes a
    /// distant skater large enough for the person detector.
    static func people(near rect: CGRect, in image: CGImage) -> [CGRect] {
        let w = max(0.12, rect.width * 6), h = max(0.22, rect.height * 2.6)
        let window = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        return people(in: window, image: image, upperBodyOnly: false)
    }

    static func people(in area: CGRect, image: CGImage, upperBodyOnly: Bool) -> [CGRect] {
        let window = area.intersection(unit)
        guard !window.isEmpty else { return [] }
        let W = Double(image.width), H = Double(image.height)
        let pixels = CGRect(x: window.minX * W, y: window.minY * H, width: window.width * W, height: window.height * H).integral
        guard pixels.width >= 32, pixels.height >= 32, let crop = image.cropping(to: pixels) else { return [] }
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = upperBodyOnly
        guard (try? VNImageRequestHandler(cgImage: crop).perform([request])) != nil else { return [] }
        return (request.results ?? []).filter { $0.confidence >= 0.35 }.map { person in
            let local = flipY(person.boundingBox)
            return CGRect(x: (pixels.minX + local.minX * pixels.width) / W,
                          y: (pixels.minY + local.minY * pixels.height) / H,
                          width: local.width * pixels.width / W,
                          height: local.height * pixels.height / H).intersection(unit)
        }.filter { !$0.isEmpty }
    }

    /// The single detection that agrees with the tracked box. Two similar
    /// candidates mean players are crossing: keep the tracker's own estimate.
    static func match(_ rect: CGRect, among people: [CGRect]) -> CGRect? {
        let scored = people.compactMap { p -> (CGRect, Double)? in
            let ratio = p.height / max(1e-6, rect.height)
            guard (0.6...1.7).contains(ratio),
                  abs(p.midX - rect.midX) <= 0.6 * max(rect.width, p.width),
                  abs(p.minY - rect.minY) <= 0.35 * rect.height || abs(p.maxY - rect.maxY) <= 0.35 * rect.height
            else { return nil }
            let iou = overlap(p, rect)
            return iou >= 0.3 ? (p, iou) : nil
        }.sorted { $0.1 > $1.1 }
        guard let best = scored.first else { return nil }
        if scored.count > 1, scored[1].1 > best.1 - 0.2 { return nil }
        return best.0
    }

    /// Smooth the skate point and the box size within each continuous run.
    /// Reviewer-confirmed boxes stay exactly where they were placed.
    static func smooth(_ boxes: [PlayerBox], fixed: Set<Double>) -> [PlayerBox] {
        guard boxes.count > 2 else { return boxes }
        var result = boxes
        var start = 0
        func run(_ a: Int, _ b: Int) {
            guard b - a >= 2 else { return }
            for i in a...b where !fixed.contains(boxes[i].time) {
                let box = boxes[i]
                guard box.upperBodyOnly != true, box.rect.maxY < 0.999 else { continue }
                var sx = 0.0, sy = 0.0, sw = 0.0
                for (k, weight) in [(-2, 1.0), (-1, 2.0), (0, 3.0), (1, 2.0), (2, 1.0)] {
                    let j = i + k
                    guard j >= a, j <= b else { continue }
                    sx += weight * boxes[j].rect.midX
                    sy += weight * boxes[j].rect.maxY
                    sw += weight
                }
                let near = boxes[max(a, i - 4)...min(b, i + 4)]
                let heights = near.map(\.rect.height).sorted()
                let aspects = near.map { $0.rect.width / max(1e-6, $0.rect.height) }.sorted()
                let h = heights[heights.count / 2], w = h * aspects[aspects.count / 2]
                let x = sx / sw, y = sy / sw
                result[i].rect = CGRect(x: x - w / 2, y: y - h, width: w, height: h)
            }
        }
        for i in 1..<boxes.count {
            let a = boxes[i - 1], b = boxes[i]
            if b.breakBefore == true || b.time - a.time > 0.145 || (a.upperBodyOnly == true) != (b.upperBodyOnly == true)
                || abs(a.rect.midX - b.rect.midX) > 0.95 * min(a.rect.width, b.rect.width)
                || abs(a.rect.midY - b.rect.midY) > 0.42 * min(a.rect.height, b.rect.height) {
                run(start, i - 1)
                start = i
            }
        }
        run(start, boxes.count - 1)
        return result
    }
}

extension ShiftDetector {
    static let reacquireWindow = 3.0

    /// After a turn the front and back patches can have little in common.
    /// Require a unique helmet + sock match on *two* decoded frames before
    /// admitting a different view. A single candidate is never published.
    struct TurnRecovery {
        private var pending: PlayerBox?

        mutating func observe(_ point: PlayerBox?) -> PlayerBox? {
            defer { pending = point }
            guard let point, let previous = pending,
                  (0.035...0.30).contains(abs(point.time - previous.time)),
                  (0.74...1.35).contains(point.rect.height / previous.rect.height),
                  compatibleMotion(previous, point) else { return nil }
            return previous
        }
    }

    static func turnCandidate(_ tracker: SkaterTracker, near last: PlayerBox, at time: Double,
                              in image: CGImage, number: String?, color: JerseyColor) -> PlayerBox? {
        guard tracker.hasHelmet, last.upperBodyOnly != true else { return nil }
        let r = last.rect
        let dt = abs(time - last.time)
        let reach = min(0.34, max(0.08, 2 * r.width + dt * max(0.15, 2.6 * r.height)))
        let h = min(1, max(0.30, 3.6 * r.height + 0.14 * dt))
        let window = CGRect(x: r.midX - reach, y: r.midY - h/2, width: reach * 2, height: h)
        let choices = people(in: window, image: image, upperBodyOnly: false).compactMap { rect -> PlayerBox? in
            let point = PlayerBox(time: time, rect: rect, confidence: 0.69)
            guard compatibleMotion(last, point), (0.63...1.65).contains(rect.height / r.height),
                  (0.48...2.1).contains(rect.width / r.width),
                  JerseyRegion.isPlayer(image, rect: rect), !RefereeUniform.matches(image, rect: rect),
                  tracker.kitEvidence(image, at: rect)?.equipment == true,
                  let patch = tracker.appearance(image, at: rect), patch < 82 else { return nil }
            return point
        }
        guard choices.count == 1, let point = choices.first else { return nil }
        if let number {
            var conflict = false
            _ = try? recognizeJerseys(in: image, people: [point.rect], at: time, number: number,
                                      color: color, otherNumber: { _ in conflict = true })
            if conflict { return nil }
        }
        return point
    }

    /// Try one local crop on a missed frame. Include whole bodies in the
    /// crop even near the search boundary. A torso must stay a torso.
    static func reacquire(_ tracker: SkaterTracker, near last: PlayerBox, at time: Double,
                          in image: CGImage,
                          detect: (CGRect, CGImage, Bool) -> [CGRect] = people(in:image:upperBodyOnly:)) -> PlayerBox? {
        let gap = abs(time - last.time)
        guard !tracker.lost, gap > 0.0001, gap <= reacquireWindow else { return nil }
        let r = last.rect
        let predicted = tracker.prediction(after: gap)
        let partial = last.upperBodyOnly == true
        let reach = min(0.2, r.width + 2.2 * gap * r.height)
        let area = CGRect(x: r.midX - reach, y: r.midY - reach * 0.6, width: 2 * reach, height: 1.2 * reach)
        let crop = area.insetBy(dx: -r.width, dy: -r.height).intersection(unit)
        struct Candidate {
            let rect: CGRect
            let patch: Double
            let kit: (score: Double, distinctive: Bool, equipment: Bool)?
            var cost: Double { patch - (kit?.equipment == true ? 22 : (kit?.distinctive == true ? 6 : 0)) }
        }
        let candidates = detect(crop, image, partial).compactMap { p -> Candidate? in
            guard !p.isEmpty, (0.65...1.55).contains(p.height / r.height),
                  (0.5...2).contains(p.width / r.width),
                  area.contains(CGPoint(x: p.midX, y: p.midY)),
                  JerseyRegion.isPlayer(image, rect: p, upperBodyOnly: partial),
                  !RefereeUniform.matches(image, rect: p, upperBodyOnly: partial),
                  let look = tracker.appearance(image, at: p) else { return nil }
            let distance = hypot(p.midX - predicted.midX, p.midY - predicted.midY) / reach
            let kit = tracker.kitEvidence(image, at: p)
            let lateral = abs(p.midX - predicted.midX) / max(r.width, p.width)
            let vertical = abs(p.midY - predicted.midY) / max(r.height, p.height)
            // After a miss a distant, similarly coloured patch alone is
            // insufficient to restart on a stationary teammate or goalie.
            let displacement = abs(p.midX - r.midX) / max(p.width, r.width)
            if tracker.hasHelmet, displacement > 1.4 + gap * 3.2, kit?.equipment != true { return nil }
            let far = lateral > 0.65 + gap * 1.6 || vertical > 0.32 + gap * 0.4
            guard (kit?.score ?? 1) >= 0.58,
                  (!far && gap <= 0.55) || kit?.distinctive == true || look < 16 else { return nil }
            return Candidate(rect: p, patch: look + min(4, 4 * distance), kit: kit)
        }.sorted { $0.cost < $1.cost }
        // Proximity alone can never break an appearance tie between teammates.
        let threshold = partial || gap > 0.86 ? 36.0 : 42.0
        guard let best = candidates.first, best.cost < threshold else { return nil }
        for other in candidates.dropFirst() {
            if other.patch >= best.patch + 6 { continue }
            if best.kit?.equipment == true, other.kit?.equipment != true, best.cost + 6 < other.cost { continue }
            // A close patch contest requires two measurable kits and a
            // clear difference. Missing evidence cannot break the tie.
            guard let a = best.kit, let b = other.kit, a.distinctive,
                  a.score >= b.score + 0.18, other.patch >= best.patch - 2 else { return nil }
        }
        return PlayerBox(time: time, rect: best.rect, confidence: 0.7, upperBodyOnly: last.upperBodyOnly)
    }
}
