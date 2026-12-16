import Foundation
import Testing
@testable import David

@Suite("战术白板与推演")
struct RinkTests {
    let unit = [CGPoint.zero,CGPoint(x:1,y:0),CGPoint(x:1,y:1),CGPoint(x:0,y:1)]

    @Test func perspectiveMappingAndRejection() throws {
        // Top and bottom widths differ by a factor of two. The mapped center is
        // the intersection of diagonals, not the bounding rectangle's center.
        let cam = [CGPoint(x:0.25,y:0.1),CGPoint(x:0.75,y:0.1),CGPoint(x:1,y:0.85),CGPoint(x:0,y:0.85)]
        let map = try #require(RinkTransform(cam,unit))
        let midpoint = try #require(map.project(CGPoint(x:0.5,y:0.35)))
        #expect(abs(midpoint.x - 0.5) < 0.0001)
        #expect(abs(midpoint.y - 0.5) < 0.0001)
        #expect(map.project(CGPoint(x:0.1,y:0.1)) == nil)
        #expect(RinkTransform([.zero,.zero,.zero,.zero],unit) == nil)
        #expect(RinkTransform(cam,[unit[0],unit[1],unit[3],unit[2]]) == nil)
    }

    @Test func noProjectionBeforeCalibrationOrAfterCut() throws {
        let box = PlayerBox(time:4,rect:CGRect(x:0.25,y:0.2,width:0.1,height:0.4),numberSeen:false)
        var after = box
        after.time = 4.5
        var board = RinkBoard()
        #expect(board.observed(boxes:[box],start:1,end:6).tokens.isEmpty)
        board.calibrations = [RinkRegistration(time:4,image:unit,ice:unit,fixed:true),
                              RinkRegistration(time:4.25,image:[],ice:[],fixed:false)]
        var partial = box
        partial.upperBodyOnly = true
        #expect(board.observed(boxes:[partial],start:1,end:6).tokens.isEmpty)
        let observed = board.observed(boxes:[box,after],start:1,end:6)
        let hero = try #require(observed.tokens.first)
        let frame = try #require(hero.position(at:4,proposed:false))
        let point = try #require(frame.point)
        #expect(abs(point.x - 0.30) < 0.0001)
        #expect(abs(point.y - 0.60) < 0.0001)
        #expect(!frame.knownNumber)
        #expect(hero.position(at:4.26,proposed:false) == nil)
        #expect(board.registration(at:4.25) == nil)
        board.calibrations[0].fixed = false
        let single = try #require(board.observed(boxes:[box,after],start:1,end:6).tokens.first)
        #expect(single.position(at:4,proposed:false) != nil)
        #expect(single.position(at:4.05,proposed:false) == nil)
    }

    @Test func futureCannotInfluenceDecision() throws {
        var play = RinkPlay()
        let token = RinkToken(role:.focus)
        play.put(token,sample:RinkSample(time:1,point:CGPoint(x:0.1,y:0.3)))
        let q = RinkQuestion()
        let before = q.prompt(play:play,plan:nil,number:"88",time:1.5)
        play.put(token,sample:RinkSample(time:2,point:CGPoint(x:0.9,y:0.5),knownNumber:true))
        let after = q.prompt(play:play,plan:nil,number:"88",time:1.5)
        #expect(before == after)
        #expect(!after.contains("#88"))
        let playback = try #require(play.tokens.first?.position(at:1.5,proposed:false)?.point)
        #expect(abs(playback.x - 0.5) < 0.0001)
        let copy = play.snapshot(at:1.5)
        #expect(copy.tokens.first?.samples.first?.point == CGPoint(x:0.1, y:0.3))
        #expect(copy.tokens.first?.samples.count == 1)
        #expect(after.contains("只问一到两个"))
    }

    @Test func puckDisappearsAndEditsPersistSeparately() throws {
        var board = RinkBoard()
        let puck = RinkToken(role:.puck)
        board.actual.put(puck,sample:RinkSample(time:1,point:.zero))
        board.actual.put(puck,sample:RinkSample(time:1.2,point:nil))
        let actual = board.actual
        #expect(actual.tokens.first?.position(at:1.2,proposed:false) == nil)
        var plan = RinkPlan(name:"接应",time:1,play:actual.snapshot(at:1))
        plan.play.put(puck,sample:RinkSample(time:3,point:CGPoint(x:0.8,y:0.5)))
        board.plans.append(plan)
        #expect(plan.play.tokens.first?.position(at:2,proposed:true)?.point == CGPoint(x:0.4,y:0.25))
        #expect(board.actual == actual)
        let data = try JSONEncoder().encode(board)
        let copy = try JSONDecoder().decode(RinkBoard.self,from:data)
        #expect(copy == board)
    }

    @Test func discardedLocationsRemainOffTheBoard() {
        #expect(!RinkBoard.onSurface(CGPoint(x:0.01,y:0.03)))
        #expect(!RinkBoard.onSurface(CGPoint(x:0.90,y:1.1)))
        #expect(RinkBoard.onSurface(CGPoint(x:0.5,y:1)))
        #expect(RinkBoard.onSurface(CGPoint(x:0,y:0.5)))
        let board = RinkBoard(calibrations:[RinkRegistration(time:0,image:unit,ice:unit,fixed:true)])
        let blurry = PlayerBox(time:1,rect:CGRect(x:0.1,y:0.2,width:0.15,height:0.5),confidence:0.3)
        let clipped = PlayerBox(time:2,rect:CGRect(x:0.2,y:0.8,width:0.2,height:0.2))
        #expect(board.observed(boxes:[blurry,clipped],start:0,end:3).tokens.isEmpty)
    }

    @Test func regionCoordinatesRoundTrip() throws {
        for region in RinkRegion.allCases {
            let layout = IceLayout(CGSize(width:500,height:290),region)
            let p = CGPoint(x:region.offset+region.fraction/2,y:0.33)
            let result = try #require(layout.ice(layout.display(p)))
            #expect(abs(result.x-p.x)<1e-8)
            #expect(abs(result.y-p.y)<1e-8)
        }
    }
}
