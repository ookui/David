@preconcurrency import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One full view per time in the coach's prompt. Never drop a frame and
/// silently attach the next image to a different decision.
enum TacticalFrames {
    private static let longestSide = 896
    private static let maxFrames = 14

    static func images(url: URL, times: [Double], focus: RinkToken) async throws -> [Data] {
        try Task.checkCancellation()
        guard !times.isEmpty else { return [] }
        guard focus.role == .focus, times.count <= maxFrames,
              times.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw LocalError("战术复盘的目标球员或取帧时刻无效。")
        }
        let asset = try await AnalysisMedia.asset(url)
        let end = try await asset.load(.duration).convertScale(60_000, method: .roundTowardPositiveInfinity)
        guard end.isNumeric, end.value > 0, times.allSatisfy({ $0 <= end.seconds + 0.0001 }) else {
            throw LocalError("战术复盘的取帧时刻超出了录像范围。")
        }
        // The end of an excerpt is an exclusive media boundary.
        let lastTick = CMTime(value: end.value - 1, timescale: end.timescale)
        let reader = AVAssetImageGenerator(asset: asset)
        reader.appliesPreferredTrackTransform = true
        reader.maximumSize = CGSize(width: longestSide, height: longestSide)
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        if #available(macOS 15, *) { reader.dynamicRangePolicy = .forceSDR }
        return try await withTaskCancellationHandler {
            var result = [Data]()
            for t in times {
                try Task.checkCancellation()
                let time = min(ShiftDetector.frameTime(t), lastTick)
                let frame: (image: CGImage, actualTime: CMTime)
                do { frame = try await reader.image(at: time) }
                catch {
                    try Task.checkCancellation()
                    throw error
                }
                try Task.checkCancellation()
                let actual = frame.actualTime.seconds
                guard actual.isFinite, abs(actual - t) <= 0.07 else {
                    throw LocalError("画面时间与复盘时刻不符，请在附近重新选帧。")
                }
                // The image track already enforces occlusion and camera cuts.
                // Use the same skate position as playback, never a lost marker.
                let feet = focus.position(at:actual,proposed:false)?.point ??
                    (abs(actual-t) <= 0.04 ? focus.position(at:t,proposed:false)?.point : nil)
                guard let feet else { throw LocalError("取帧时没有定位到目标球员，请在片段核验中检查跟踪。") }
                let data = try autoreleasepool {
                    try jpeg(render(frame.image, feet: feet))
                }
                result.append(data)
            }
            try Task.checkCancellation()
            return result
        } onCancel: {
            reader.cancelAllCGImageGeneration()
        }
    }

    static func render(_ image: CGImage, feet: CGPoint?) throws -> CGImage {
        let scale = min(1.0, Double(longestSide) / Double(max(image.width, image.height)))
        let w = max(1, Int((Double(image.width) * scale).rounded()))
        let h = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                                         CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw LocalError("无法绘制战术复盘画面。")
        }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        if let p = feet, (0...1).contains(p.x), (0...1).contains(p.y) {
            // Token y starts at the upper edge. Quartz y starts at the bottom.
            let x = p.x * CGFloat(w), y = (1 - p.y) * CGFloat(h)
            let r = max(7, min(16, CGFloat(min(w, h)) * 0.024))
            let circle = CGRect(x: x - r, y: y - r, width: 2*r, height: 2*r)
            canvas.setLineWidth(5)
            canvas.setStrokeColor(red: 0.04, green: 0.08, blue: 0.12, alpha: 1)
            canvas.strokeEllipse(in: circle)
            canvas.setLineWidth(2.6)
            canvas.setStrokeColor(red: 1, green: 0.88, blue: 0, alpha: 1)
            canvas.strokeEllipse(in: circle)
        }
        guard let output = canvas.makeImage() else { throw LocalError("无法绘制战术复盘画面。") }
        return output
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        for quality in [0.86, 0.72, 0.55, 0.40] {
            try Task.checkCancellation()
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
            else { break }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { break }
            if data.length <= 12_000_000 / maxFrames { return data as Data }
        }
        throw LocalError("无法在图片大小限制内生成战术复盘画面。")
    }
}
