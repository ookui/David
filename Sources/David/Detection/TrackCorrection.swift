import CoreGraphics
import Vision

extension ShiftDetector {
    /// People in a window around the tracked box. Cropping first makes a
    /// distant skater large enough for the person detector.
    static func people(near rect: CGRect, in image: CGImage) -> [CGRect] {
        let w = max(0.12, rect.width * 6), h = max(0.22, rect.height * 2.6)
        let window = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h).intersection(unit)
        guard !window.isEmpty else { return [] }
        let W = Double(image.width), H = Double(image.height)
        let pixels = CGRect(x: window.minX * W, y: window.minY * H, width: window.width * W, height: window.height * H).integral
        guard pixels.width >= 32, pixels.height >= 32, let crop = image.cropping(to: pixels) else { return [] }
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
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
            if b.breakBefore == true || b.time - a.time > 0.2 || (a.upperBodyOnly == true) != (b.upperBodyOnly == true) {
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

    /// Re-identify the player after a loss: a detected person of similar
    /// size, within reach of the last position, wearing the team colour and
    /// matching the selection's appearance clearly better than anyone else.
    /// Person detections over an area, searched in windows small enough
    /// that a distant skater stays large in each crop.
    static func people(in area: CGRect, around r: CGRect, image: CGImage) -> [CGRect] {
        let tile = CGSize(width: max(0.12, 6 * r.width), height: max(0.22, 2.6 * r.height))
        var found: [CGRect] = []
        var y = area.minY
        repeat {
            var x = area.minX
            repeat {
                let probe = CGRect(x: x + tile.width / 2 - r.width / 2, y: y + tile.height / 2 - r.height / 2,
                                   width: r.width, height: r.height)
                for p in people(near: probe, in: image) where !found.contains(where: { overlap($0, p) > 0.5 }) {
                    found.append(p)
                }
                x += tile.width * 0.7
            } while x + tile.width * 0.3 < area.maxX
            y += tile.height * 0.7
        } while y + tile.height * 0.3 < area.maxY
        return found
    }

    static func reacquire(_ tracker: SkaterTracker, near last: PlayerBox, after gap: Double,
                          in image: CGImage) -> PlayerBox? {
        let r = last.rect
        // A skater covers roughly two body heights per second on screen; cap
        // the search so a teammate across the rink is never considered.
        let reach = min(0.2, r.height * (1 + 2.2 * gap))
        let area = CGRect(x: r.midX - reach, y: r.midY - reach * 0.6, width: 2 * reach, height: 1.2 * reach)
        let candidates = people(in: area, around: r, image: image).compactMap { p -> (CGRect, Double)? in
            let ratio = p.height / max(1e-6, r.height)
            guard (0.65...1.55).contains(ratio), area.contains(CGPoint(x: p.midX, y: p.maxY)),
                  let look = tracker.appearance(image, at: p) else { return nil }
            let distance = hypot(p.midX - r.midX, p.maxY - r.maxY) / max(1e-6, reach)
            return (p, look + 4 * distance)
        }.sorted { $0.1 < $1.1 }
        guard let best = candidates.first, best.1 < 46 else { return nil }
        if candidates.count > 1, candidates[1].1 < best.1 + 4 { return nil }
        return PlayerBox(time: last.time, rect: best.0, confidence: 0.7, upperBodyOnly: last.upperBodyOnly)
    }
}
