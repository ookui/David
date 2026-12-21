import AVFoundation
import Vision

extension ShiftDetector {
    enum SelectionError: LocalizedError, Equatable {
        case noPlayer, ambiguous, referee

        var errorDescription: String? {
            switch self {
            case .noPlayer: return "选区内没有检测到完整球员。请换到身体清晰的一帧，点选球衣或框住从头盔到冰鞋的区域。"
            case .ambiguous: return "选区内有多名球员。请点选目标球衣，或在球员分开后重新框选。"
            case .referee: return "选中的人看起来是裁判。请重新点选球员。"
            }
        }
    }

    /// A drag describes where to search, never what to track. An unverified
    /// drawing may include a scoreboard and must not become a training sample.
    static func snap(_ seed: PlayerBox, url: URL, color: JerseyColor = .any) async throws -> PlayerBox {
        guard seed.time.isFinite, seed.time >= 0, !seed.rect.intersection(unit).isEmpty else {
            throw ShiftDetectionError.clip
        }
        let asset = try await AnalysisMedia.asset(url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ShiftDetectionError.noFrames
        }
        // The final paused frame is still visible at the exclusive end time.
        // Decode inside the video track, which may end before the audio.
        let range = try await track.load(.timeRange)
        let end = range.end.seconds
        let atEnd = seed.time + 1.0 / 60_000 >= end
        var input = seed
        if atEnd {
            let duration = try await asset.load(.duration).seconds
            guard seed.time <= duration + 0.001 else { throw ShiftDetectionError.clip }
            input.time = max(range.start.seconds, end - 1.0 / 600)
        }
        let frame = try await kitReader(asset).image(at: frameTime(input.time))
        try Task.checkCancellation()
        if atEnd { input.time = frame.actualTime.seconds }
        guard input.time.isFinite, input.time < end, abs(frame.actualTime.seconds - input.time) < 0.05 else {
            throw ShiftDetectionError.noFrames
        }
        let image = frame.image
        var detections = people(in: unit, image: image, upperBodyOnly: false)
        if input.upperBodyOnly == true {
            // A tap fixes a single point. Zoom out around it to resolve small
            // skaters and keep the full-image results for close-up bodies.
            let point = CGPoint(x: input.rect.midX, y: input.rect.midY)
            let pixels = CGSize(width: image.width, height: image.height)
            for h: CGFloat in [0.14, 0.26, 0.46, 0.78] {
                try Task.checkCancellation()
                let w = min(1, h * pixels.height / pixels.width)
                let window = CGRect(x: min(max(0, point.x - w / 2), 1 - w),
                                    y: min(max(0, point.y - h * 0.43), 1 - h), width: w, height: h)
                detections += people(in: window, image: image, upperBodyOnly: false).filter {
                    completeBody($0, in: window, pixels: pixels)
                }
            }
        } else {
            if image.width >= 1000 { detections = try rinkPeople(image, initial: detections) }
            detections += people(near: input.rect, in: image)
        }
        try Task.checkCancellation()
        return try snappedSelection(input, in: image, people: detections, color: color)
    }

    /// A small crop through a larger person can look like a second, smaller
    /// player. Only the real frame edges may touch a local detection.
    static func completeBody(_ body: CGRect, in window: CGRect, pixels: CGSize) -> Bool {
        let dx = max(2 / pixels.width, body.width * 0.03)
        let dy = max(2 / pixels.height, body.height * 0.03)
        return (window.minX <= 0 || body.minX > window.minX + dx) &&
               (window.maxX >= 1 || body.maxX < window.maxX - dx) &&
               (window.minY <= 0 || body.minY > window.minY + dy) &&
               (window.maxY >= 1 || body.maxY < window.maxY - dy)
    }

    static func snappedSelection(_ seed: PlayerBox, in image: CGImage, people: [CGRect],
                                 color: JerseyColor = .any) throws -> PlayerBox {
        let tap = seed.upperBodyOnly == true
        let bodies = people.filter { (tap || $0.intersects(seed.rect)) && JerseyRegion.isPlayer(image, rect: $0) }
        let choices = contenders(for: seed.rect, tap: tap, among: bodies)
        guard let first = choices.first else { throw SelectionError.noPlayer }
        guard !RefereeUniform.matches(image, rect: first) else { throw SelectionError.referee }
        var person = first
        if choices.count > 1 {
            // A click must be unambiguous. For a loose drag, a clear colour
            // contrast can distinguish opponents, never two similar jerseys.
            guard !tap, color != .any else { throw SelectionError.ambiguous }
            var matching = [CGRect]()
            for box in choices {
                let chest = CGRect(x: (box.minX + box.width * 0.10) * CGFloat(image.width),
                                   y: (box.minY + box.height * 0.19) * CGFloat(image.height),
                                   width: box.width * 0.80 * CGFloat(image.width),
                                   height: box.height * 0.34 * CGFloat(image.height))
                guard let crop = image.cropping(to: chest.integral) else { throw SelectionError.ambiguous }
                let coverage = try colorCoverage(in: crop, color: color)
                if coverage >= 0.40 { matching.append(box) }
                else if coverage > 0.08 { throw SelectionError.ambiguous }
            }
            guard matching.count == 1, !RefereeUniform.matches(image, rect: matching[0]) else {
                throw SelectionError.ambiguous
            }
            person = matching[0]
        }
        var snapped = seed
        snapped.rect = person
        snapped.upperBodyOnly = nil
        return snapped
    }

    static func bestPerson(for selection: CGRect, tap: Bool, among people: [CGRect]) -> CGRect? {
        let choices = contenders(for: selection, tap: tap, among: people)
        return choices.count == 1 ? choices.first : nil
    }

    private static func contenders(for selection: CGRect, tap: Bool, among people: [CGRect]) -> [CGRect] {
        guard !selection.isEmpty else { return [] }
        let scores = people.compactMap { p -> (CGRect, Double)? in
            let dx = abs(p.midX - selection.midX), dy = abs(p.midY - selection.midY)
            if tap {
                guard !p.isEmpty, dx <= p.width / 2, dy <= p.height / 2 else { return nil }
                // Suppress an envelope enclosing a tighter individual. The
                // larger box must not win simply because its centre is nearer.
                guard !people.contains(where: { other in
                    guard other.width <= p.width * 0.75, other.height >= p.height * 0.64,
                          other.height <= p.height * 1.12, !other.isEmpty else { return false }
                    let inside = p.intersection(other)
                    return !inside.isEmpty && inside.width * inside.height >= other.width * other.height * 0.85
                }) else { return nil }
                let fromChest = abs((selection.midY - p.minY) / p.height - 0.37)
                return (p, 1 - hypot(dx / p.width, fromChest * 0.85))
            }
            let overlap = p.intersection(selection)
            guard !overlap.isEmpty else { return nil }
            let area = p.width * p.height
            let fraction = overlap.width * overlap.height / area
            let fill = overlap.width * overlap.height / (selection.width * selection.height)
            // A tight drag around the jersey alone can identify a full body.
            let torso = fill >= 0.85 && fraction >= 0.12 && dx < p.width * 0.35 &&
                (0.18...0.60).contains((selection.midY - p.minY) / p.height)
            guard fraction >= 0.5 || torso else { return nil }
            let offset = hypot(dx / max(selection.width, p.width), dy / max(selection.height, p.height))
            return (p, fraction + 0.3 * fill - offset)
        }.sorted {
            if $0.1 == $1.1 { return $0.0.width * $0.0.height < $1.0.width * $1.0.height }
            return $0.1 > $1.1
        }
        guard let first = scores.first else { return [] }
        var distinct = [CGRect]()
        for (box, score) in scores {
            if first.1 - score > (tap ? 0.09 : 0.12) { break }
            // Duplicate reports from overlapping tiles do not make two players.
            if distinct.contains(where: {
                overlap($0, box) >= 0.45 && abs($0.midX - box.midX) < 0.30 * max($0.width, box.width)
            }) { continue }
            distinct.append(box)
        }
        return distinct
    }
}
