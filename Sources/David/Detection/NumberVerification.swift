import AVFoundation
import Foundation

extension ShiftDetector {
    /// A glyph match or a low-confidence OCR result needs a second reading
    /// in the same body region, on an independently decoded source frame.
    static func verified(_ hits: [PlayerBox], in movie: AVAsset, range: ClosedRange<Double>,
                         number: String, color: JerseyColor) async throws -> [PlayerBox] {
        let generator = AVAssetImageGenerator(asset: movie)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 3840, height: 3840)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        defer { generator.cancelAllCGImageGeneration() }

        var result = [PlayerBox]()
        for hit in hits {
            try Task.checkCancellation()
            if hit.selected == true || hit.confidence > 0.75 {
                result.append(hit)
                continue
            }
            var seen = Set<Double>()
            let partial = hit.upperBodyOnly == true
            for offset in [-0.016, 0.045, -0.055, 0.085] {
                try Task.checkCancellation()
                let request = hit.time + offset
                guard range.contains(request),
                      let frame = try? await generator.image(at: CMTime(seconds: request, preferredTimescale: 60_000))
                else { continue }
                let t = frame.actualTime.seconds
                guard range.contains(t), abs(t - hit.time) > 0.005, seen.insert(t).inserted else { continue }
                if try recognizeJerseys(in: frame.image, people: partial ? [] : [hit.rect], at: t,
                                        number: number, color: color, torsos: partial ? [hit.rect] : []) != nil {
                    result.append(hit)
                    break
                }
            }
        }
        try Task.checkCancellation()
        return result
    }

    /// A distant player can be missed by the full-rink detector even while
    /// their number remains legible in the original. Search near the last
    /// sighting for at most three seconds, without inferring identity by colour.
    static func nearbyNumbers(in movie: AVAsset, gap: ClosedRange<Double>, near edge: PlayerBox,
                              number: String, color: JerseyColor) async throws -> [PlayerBox] {
        let lo = max(gap.lowerBound, edge.time - reacquireWindow)
        let hi = min(gap.upperBound, edge.time + reacquireWindow)
        let first = (lo * 2).rounded(.up) / 2
        guard first < hi else { return [] }
        var hits = [PlayerBox]()
        try await read(movie: movie, from: first, to: hi, step: 0.5, resolution: 3840,
                       progress: { _ in }) { image, time in
            guard (lo...hi).contains(time) else { return true }
            let candidates = people(near: edge.rect, in: image)
            if let hit = try recognizeJerseys(in: image, people: candidates, at: time, number: number, color: color) {
                hits.append(hit)
            }
            return true
        }
        return try await verified(hits, in: movie, range: gap, number: number, color: color)
    }

    /// Old scans could start a track on a single "number" made of shirt
    /// stripes. Only positive evidence on the exact original frame counts.
    static func officials(in movie: AVAsset, among anchors: [PlayerBox]) async throws -> [PlayerBox] {
        guard !anchors.isEmpty else { return [] }
        let generator = AVAssetImageGenerator(asset: movie)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        defer { generator.cancelAllCGImageGeneration() }
        var found = [PlayerBox]()
        for box in anchors where box.numberSeen && box.selected != true {
            try Task.checkCancellation()
            guard let frame = try? await generator.image(at: frameTime(box.time)),
                  abs(frame.actualTime.seconds - box.time) < 0.001,
                  RefereeUniform.matches(frame.image, rect: box.rect, upperBodyOnly: box.upperBodyOnly == true)
            else { continue }
            found.append(box)
        }
        try Task.checkCancellation()
        return found
    }

    /// Stored presentation timestamps can fall between ticks. Round into
    /// the requested frame so that a seek cannot land on the preceding one.
    static func frameTime(_ seconds: Double) -> CMTime {
        CMTime(value: CMTimeValue((seconds * 60_000).rounded(.up)), timescale: 60_000)
    }
}

/// Re-read the moving body periodically, even if patch matching reports
/// success. Stop at the first conflicting frame only after a second, independent
/// frame shows the same other number. This works in either time direction.
struct NumberCheck {
    private var last: Double
    private var other: String?

    init(start: Double) { last = start }

    func due(at time: Double) -> Bool {
        abs(time - last) >= (other == nil ? 1.5 : 0.12)
    }

    mutating func reject(from readings: Set<String>, at time: Double) -> Double? {
        guard due(at: time) else { return nil }
        let value = readings.count == 1 ? readings.first : nil
        defer { last = time; other = value }
        guard let value, value == other, abs(time - last) < 0.5 else { return nil }
        return last
    }
}
