import CoreGraphics
import Foundation
import Testing
@testable import David

@Suite("遮挡后恢复球员定位")
struct TrackingRecoveryTests {
    private func box(_ x: Int) -> CGRect {
        CGRect(x: Double(x) / 384, y: 0.25, width: 0.125, height: 0.5)
    }

    private func frame(_ positions: [Int], blue: Bool = true) throws -> CGImage {
        let c = try #require(CGContext(data: nil, width: 384, height: 192,
            bitsPerComponent: 8, bytesPerRow: 384 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(gray: 0.9, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 384, height: 192))
        for x in positions {
            c.setFillColor(gray: 0.1, alpha: 1)
            c.fillEllipse(in: CGRect(x: x + 12, y: 124, width: 24, height: 20))
            c.fill(CGRect(x: x + 6, y: 48, width: 14, height: 36))
            c.fill(CGRect(x: x + 28, y: 48, width: 14, height: 36))
            c.setFillColor(red: blue ? 0.04 : 0.8, green: 0.12, blue: blue ? 0.6 : 0.08, alpha: 1)
            c.fill(CGRect(x: x, y: 84, width: 48, height: 40))
        }
        return try #require(c.makeImage())
    }

    @Test func patchSurvivesASecondOfOcclusionInEitherDirection() throws {
        let visible = try frame([144]), empty = try frame([])
        for sign in [1.0, -1.0] {
            let seed = PlayerBox(time: 2, rect: box(144), selected: true)
            var tracker = SkaterTracker(seed: seed, color: .blue)
            _ = tracker.process(visible, at: seed.time)
            for i in 1...11 {
                let hidden = tracker.process(empty, at: seed.time + sign * Double(i) / 12)
                #expect(hidden == nil)
            }
            let next = tracker.process(visible, at: seed.time + sign)
            let recovered = try #require(next)
            #expect(abs(recovered.rect.midX - seed.rect.midX) < 0.01)
            let samples = ShiftDetector.continuousRuns([seed, recovered])
            #expect(samples.first?.breakBefore != true)
            #expect(samples.last?.breakBefore == true)
            #expect(ReviewTrack(boxes: samples).rect(at: seed.time + sign / 2) == nil)
        }
    }

    @Test func firstMissChecksLocalDetectionAndCanResume() throws {
        let initial = try frame([144]), moved = try frame([200])
        for partial in [false, true] {
            let seed = PlayerBox(time: 2, rect: box(144), upperBodyOnly: partial)
            var tracker = SkaterTracker(seed: seed, color: .blue)
            _ = tracker.process(initial, at: 2)
            let time = 2 - 1.0 / 12
            let missed = tracker.process(moved, at: time)
            #expect(missed == nil)
            let detected = ShiftDetector.reacquire(tracker, near: seed, at: time, in: moved) { crop, _, torso in
                #expect(torso == partial)
                #expect(crop.contains(box(200)))
                return [box(200)]
            }
            let found = try #require(detected)
            #expect(found.time == time && found.rect == box(200))
            #expect(found.upperBodyOnly == partial)
            tracker.resume(at: found, in: moved)
            let resumed = tracker.process(try frame([228]), at: time - 1.0 / 12)
            let follow = try #require(resumed)
            #expect(abs(follow.rect.midX - box(228).midX) < 0.01)
        }
    }

    @Test func ambiguousWrongColorDistantAndExpiredCandidatesStayHidden() throws {
        let seed = PlayerBox(time: 0, rect: box(144))
        var tracker = SkaterTracker(seed: seed, color: .blue)
        _ = tracker.process(try frame([144]), at: 0)
        let twins = try frame([144, 200])
        let tied = ShiftDetector.reacquire(tracker, near: seed, at: 1.5, in: twins) { _, _, _ in
            [box(144), box(200)]
        }
        #expect(tied == nil)
        let opponent = ShiftDetector.reacquire(tracker, near: seed, at: 1.5, in: try frame([144], blue: false)) { _, _, _ in
            [box(144)]
        }
        #expect(opponent == nil)
        let distant = ShiftDetector.reacquire(tracker, near: seed, at: 1.5, in: try frame([288])) { _, _, _ in
            [box(288)]
        }
        #expect(distant == nil)
        let expired = ShiftDetector.reacquire(tracker, near: seed, at: 3.1, in: twins) { _, _, _ in
            Issue.record("恢复窗口结束后不应再请求人体检测")
            return [box(144)]
        }
        #expect(expired == nil)
    }
}
