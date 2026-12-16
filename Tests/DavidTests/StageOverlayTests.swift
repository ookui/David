import Foundation
import Testing
@testable import David

@Suite("复盘路线同步")
struct StageOverlayTests {
    @Test func interpolateBeforeReprojectionOnUnevenTimestamps() throws {
        let points = [CGPoint(x:0,y:0),CGPoint(x:1,y:1),CGPoint(x:2,y:2)]
        let trace = try #require(StageTrace(points:points,times:[20,21,24],at:21.75) {
            CGPoint(x:$0.x*$0.x,y:$0.y)
        })
        #expect(trace.current == CGPoint(x:1.5625,y:1.25))
        #expect(trace.elapsed.currentPoint == trace.current)
        #expect(trace.whole.currentPoint == CGPoint(x:4,y:2))
    }

    @Test func neverJoinAcrossAHiddenPartOrPointAtAnInvisibleDestination() throws {
        let points = [CGPoint(x:10,y:1),CGPoint(x:20,y:2),CGPoint(x:30,y:3)]
        let trace = try #require(StageTrace(points:points,times:[3,4,5],at:4) { $0.x == 20 ? nil : $0 })
        #expect(trace.current == nil)
        #expect(trace.tip == nil)
        let cropped = try #require(StageTrace(points:points,times:[3,4,5],at:3.5) { $0.x > 20 ? nil : $0 })
        #expect(cropped.current == CGPoint(x:15,y:1.5))
        #expect(cropped.tip == nil)
        #expect(StageTrace(points:points,times:[3,4,5],at:5.05) { $0 } == nil)
        #expect(StageTrace(points:points,times:[3,4,4],at:3) { $0 } == nil)
    }
}
