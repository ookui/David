import Foundation
import Testing
@testable import David

@Suite("按局势评估起步选择")
struct TacticalJudgmentTests {
    private func player(_ role: RinkRole, ticks: Int = 15, x: Double, y: Double,
                        dx: Double = 0, dy: Double = 0) -> RinkToken {
        var token = RinkToken(role:role)
        for i in 0...ticks {
            let t = Double(i)/10
            token.samples.append(RinkSample(time:t,point:CGPoint(x:x+dx*t,y:y+dy*t),detected:true))
        }
        return token
    }

    private func stage(_ tokens: [RinkToken], phase: RinkPossession = .gained, task: AttackTask = .support,
                       direction: AttackDirection = .right, reliable: Bool = true) throws -> ReviewStage {
        try #require(StageReview.analyze(play:RinkPlay(tokens:tokens),start:0,end:1.5,
                                         possession:phase,direction:direction,tasks:[1:task],
                                         reliable:{ _ in reliable },videoPoint:{ _,p in p }).first)
    }

    @Test func distinguishUsefulSupportFromCrowding() throws {
        let mate = player(.teammate,x:0.3,y:0.50)
        let wide = player(.focus,x:0.34,y:0.53,dx:0.03,dy:0.13)
        let close = player(.focus,x:0.34,y:0.63,dy:-0.14)
        let good = try stage([mate,wide])
        #expect(good.assessment?.judgment == .keep && good.options.isEmpty)
        let poor = try stage([mate,close])
        #expect(poor.assessment?.judgment == .adjust)
        #expect(poor.assessment?.basis.contains("守转攻") == true)
        let end = try #require(poor.suggested.last)
        #expect(abs(end.y-0.5) > 0.13)
        #expect(!poor.comparison.contains("米"))
        for uncertain in [try stage([mate,close],task:.unknown),try stage([mate,close],direction:.unknown),
                          try stage([mate,close],phase:.unknown),try stage([mate,close],reliable:false)] {
            #expect(uncertain.actual == poor.actual && uncertain.assessment?.judgment == .check)
            #expect(uncertain.options.isEmpty && !uncertain.canReview)
        }
    }

    @Test func skateAwayFromPressureAndDoNotBlockBeyondLaneEndpoints() throws {
        let focus = player(.focus,x:0.34,y:0.6,dx:0.08)
        let trailing = player(.opponent,x:0.32,y:0.6)
        let free = try stage([focus,trailing],task:.carry)
        #expect(free.assessment?.judgment == .keep)
        let pressure = try stage([focus,player(.opponent,x:0.405,y:0.60)],task:.carry)
        #expect(pressure.assessment?.judgment == .adjust)
        #expect(!pressure.suggested.isEmpty)
        let mate = player(.teammate,x:0.30,y:0.40)
        let behind = player(.opponent,x:0.29,y:0.38)
        let clear = try stage([focus,mate,behind])
        #expect(clear.assessment?.judgment == .keep)
        let visible = try stage([focus,mate,behind],reliable:false)
        #expect(visible.assessment?.basis.contains("没有站在") == true)
        #expect(visible.assessment?.judgment == .check && visible.suggested.isEmpty)
        let blocked = try stage([focus,mate,player(.opponent,x:0.352,y:0.50)],reliable:false)
        #expect(blocked.options.isEmpty && blocked.assessment?.basis.contains("连线") == true)
    }

    @Test func protectingTheShootingLaneDoesNotRequireOneExactSpot() throws {
        let threat = player(.puck,x:0.54,y:0.50)
        let good = try stage([player(.focus,x:0.38,y:0.50,dx:-0.08),threat],phase:.lost)
        #expect(good.assessment?.judgment == .keep && good.options.isEmpty)
        let exposed = try stage([player(.focus,x:0.38,y:0.75,dy:0.08),threat],phase:.lost)
        #expect(exposed.assessment?.judgment == .adjust)
        let end = try #require(exposed.suggested.last)
        #expect(end.y < 0.75)
        let none = try stage([player(.focus,x:0.38,y:0.75),player(.referee,x:0.44,y:0.42)],phase:.lost)
        #expect(none.assessment?.judgment == .check && none.suggested.isEmpty)
    }

    @Test func longClipsKeepAllRunsAndStateStopsAtBreaks() throws {
        var hero = player(.focus,ticks:200,x:0.25,y:0.56)
        for i in stride(from:20,to:200,by:20) { hero.samples[i].breakBefore = true }
        let stages = StageReview.analyze(play:RinkPlay(tokens:[hero]),start:0,end:20)
        #expect(stages.count == 10)
        var prefs = ReviewSettings().resolved(for:stages)
        prefs.possessions[1] = .gained
        #expect(prefs.effective()[2] == nil)
        let long = player(.focus,ticks:1200,x:0.35,y:0.42)
        let all = StageReview.analyze(play:RinkPlay(tokens:[long]),start:0,end:120)
        #expect(all.first?.start == 0 && all.last?.end == 120)
        #expect(all.allSatisfy { $0.end-$0.start <= 5.5 })
        #expect(zip(all,all.dropFirst()).allSatisfy { $0.end == $1.start })
    }

    @Test func turnoverAtRealSampleKeepsOtherDecisionsAndAllowsUndo() throws {
        let play = RinkPlay(tokens:[player(.focus,ticks:80,x:0.3,y:0.5)])
        func analyze(_ prefs: ReviewSettings?) -> StageReport {
            StageReport.prepare(play:play,start:0,end:8,number:"",timeline:IceTimeline(),settings:prefs,demo:true)
        }
        let old = analyze(nil)
        let longest = try #require(old.stages.max { $0.end-$0.start < $1.end-$1.start })
        var settings = old.settings
        settings.possessions[1] = .away
        let t = (longest.start+longest.end)/2 + 0.01
        let split = try #require(settings.marking(.gained,at:t,in:longest))
        let changed = analyze(split)
        #expect(changed.stages.count == old.stages.count + 1)
        let atTurn = try #require(changed.current(at:t))
        #expect(atTurn.start == split.splits?.first)
        #expect(changed.settings.effective()[atTurn.id] == .gained)
        #expect(changed.settings.effective()[1] == .away)
        var restored = changed.settings
        restored.splits = nil
        #expect(analyze(restored).settings.boundaries == old.settings.boundaries)
    }

    @Test func coachCanKeepGoodPlayButCannotInventMetresOrAnArrow() throws {
        let good = try stage([player(.focus,x:0.35,y:0.4,dy:-0.12),player(.teammate,x:0.3,y:0.5)])
        let text = #"{"stages":[{"id":1,"choice":-1,"reason":"接应角度打开了","comparison":"保留这个动作","cue":"先看队友"}]}"#
        let answer = try #require(StageCoach.parse(text,stages:[good]).first)
        #expect(good.select(answer.choice).suggested.isEmpty)
        for invalid in [text.replacingOccurrences(of:"-1",with:"0"),
                        text.replacingOccurrences(of:"保留这个动作",with:"向前滑 3.5 米")] {
            #expect(throws: LocalError.self) { try StageCoach.parse(invalid,stages:[good]) }
        }
    }

    @Test func unanchoredVideoCorrectsPanAndStopsAtTrackingGap() throws {
        var hero = player(.focus,x:0.3,y:0.5,dx:0.08)
        let camera = CameraMotion(samples:[IceZoneSample(time:0,zone:.unknown),
            IceZoneSample(time:0.5,zone:.unknown,cameraShift:CGPoint(x:0.04,y:0)),
            IceZoneSample(time:1,zone:.unknown,cameraShift:CGPoint(x:0.04,y:0))])
        func trail(_ t: Double) -> [CGPoint] {
            VideoSkateTrail.points(at:t,focus:hero,image:hero,camera:camera,stage:nil,project:{ _ in nil })
        }
        let points = trail(0.75)
        #expect(!points.isEmpty && points.allSatisfy { abs($0.x-0.36) < 1e-8 })
        hero.samples[6].breakBefore = true
        #expect(trail(0.55).isEmpty)
        #expect(trail(0.60).count == 1)
        #expect(trail(1.2).count == 1)
    }
}
