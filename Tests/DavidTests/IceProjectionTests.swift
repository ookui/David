import Foundation
import Testing
@testable import David

@Suite("局部冰场与全片复盘")
struct IceProjectionTests {
    private let depth = CGRect(x:0.08,y:0.49,width:0.86,height:0.33)
    private let left = IceZoneSample(time:4.235,zone:.left,goal:CGPoint(x:0.30,y:0.58),
                                    blue:IceBlueLine(slope:-0.47,intercept:1.275),confidence:0.85)

    @Test func leftEndNeverSpansTheOppositeGoal() throws {
        let map = IceMap(sample:left,depth:depth)
        let goal = try #require(map.project(CGPoint(x:0.30,y:0.58)))
        #expect(abs(goal.x-RinkGeometry.goalLine)<0.0001 && abs(goal.y-0.50)<0.0001)
        let skates = [(0.585,0.627),(0.706,0.545),(0.289,0.592),(0.334,0.577),
                      (0.907,0.691),(0.180,0.603),(0.476,0.634),(0.422,0.616)]
        for (x,y) in skates {
            let p = CGPoint(x:x,y:y)
            let q = try #require(map.project(p))
            #expect(q.x < RinkGeometry.blueLine)
            let recovered = try #require(map.image(q))
            #expect(hypot(recovered.x-x,recovered.y-y)<1e-6)
        }
        let blue = try #require(map.project(CGPoint(x:1.275-0.47*0.8,y:0.8)))
        #expect(abs(blue.x-RinkGeometry.blueLine)<1e-7)
        #expect(map.image(CGPoint(x:0.90,y:0.5)) == nil)
    }

    @Test func suggestedRouteMustStayBelowTheBoards() throws {
        var frame = left
        frame.boards = [0.62,0.52,0.55]
        let camera = IceMap(sample:frame,depth:depth)
        let behind = try #require(camera.project(CGPoint(x:0.1,y:0.54)))
        let skates = try #require(camera.project(CGPoint(x:0.1,y:0.67)))
        #expect(camera.image(behind) == nil)
        #expect(camera.image(skates) != nil)
    }

    @Test func mirroredEndAndUnknownRegion() throws {
        let right = IceZoneSample(time:4.235,zone:.right,goal:CGPoint(x:0.70,y:0.58),
                                  blue:IceBlueLine(slope:0.47,intercept:-0.275),confidence:0.85)
        let a = IceMap(sample:left,depth:depth)
        let b = IceMap(sample:right,depth:depth)
        for x in stride(from:0.0,through:1,by:0.05) {
            for y in stride(from:0.0,through:1,by:0.10) {
                let p = try #require(a.project(CGPoint(x:x,y:y)))
                let q = try #require(b.project(CGPoint(x:1-x,y:y)))
                #expect(RinkBoard.onSurface(p) && RinkBoard.onSurface(q))
                #expect(abs(p.x+q.x-1)<1e-6 && abs(p.y-q.y)<1e-6)
                let back = try #require(b.image(q))
                #expect(hypot(back.x-(1-x),back.y-y)<1e-6)
            }
        }
        let wide = try #require(IceMap(sample:nil).project(CGPoint(x:0.99,y:0.5)))
        #expect(wide.x < 0.8)
        let corrected = try #require(IceMap(sample:left,override:.right).project(CGPoint(x:0.12,y:0.5)))
        #expect(corrected.x > 1-RinkGeometry.blueLine)
    }

    @Test func manualLandmarksTakePriorityAndOldImageAdviceStaysInSync() throws {
        let points: [CGPoint] = [.zero,CGPoint(x:1,y:0),CGPoint(x:1,y:1),CGPoint(x:0,y:1)]
        let calibration = RinkRegistration(time:1,image:points,ice:points,fixed:true)
        let map = IceMap(sample:left,registration:calibration)
        let p = CGPoint(x:0.63,y:0.55)
        #expect(map.project(p) == p)
        let raw = TacticalAdvice(time:1,space:.image,registrationID:nil,origin:p,
                                 end:CGPoint(x:0.43,y:0.52),pass:false,label:"滑行",reply:"接应")
        let camera = IceMap(sample:left,depth:depth)
        let projected = try #require(raw.onIce(camera))
        let estimate = TacticalAdvice(time:1,space:.estimated,registrationID:nil,origin:projected.origin,
                                      end:projected.end,pass:false,label:"滑行",reply:"接应",projection:camera)
        let advice = try #require(estimate.video(on:RinkBoard()))
        #expect(hypot(advice.origin.x-p.x,advice.origin.y-p.y)<1e-6)
    }

    @Test func reviewRespectsEditsAndInvalidatesOlderAdvice() throws {
        var hero = RinkToken(role:.focus)
        for i in 0...39 {
            let time = Double(i)/10
            hero.insert(RinkSample(time:time,point:CGPoint(x:0.12+time*0.02,y:0.60-time*0.01),
                                   knownNumber:true,detected:true))
        }
        var mate = RinkToken(role:.teammate)
        mate.samples = hero.samples.map { s in
            var v = s
            v.point?.x -= 0.045
            return v
        }
        let play = RinkPlay(tokens:[hero,mate])
        let square = [CGPoint.zero, CGPoint(x:1,y:0), CGPoint(x:1,y:1),CGPoint(x:0,y:1)]
        let registration = RinkRegistration(time:0,image:square,ice:square,fixed:true)
        let setup = IceTimeline(board:RinkBoard(calibrations:[registration]),depth:depth)
        func review(_ prefs: ReviewSettings?) -> StageReport {
            StageReport.prepare(play:play,start:0,end:4,number:"88",timeline:setup,settings:prefs,demo:false)
        }
        var prefs = review(nil).settings
        #expect(review(nil).stages.allSatisfy { $0.options.isEmpty })
        prefs.direction = .right
        prefs.possessions[1] = .gained
        prefs.tasks = [1:.support]
        let report = review(prefs)
        let first = try #require(report.stages.first)
        #expect(first.isFilm && first.options.isEmpty)
        #expect(report.current(at:first.start)?.id == first.id)
        var settings = report.settings
        let feet = try #require(first.actual.first)
        let action = TacticalAction(time:first.start,label:"接应",video:[feet,CGPoint(x:0.20,y:0.50)],ice:[])
        let phase = FilmPhase(start:first.start,end:first.end,state:.gained,title:"守转攻",summary:"拉开接应",actions:[action])
        settings.film = TacticalFilm(key:report.key,model:"test",phases:[phase])
        let restored = review(settings)
        #expect(restored.stages.first?.actions == [action])
        settings.direction = .left
        #expect(review(settings).settings.film == nil)
        settings.possessions[first.id] = .home
        #expect(review(settings).settings.possessions[first.id] == .home)
        #expect(settings.resolved(for:[]).possessions.isEmpty)
    }
}
