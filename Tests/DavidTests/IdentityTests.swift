import Testing
import Foundation
import CoreGraphics
@testable import David

@Suite("球员交叉与遮挡")
struct IdentityTests {
    private func player(_ t: Double, _ x: Double, number: Bool = false) -> PlayerBox {
        PlayerBox(time: t, rect: CGRect(x: x, y: 0.2, width: 0.1, height: 0.6), numberSeen: number)
    }

    @Test func oppositeSkaters() throws {
        // Both figures wear blue and have different helmets. The skater
        // travelling left occludes the target at their crossing.
        let start = player(0, 0.2, number: true)
        var tracker = SkaterTracker(seed: start, color: .blue)
        var result = [PlayerBox]()
        for i in 0...20 {
            let context = try #require(CGContext(data: nil, width: 480, height: 240, bitsPerComponent: 8,
                bytesPerRow: 1920, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 0.88, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 480, height: 240))
            func draw(_ x: Double, helmet: CGFloat) {
                context.setFillColor(red: helmet, green: 0.08, blue: 0.1, alpha: 1)
                context.fillEllipse(in: CGRect(x: x + 8, y: 162, width: 32, height: 30))
                context.setFillColor(red: 0.08, green: 0.13, blue: 0.37, alpha: 1)
                context.fill(CGRect(x: x, y: 104, width: 48, height: 60))
                context.setFillColor(gray: 0.1, alpha: 1)
                for offset in [4.0,28.0] {
                    context.fill(CGRect(x: x + offset, y: 48, width: 16, height: 56))
                }
            }
            let expected = 96 + Double(i) * 12
            draw(expected,helmet:0.84)
            draw(336 - Double(i)*12,helmet:0.08)
            if let box = tracker.process(try #require(context.makeImage()), at: Double(i)/12) {
                #expect(abs(box.rect.minX * 480 - expected) < 16)
                result.append(box)
            }
        }
        #expect(result.count >= 15)
        #expect((result.last?.rect.minX ?? 0) > 0.65)
    }

    @Test func rejectIdentityConflictEvenIfOneTrackerFailed() {
        let a = player(0,0.1,number:true), b = player(1,0.3,number:true)
        let span = ShiftDetector.TrackSpan(seed: a, end: 1, destination: b)
        let wrong = player(0.917,0.65)
        let track = span.merge(forward: [a,wrong], backward: [b])
        #expect(!track.contains(wrong))
        let left = player(0.25,0.15), right = player(0.75,0.25)
        let join = span.merge(forward:[a,left,player(0.50,0.17)],
                              backward:[player(0.51,0.47),right,b])
        #expect(join == [a,left,right,b])
    }

    @Test func missingFramesStayEmptyAndMarkersShareGeometry() throws {
        var a = player(1,0.2,number:true), b = player(1.167,0.22,number:true)
        let c = player(1.25,0.24)
        let track = ReviewTrack(boxes: ShiftDetector.continuousRuns([c, b, a]))
        #expect(track.rect(at:1.083) == nil)
        #expect(track.foot(at:1.083) == nil)
        #expect(track.trail(at:1.083).isEmpty)
        #expect(track.trail(at:c.time).count == 2)
        let rect = try #require(track.rect(at:1.2))
        #expect(track.foot(at:1.2) == CGPoint(x:rect.midX,y:rect.maxY))
        a.upperBodyOnly = true
        b.rect.origin.y = 0.4
        let partial = ReviewTrack(boxes:[a,b])
        #expect(partial.rect(at:1) != nil)
        #expect(partial.foot(at:1) == nil)
        #expect(partial.foot(at:b.time) == nil)
    }

    @Test func reanalysisPreservesCorrectionsAndNotes() throws {
        let movie = MovieSource(url: URL(fileURLWithPath:"/tmp/test.mov"),duration:16,label:"1")
        var game = Match(number:"88",movies:[movie])
        let anchor = player(4,0.25,number:true)
        let old = Highlight(sourceID:movie.id,start:0,end:16,boxes:[player(4,0.6)],confidence:0.68,
                            status:.kept,favorite:true,moments:[Moment(time:4,coachReply:"继续滑行")],decision:4)
        var manual = old
        manual.id = UUID()
        manual.modified = true
        manual.start = 3
        manual.end = 5
        game.clips = [old,manual]
        let update = DetectedShift(start:0,end:16,confidence:0.9,boxes:[anchor,player(4.08,0.27),player(6,0.34)])
        let changes = game.applyDetections([update],for:movie.id)
        #expect(changes.added == 0 && changes.refreshed == 1)
        let revised = try #require(game.clips.first)
        #expect(revised.id == old.id && revised.status == .kept && revised.favorite)
        #expect(revised.moments == old.moments && revised.decision == old.decision)
        #expect(revised.boxes.first == anchor)
        #expect(game.clips[1].boxes == manual.boxes)
        let reel = try #require(game.reel(game.kept).first)
        #expect(reel.boxes.map(\.time) == [4,6])
        #expect(reel.boxes.first == manual.boxes.first)
    }
}
