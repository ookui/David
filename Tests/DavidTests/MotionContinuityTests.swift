import Foundation
import Testing
@testable import David

@Suite("球员轨迹跳变与跨段证据")
struct MotionContinuityTests {
    private func point(_ time: Double, _ center: Double) -> PlayerBox {
        PlayerBox(time: time, rect: CGRect(x: center - 0.01, y: 0.46, width: 0.02, height: 0.07))
    }

    @Test func goalieDetourIsRemovedInFullFromPlaybackAndBoard() throws {
        // A crossing followed by 29 plausible detections of the wrong player.
        // The return to the skater covers nine body widths in 0.13 seconds.
        let before = [point(1695.9, 0.569), point(1695.967, 0.567)]
        let goalie = (0...28).map { i in
            point(1696.633 + Double(i) / 12, 0.657 - Double(i) * 0.001)
        }
        let after = [point(1699.1, 0.446), point(1699.18, 0.443)]
        let track = ReviewTrack(boxes: before + goalie + after)
        #expect(track.boxes.map(\.time) == (before + after).map(\.time))
        #expect(track.rect(at: 1696.82) == nil)
        #expect(track.foot(at: 1698.5) == nil)
        #expect(track.rect(at: 1699.1) == after[0].rect)
        let board = track.skateObservations(in: 1695...1700)
        let resumed = try #require(board.first { $0.time == 1699.1 })
        #expect(resumed.breakBefore == true)
        #expect(track.trail(at: 1699.18, duration: 5).count == 2)
        #expect(MotionContinuity.checked(track.boxes) == track.boxes)
    }

    @Test func singleFrameJumpDoesNotCreateAnInterpolatedBridge() {
        let track = ReviewTrack(boxes: [point(1, 0.5), point(1.06, 0.7), point(1.12, 0.504)])
        #expect(track.boxes.count == 2)
        #expect(track.boxes.last?.breakBefore == true)
        #expect(track.rect(at: 1.06) == nil)
    }

    @Test func manualSelectionAndVerifiedNumberSurviveMotionFiltering() {
        for manual in [true, false] {
            var anchor = point(1.16, 0.69)
            anchor.selected = manual
            anchor.numberSeen = !manual
            let boxes = [point(1, 0.5), point(1.08, 0.7), anchor, point(1.24, 0.504)]
            #expect(MotionContinuity.checked(boxes) == boxes)
            #expect(ReviewTrack(boxes: boxes).rect(at: anchor.time) == anchor.rect)
        }
    }

    @Test func fastCameraPanAndSustainedReversalKeepTheirSamples() {
        let pan = [point(1, 0.2), point(1.08, 0.31), point(1.16, 0.4), point(1.24, 0.5)]
        #expect(MotionContinuity.checked(pan) == pan)
        let turn = (0...24).map { i in
            point(Double(i) / 12, 0.6 - abs(Double(i) - 12) * 0.012)
        }
        #expect(MotionContinuity.checked(turn) == turn)
    }

    @Test func mergeRequiresEvidenceAcrossMiddleAndAtBothEnds() {
        let observations = (1..<60).map { point(Double($0) / 2, 0.5) }
        #expect(MotionContinuity.spansGap(observations, from: 0, to: 30))
        let switched = observations.map { point($0.time, $0.time < 15 ? 0.2 : 0.8) }
        #expect(!MotionContinuity.spansGap(switched, from: 0, to: 30))
        let emptyMiddle = observations.filter { $0.time < 12 || $0.time > 18 }
        #expect(!MotionContinuity.spansGap(emptyMiddle, from: 0, to: 30))
        let lateStart = observations.filter { $0.time >= 5 }
        #expect(!MotionContinuity.spansGap(lateStart, from: 0, to: 30))
        let earlyEnd = observations.filter { $0.time <= 25 }
        #expect(!MotionContinuity.spansGap(earlyEnd, from: 0, to: 30))
        let sparse = (1...9).map { point(Double($0) * 3, 0.5) }
        #expect(!MotionContinuity.spansGap(sparse, from: 0, to: 30))
    }

    @Test func recoveryRejectsIsolatedDetectionsAndDuplicateCrops() {
        let pair = [point(1, 0.5), point(1.08, 0.51)]
        let far = point(1.16, 0.81)
        let isolated = point(3, 0.51)
        let points = pair + [far, isolated]
        #expect(MotionContinuity.supported(points, cadence: 1.0 / 12) == pair)
        #expect(MotionContinuity.supported([isolated, isolated], cadence: 0.5).isEmpty)
    }
}
