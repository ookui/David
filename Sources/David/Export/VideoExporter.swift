import Foundation
@preconcurrency import AVFoundation
import CoreImage
import CoreText
import Vision

/// All timestamps are absolute positions in the source movie, in seconds.
struct VideoCut: Sendable {
    let url: URL
    let start: Double
    let end: Double
    let boxes: [PlayerBox]
    let number: String
}

private enum VideoExportError: LocalizedError {
    case empty, sourceCollision, invalidClip(String), unsupported, render, incomplete

    var errorDescription: String? {
        switch self {
        case .empty: return "没有可导出的片段。"
        case .sourceCollision: return "请选择新的文件名，不能覆盖比赛原片。"
        case let .invalidClip(name): return "无法读取「\(name)」的指定时间段。请检查原片和片段起止时间。"
        case .unsupported: return "暂时无法将这组片段编码为 MP4。"
        case .render: return "处理视频帧失败，未写入导出文件。"
        case .incomplete: return "视频没有完整导出。"
        }
    }
}

enum VideoExporter {
    /// Render to a sibling file and replace only after success so cancellation
    /// or a failed privacy pass cannot leave a partially written movie.
    static func export(
        _ cuts: [VideoCut], to destination: URL, marked: Bool, blurFaces: Bool = false,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        try Task.checkCancellation()
        guard !cuts.isEmpty else { throw VideoExportError.empty }
        let manager = FileManager.default
        let path = destination.resolvingSymlinksInPath().standardizedFileURL
        let fileID = try? path.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        let collides = Set(cuts.map(\.url)).contains { url in
            let source = url.resolvingSymlinksInPath().standardizedFileURL
            if source == path { return true }
            guard let fileID, let original = try? source.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            else { return false }
            return fileID.isEqual(original)
        }
        guard destination.isFileURL, !collides else { throw VideoExportError.sourceCollision }
        if manager.fileExists(atPath: destination.path),
           try destination.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile != true {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".david-\(UUID()).mp4")
        defer { try? manager.removeItem(at: temp) }
        progress(0)
        let composition = AVMutableComposition()
        guard let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoExportError.unsupported
        }
        var sound: AVMutableCompositionTrack?
        var cursor = CMTime.zero
        var instructions: [VideoCutInstruction] = []
        var canvas = CGSize.zero
        var fps = 0.0
        var sources: [URL: AVURLAsset] = [:]
        for (index, cut) in cuts.enumerated() {
            try Task.checkCancellation()
            let invalid = VideoExportError.invalidClip(cut.url.lastPathComponent)
            guard cut.url.isFileURL, cut.start.isFinite, cut.end.isFinite, cut.start >= 0, cut.end > cut.start else { throw invalid }
            let asset = sources[cut.url] ?? AVURLAsset(url: cut.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            sources[cut.url] = asset
            guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw invalid }
            let (size, transform, span, rate) = try await video.load(.naturalSize, .preferredTransform, .timeRange, .nominalFrameRate)
            let requested = CMTimeRange(
                start: CMTime(seconds: cut.start, preferredTimescale: 60_000),
                end: CMTime(seconds: cut.end, preferredTimescale: 60_000))
            let clip = CMTimeRangeGetIntersection(requested, otherRange: span)
            guard clip.isValid, !clip.isEmpty, size.width > 0, size.height > 0 else { throw invalid }
            if index == 0 {
                let upright = CGRect(origin: .zero, size: size).applying(transform).standardized.size
                let scale = min(1, 3840 / max(upright.width, upright.height), 2160 / min(upright.width, upright.height))
                canvas = CGSize(width: (upright.width * scale / 2).rounded() * 2, height: (upright.height * scale / 2).rounded() * 2)
                guard canvas.width > 0, canvas.height > 0 else { throw invalid }
            }
            fps = max(fps, Double(rate))
            try picture.insertTimeRange(clip, of: video, at: cursor)
            if let audio = try await asset.loadTracks(withMediaType: .audio).first {
                let range = CMTimeRangeGetIntersection(clip, otherRange: try await audio.load(.timeRange))
                if range.isValid && !range.isEmpty {
                    if sound == nil {
                        sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                    }
                    guard let sound else { throw VideoExportError.unsupported }
                    // Retain a silent lead-in if the sound recorder started late.
                    try sound.insertTimeRange(range, of: audio, at: cursor + (range.start - clip.start))
                }
            }
            let range = CMTimeRange(start: cursor, duration: clip.duration)
            instructions.append(try VideoCutInstruction(
                timeRange: range, trackID: picture.trackID, sourceStart: clip.start.seconds,
                size: size, transform: transform, cut: cut, marked: marked, privacy: blurFaces))
            cursor = range.end
            progress(0.05 * Double(index + 1) / Double(cuts.count))
        }
        let render = AVMutableVideoComposition()
        render.renderSize = canvas
        render.frameDuration = CMTime(seconds: 1 / min(60, fps > 0 ? fps : 30), preferredTimescale: 60_000)
        render.customVideoCompositorClass = ShiftCompositor.self
        render.instructions = instructions
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality),
              session.supportedFileTypes.contains(.mp4) else { throw VideoExportError.unsupported }
        session.videoComposition = render
        session.shouldOptimizeForNetworkUse = true
        try Task.checkCancellation()
        try await encode(session, to: temp, progress: progress)
        try Task.checkCancellation()
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: temp)
        } else {
            try manager.moveItem(at: temp, to: destination)
        }
        progress(1)
    }

    private static func encode(
        _ session: AVAssetExportSession, to url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let monitor = Task {
            while !Task.isCancelled {
                progress(min(0.99, 0.05 + Double(session.progress) * 0.94))
                try await Task.sleep(nanoseconds: 180_000_000)
            }
        }
        defer { monitor.cancel() }
        if #available(macOS 15, *) {
            try await session.export(to: url, as: .mp4)
        } else {
            session.outputFileType = .mp4
            session.outputURL = url
            await withTaskCancellationHandler {
                await session.export()
            } onCancel: {
                session.cancelExport()
            }
            if session.status == .cancelled { throw CancellationError() }
            if let error = session.error { throw error }
            guard session.status == .completed else { throw VideoExportError.incomplete }
        }
    }
}

final class VideoCutInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    var requiredSourceTrackIDs: [NSValue]? { [NSNumber(value: trackID)] }
    let trackID: CMPersistentTrackID
    let sourceStart: Double
    let size: CGSize
    let transform: CGAffineTransform
    let track: ReviewTrack
    let badge: CIImage?
    let privacy: Bool

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, sourceStart: Double,
         size: CGSize, transform: CGAffineTransform, cut: VideoCut, marked: Bool, privacy: Bool,
         showNumber: Bool = true) throws {
        self.timeRange = timeRange
        self.trackID = trackID
        self.sourceStart = sourceStart
        self.size = size
        // AVFoundation describes a top-left display transform. Core Image uses
        // bottom-left coordinates. Normalize the origin after this conversion.
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        self.transform = flip.concatenating(transform).concatenating(flip)
        self.track = ReviewTrack(boxes: marked ? cut.boxes : [])
        self.badge = marked && showNumber && !cut.boxes.isEmpty ? try Self.drawBadge(number: cut.number.isEmpty ? "我" : cut.number) : nil
        self.privacy = privacy
    }

    private static func drawBadge(number: String) throws -> CIImage {
        // The tag floats above the helmet; a separate leader line points down.
        guard let c = CGContext(data: nil, width: 224, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw VideoExportError.render }
        c.setShadow(offset: CGSize(width: 0, height: -3), blur: 6, color: CGColor(gray: 0, alpha: 0.7))
        let gold = PlayPalette.focusRGB
        c.setFillColor(red: gold.x, green: gold.y, blue: gold.z, alpha: 1)
        c.addPath(CGPath(roundedRect: CGRect(x: 10, y: 12, width: 204, height: 108), cornerWidth: 54, cornerHeight: 54, transform: nil))
        c.fillPath()
        c.setShadow(offset: .zero, blur: 0, color: nil)
        let text = String(number.prefix(3))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("HelveticaNeue-Bold" as CFString, text.count > 2 ? 74 : 86, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.04, green: 0.106, blue: 0.145, alpha: 1)
        ]))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        c.textPosition = CGPoint(x: 112 - bounds.midX, y: 66 - bounds.midY)
        CTLineDraw(line, c)
        guard let image = c.makeImage() else { throw VideoExportError.render }
        return CIImage(cgImage: image)
    }
}

/// A per-frame compositor lets each original retain its own orientation and
/// aspect ratio even when landscape and phone footage share a single timeline.
final class ShiftCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                                   kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                                   kCVPixelFormatType_32BGRA]]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            do {
                try compose(request)
            } catch {
                request.finish(with: error)
            }
        }
    }

    private func compose(_ request: AVAsynchronousVideoCompositionRequest) throws {
        guard let cut = request.videoCompositionInstruction as? VideoCutInstruction,
              let input = request.sourceFrame(byTrackID: cut.trackID),
              let output = request.renderContext.newPixelBuffer() else { throw VideoExportError.render }
        let bounds = CGRect(origin: .zero, size: request.renderContext.size)
        let source = CIImage(cvPixelBuffer: input)
        let frame = try cut.frame(from: source, at: request.compositionTime, bounds: bounds)
        let destination = CIRenderDestination(pixelBuffer: output)
        destination.colorSpace = colorSpace
        destination.isFlipped = true
        let task = try context.startTask(toRender: frame, to: destination)
        _ = try task.waitUntilCompleted()
        request.finish(withComposedVideoFrame: output)
    }
}

extension VideoCutInstruction {
    func frame(from source: CIImage, at time: CMTime, bounds: CGRect) throws -> CIImage {
        let native = source.transformed(by: CGAffineTransform(
            scaleX: self.size.width / source.extent.width, y: self.size.height / source.extent.height))
        let upright = native.transformed(by: self.transform)
        let scale = min(bounds.width / upright.extent.width, bounds.height / upright.extent.height)
        let fit = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let centered = fit.transformed(by: CGAffineTransform(
            translationX: bounds.midX - fit.extent.midX, y: bounds.midY - fit.extent.midY))
        var frame = centered.composited(over: CIImage(color: .black).cropped(to: bounds))
        if self.privacy { frame = try Self.concealFaces(in: frame, bounds: bounds) }
        let sourceTime = self.sourceStart + (time - timeRange.start).seconds
        if let rect = self.track.rect(at: sourceTime) {
            if let foot = track.foot(at: sourceTime) {
                guard let ring = SkateRing.patch(source: frame, video: centered.extent,
                                                 marker: rect, foot: foot) else { throw VideoExportError.render }
                frame = ring.layer.cropped(to: centered.extent).composited(over: frame)
            }
            guard let badge = self.badge else { return frame.cropped(to: bounds) }
            let factor = max(16, min(bounds.width, bounds.height) * 0.044) / badge.extent.height
            let scaled = badge.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
            let place = Self.tagPlacement(head: CGPoint(x: centered.extent.minX + rect.midX * centered.extent.width,
                                                        y: centered.extent.maxY - rect.minY * centered.extent.height),
                                          player: rect.height * centered.extent.height,
                                          tag: scaled.extent.size, bounds: bounds)
            if let line = place.line {
                let gold = CIColor(red: PlayPalette.focusRGB.x, green: PlayPalette.focusRGB.y, blue: PlayPalette.focusRGB.z)
                let width = max(1.5, scaled.extent.height * 0.07)
                let shade = CIImage(color: CIColor(red: 0.04, green: 0.1, blue: 0.14, alpha: 0.75))
                    .cropped(to: CGRect(x: line.x - width, y: line.lowerBound, width: 2 * width, height: line.upperBound - line.lowerBound))
                let stroke = CIImage(color: gold)
                    .cropped(to: CGRect(x: line.x - width / 2, y: line.lowerBound, width: width, height: line.upperBound - line.lowerBound))
                let dot = CIImage(color: gold).cropped(to: CGRect(x: line.x - 1.6 * width, y: line.lowerBound - 1.6 * width,
                                                                  width: 3.2 * width, height: 3.2 * width))
                    .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.6])
                frame = dot.composited(over: stroke.composited(over: shade.composited(over: frame)))
            }
            let label = scaled.transformed(by: CGAffineTransform(translationX: place.origin.x, y: place.origin.y))
            frame = label.composited(over: frame)
        }
        return frame.cropped(to: bounds)
    }

    struct TagPlacement {
        let origin: CGPoint
        /// Vertical leader line at x, from the helmet up to the tag.
        let line: (x: CGFloat, lowerBound: CGFloat, upperBound: CGFloat)?
    }

    /// Bottom-left coordinates. Lift the tag about one player height above the
    /// helmet so it covers the air above the play, not the skaters next to him.
    static func tagPlacement(head: CGPoint, player: CGFloat, tag: CGSize, bounds: CGRect) -> TagPlacement {
        let lift = max(tag.height * 1.1, min(player * 0.9, tag.height * 2.6))
        let gap = max(2, tag.height * 0.12)
        let left = min(max(bounds.minX, head.x - tag.width / 2), bounds.maxX - tag.width)
        let bottom = min(max(bounds.minY, head.y + gap + lift), bounds.maxY - tag.height)
        let start = head.y + gap, end = bottom
        let line = end - start > tag.height * 0.35
            ? (x: head.x, lowerBound: start, upperBound: end + tag.height * 0.2) : nil
        return TagPlacement(origin: CGPoint(x: left, y: bottom), line: line)
    }

    // Process every frame, including frames with no player marker. If Vision
    // fails, abort the export instead of silently passing through that frame.
    private static func concealFaces(in frame: CIImage, bounds: CGRect) throws -> CIImage {
        let request = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(ciImage: frame, options: [:]).perform([request])
        var result = frame
        for face in request.results ?? [] {
            let region = VNImageRectForNormalizedRect(face.boundingBox, Int(bounds.width), Int(bounds.height))
            let area = region.insetBy(dx: -0.28 * region.width, dy: -0.33 * region.height).integral.intersection(bounds)
            guard !area.isEmpty else { continue }
            let blur = frame.cropped(to: area).clampedToExtent()
                .applyingGaussianBlur(sigma: max(12, region.width * 0.23)).cropped(to: area)
            result = blur.composited(over: result)
        }
        return result
    }
}
