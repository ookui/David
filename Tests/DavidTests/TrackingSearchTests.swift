import CoreGraphics
import Foundation
import Testing
@testable import David

@Suite("局部追踪搜索")
struct TrackingSearchTests {
    private func frame(_ leftEdges: [Int], level: CGFloat = 1) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 640, height: 360,
            bitsPerComponent: 8, bytesPerRow: 640 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0.92, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        for x in leftEdges {
            context.setFillColor(red: 0.8 * level, green: 0.09, blue: 0.1, alpha: 1)
            context.fill(CGRect(x: x + 12, y: 208, width: 24, height: 20))
            context.setFillColor(red: 0.04, green: 0.10, blue: 0.56 * level, alpha: 1)
            context.fill(CGRect(x: x, y: 168, width: 48, height: 40))
            context.setFillColor(gray: 0.10, alpha: 1)
            for dx in [6, 28] {
                context.fill(CGRect(x: x + dx, y: 132, width: 14, height: 36))
            }
        }
        return try #require(context.makeImage())
    }

    private var seed: PlayerBox {
        PlayerBox(time: 1, rect: CGRect(x: 0.4, y: 132.0 / 360, width: 48.0 / 640,
                                        height: 96.0 / 360), selected: true)
    }

    @Test func indistinguishablePlayersOnOppositeSidesStayAmbiguous() throws {
        let initial = try frame([256])
        let pair = try frame([228, 284])
        for dt in [1.0 / 12, 0.5] {
            var tracker = SkaterTracker(seed: seed, color: .blue)
            _ = tracker.process(initial, at: seed.time)
            let ambiguous = tracker.process(pair, at: seed.time + dt)
            #expect(ambiguous == nil)
            let next = tracker.process(initial, at: seed.time + dt + 1.0 / 12)
            let recovered = try #require(next)
            #expect(abs(recovered.rect.midX - seed.rect.midX) < 0.005)
        }
    }

    @Test func longerGapKeepsRunnerUpWithinWiderAmbiguityMargin() throws {
        let initial = try frame([256])
        let pair = try frame([228, 296])
        var tracker = SkaterTracker(seed: seed, color: .blue)
        _ = tracker.process(initial, at: seed.time)
        var afterGap = tracker
        // The same two candidates differ by 2.652 in motion penalty.
        // This exceeds the normal margin (2), but not the post-gap margin (5).
        let immediate = tracker.process(pair, at: seed.time + 1.0 / 12)
        let delayed = afterGap.process(pair, at: seed.time + 0.5)
        let visible = try #require(immediate)
        #expect(abs(visible.rect.midX * 640 - 252) < 1)
        #expect(delayed == nil)
    }

    /// Frame generation, video decoding, Vision and OCR are outside the timed region.
    /// DAVID_TRACKING_BENCHMARK=1 scripts/test.sh -c release --filter TrackingSearchTests
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_TRACKING_BENCHMARK"] == "1"))
    func measureLocalTracking() throws {
        let frames = try (0..<36).map { i in
            try frame((12..<16).contains(i) ? [] : [256 + 4*i], level: 1 - CGFloat(i % 5) * 0.03)
        }
        func run() -> [PlayerBox?] {
            var tracker = SkaterTracker(seed: seed, color: .blue)
            return frames.enumerated().map { i, image in
                tracker.process(image, at: seed.time + Double(i) / 12)
            }
        }
        let reference = run()
        #expect(reference[12..<16].allSatisfy { $0 == nil })
        #expect(reference.compactMap { $0 }.count == 32)
        var samples = [Double]()
        for _ in 0..<9 {
            let start = DispatchTime.now().uptimeNanoseconds
            let actual = (0..<12).map { _ in run() }
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            samples.append(Double(elapsed) / 1e6 / Double(actual.count * frames.count))
            #expect(actual.allSatisfy { $0 == reference })
        }
        print("SkaterTracker.process: \(samples.sorted()[samples.count / 2]) ms/frame (median of 9 × 432 frames)")
    }
}
