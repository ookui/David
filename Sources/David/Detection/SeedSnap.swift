import AVFoundation
import Vision

extension ShiftDetector {
    /// A hand-drawn box is usually loose and holds boards, glass or stands
    /// around the skater. Tracking that box follows the background. Snap it to
    /// the person detected inside it first; keep the drawing when none fits.
    static func snap(_ seed: PlayerBox, url: URL) async -> PlayerBox {
        guard let asset = try? await AnalysisMedia.asset(url) else { return seed }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        guard let image = try? await generator.image(at: CMTime(seconds: seed.time, preferredTimescale: 600)).image
        else { return seed }
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil else { return seed }
        var people = (request.results ?? []).filter { $0.confidence >= 0.3 }
            .map { flipY($0.boundingBox).intersection(unit) }.filter { !$0.isEmpty }
        // Small, distant skaters need the tiled search used for the whole rink.
        if image.width >= 1000, let more = try? rinkPeople(image, initial: people) { people = more }
        guard let person = bestPerson(for: seed.rect, tap: seed.upperBodyOnly == true, among: people) else { return seed }
        var snapped = seed
        snapped.rect = person
        snapped.upperBodyOnly = nil
        return snapped
    }

    /// The person mostly inside a drawn box, preferring the one that fills it
    /// and sits nearest its centre. A click picks the person under the pointer.
    static func bestPerson(for selection: CGRect, tap: Bool, among people: [CGRect]) -> CGRect? {
        let centre = CGPoint(x: selection.midX, y: selection.midY)
        func distance(_ r: CGRect) -> Double { hypot(r.midX - centre.x, r.midY - centre.y) }
        if tap {
            return people.filter { $0.insetBy(dx: -$0.width * 0.25, dy: -$0.height * 0.1).contains(centre) }
                .min { distance($0) < distance($1) }
        }
        let area = max(1e-9, selection.width * selection.height)
        let scored = people.compactMap { p -> (CGRect, Double)? in
            let overlap = p.intersection(selection)
            guard !overlap.isNull, p.width * p.height > 0 else { return nil }
            let inside = overlap.width * overlap.height / (p.width * p.height)
            guard inside >= 0.5 else { return nil }
            let fill = min(1, p.width * p.height / area)
            return (p, inside + 0.3 * fill - distance(p) / max(0.01, max(selection.width, selection.height)))
        }
        return scored.max { $0.1 < $1.1 }?.0
    }
}
