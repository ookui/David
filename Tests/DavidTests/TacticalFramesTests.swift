import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import David

@Suite("战术复盘取帧")
struct TacticalFramesTests {
    private func splitImage() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 1792, height: 896, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1792, height: 448))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 448, width: 1792, height: 448))
        return try #require(context.makeImage())
    }

    private func yellowCenter(_ image: CGImage) throws -> CGPoint? {
        let bytes = try #require(image.dataProvider?.data)
        let pixel = try #require(CFDataGetBytePtr(bytes))
        var n = 0, sx = 0, sy = 0
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = y*image.bytesPerRow + x*4
                if pixel[i] > 190 && pixel[i+1] > 165 && pixel[i+2] < 65 {
                    sx += x; sy += y; n += 1
                }
            }
        }
        return n == 0 ? nil : CGPoint(x: Double(sx)/Double(n), y: Double(sy)/Double(n))
    }

    @Test func fullViewAndSkatesUseSameUprightCoordinates() throws {
        let input = try splitImage()
        let image = try TacticalFrames.render(input, feet: CGPoint(x: 0.75, y: 0.25))
        #expect(image.width == 896 && image.height == 448)
        let bytes = try #require(image.dataProvider?.data)
        let pixel = try #require(CFDataGetBytePtr(bytes))
        #expect(pixel[0] > 240 && pixel[image.bytesPerRow * 447] < 15)
        let center = try #require(try yellowCenter(image))
        #expect(abs(center.x - 672) < 1 && abs(center.y - 112) < 1)
        #expect(try yellowCenter(TacticalFrames.render(input, feet: nil)) == nil)
        #expect(try yellowCenter(TacticalFrames.render(input, feet: CGPoint(x: -0.01, y: 0.4))) == nil)
    }

    @Test func rejectMalformedFrameRequestsBeforeDecoding() async {
        let invalid = URL(fileURLWithPath: "/missing.mov")
        for times in [[Double.nan], [-0.5], Array(repeating: 0.25, count: 15)] {
            await #expect(throws: LocalError.self) {
                _ = try await TacticalFrames.images(url: invalid, times: times, focus: RinkToken(role: .focus))
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func shiftedExcerptPreservesSourceClockAndPortraitOrientation() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ExportTests().makeMovie(url, portrait: true)
        let saved = AnalysisMedia(url: url, sourceID: UUID(), start: 25, end: 26, blurred: false)
        var focus = RinkToken(role: .focus)
        focus.insert(RinkSample(time: 25.1, point: CGPoint(x: 0.3, y: 0.2), detected: true))
        focus.insert(RinkSample(time: 25.5, point: CGPoint(x: 0.7, y: 0.8), detected: true))
        let images = try await TacticalFrames.images(url: saved.playbackURL, times: [25.1, 25.5], focus: focus)
        #expect(try AIFrame.validate(images).count == 2)
        for (i, data) in images.enumerated() {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 180 && image.height == 320)
            let center = try #require(try yellowCenter(TacticalFrames.render(image, feet: nil)))
            #expect(abs(center.y - (i == 0 ? 64 : 256)) < 2)
        }
    }
}
