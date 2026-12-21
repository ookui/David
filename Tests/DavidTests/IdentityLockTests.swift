import Foundation
import Testing
@testable import David

@Suite("手工选人后的身份与轨迹")
struct IdentityLockTests {
    private func point(_ t: Double, _ x: Double, selected: Bool = false, read: Bool = false) -> PlayerBox {
        PlayerBox(time: t, rect: CGRect(x: x, y: 0.51, width: 0.023, height: 0.081),
                  numberSeen: read, selected: selected ? true : nil)
    }

    @Test func twoSimilarTeammatesCannotRestartAMarkerElsewhere() {
        let seed = point(1, 0.39, selected: true)
        let other = [point(1.5, 0.18), point(2, 0.24)]
        #expect(ShiftDetector.linkedPositions(other, between: seed, and: nil).isEmpty)
        let good = [point(1.5, 0.40), point(2, 0.44)]
        #expect(ShiftDetector.linkedPositions(good, between: seed, and: nil) == good)
        let later = point(11, 0.5, read: true)
        let tail = [point(10, 0.48), point(10.5, 0.50)]
        #expect(ShiftDetector.linkedPositions(other + tail, between: seed, and: later) == tail)
        #expect(ShiftDetector.linkedPositions(other + tail + [later], between: seed, and: nil) == tail + [later])
        #expect(ShiftDetector.linkedPositions(good, between: nil, and: nil).isEmpty)
    }

    @Test func manualChoiceOverridesSimultaneousOcrAndNearbyPredictions() {
        let manual = point(1, 0.45, selected: true)
        let wrong = point(1, 0.16, read: true)
        for pair in [[manual, wrong], [wrong, manual]] {
            #expect(ReviewTrack(boxes: pair).rect(at: 1) == manual.rect)
        }
        var clip = Highlight(sourceID: UUID(), start: 0, end: 10, boxes:[point(9, 0.15)])
        #expect(clip.trackingAnchor(near: 9) == nil)
        clip.boxes += [manual, point(7, 0.4, read: true)]
        #expect(clip.trackingAnchor(near: 8) == manual)
    }

    @Test func unresolvedOldClickOnScreenIsNotAnAnchor() {
        var click = point(2, 0.4, selected: true)
        click.upperBodyOnly = true
        click.rect.size = CGSize(width: 0.0534, height: 0.19)
        let read = point(1, 0.38, read: true)
        let clip = Highlight(sourceID: UUID(), start: 0, end: 3, boxes: [read,click], status: .kept)
        #expect(clip.trackingAnchor(near: 2) == read)
        #expect(clip.fusionAnchors == [read])
        #expect(ReviewTrack(boxes: [click]).rect(at: click.time) == nil)
    }

    @Test func smoothingDoesNotSlideTheMarkerBetweenBodies() {
        let a = point(1, 0.40, selected: true)
        let path = [a,point(1.08, 0.40),point(1.16, 0.19),point(1.24, 0.19)]
        #expect(ShiftDetector.smooth(path, fixed: [1]) == path)
    }

    @Test func onlyAnActualJumpTriggersAnArchiveCheck() {
        let seed = point(1, 0.4, selected: true)
        var clip = Highlight(sourceID: UUID(), start: 1, end: 3, boxes:
            [seed, point(1.067, 0.37), point(1.13, 0.32), point(1.5, 0.18)], status: .kept)
        #expect(clip.suspectedSwitch?.anchor == seed)
        clip.boxes[2].rect = seed.rect
        #expect(clip.suspectedSwitch == nil)
    }

    @Test func onlyRepeatedConflictingNumbersStopTracking() {
        for direction in [1.0, -1.0] {
            var check = NumberCheck(start: 10)
            let t = 10 + direction * 2
            #expect(check.reject(from: ["8"], at: t) == nil)
            #expect(check.reject(from: ["8"], at: t) == nil)
            #expect(check.reject(from: ["8"], at: t + direction * 0.2) == t)
            var ambiguous = NumberCheck(start: 10)
            #expect(ambiguous.reject(from: ["8"], at: t) == nil)
            #expect(ambiguous.reject(from: ["8","3"], at: t + direction * 0.2) == nil)
            #expect(ambiguous.reject(from: ["8"], at: t + direction * 0.4) == nil)
        }
    }
}
