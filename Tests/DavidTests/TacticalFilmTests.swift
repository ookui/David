import Foundation
import Testing
@testable import David

@Suite("按回合生成录像路线")
struct TacticalFilmTests {
    private func player(_ n: Int = 600) -> RinkToken {
        var hero = RinkToken(role:.focus)
        for i in 0...n {
            if i%50 == 19 { continue }
            hero.samples.append(RinkSample(time:Double(i)/10,point:CGPoint(x:0.35+sin(Double(i)/20)*0.1,y:0.60),
                                           detected:true,breakBefore:i%50 == 20))
        }
        return hero
    }
    private let answer = """
    {"phases":[{"begin":1,"state":"守转攻","title":"转身接应","summary":"转身后给队友留出传球角度。",
    "actions":[{"frame":2,"label":"无球接应","reason":"和队友错开","cue":"看防守人的杆","route":[[43,62],[47,61]]},
    {"frame":4,"label":"接球","reason":"先转肩","cue":"给队友看杆面","route":[[50,70]]}]},
    {"begin":9,"state":"防守","title":"回防","summary":"保护中路。",
    "actions":[{"frame":10,"label":"保护门前","reason":"对手向内切","cue":"收住中路","route":[[27,63]]}]}]}
    """
    @Test func turnsAndMissingFramesAreNotChangesOfPossession() throws {
        let hero = player()
        let windows = FilmBatch.windows(hero.samples,start:0,end:60,cuts:[])
        #expect(windows.count == 2 && windows.allSatisfy { $0.times.count <= 14 })
        #expect(windows.first?.start == 0 && windows.last?.end == 60)
        #expect(windows[0].times.last! < windows[1].times.first!)
        let split = FilmBatch.windows(hero.samples,start:0,end:60,cuts:[12.0])
        #expect(split.contains { $0.start == 12 })
        let report = StageReport.prepare(play:RinkPlay(tokens:[hero]),start:0,end:60,number:"",timeline:IceTimeline(),settings:nil,demo:false)
        #expect(report.stages.count == 2)
        #expect(report.stages.first?.breaks.contains(2.0) == true)
        #expect(report.stages.allSatisfy { $0.options.isEmpty && $0.actions.isEmpty })
    }
    @Test func cameraWithoutLandmarksStillGetsActionArrowsAndSurvivesReopen() throws {
        let hero = player(300)
        let timeline = IceTimeline()
        let play = timeline.project(RinkPlay(tokens:[hero]))
        func report(_ prefs:ReviewSettings?) -> StageReport {
            StageReport.prepare(play:play,start:0,end:30,number:"12",timeline:timeline,settings:prefs,demo:false,rawFocus:hero)
        }
        let initial = report(ReviewSettings(direction:.right))
        let batch = try #require(initial.batches.first)
        let request = batch.prompt(focus:hero,play:play,timeline:timeline,direction:.right)
        #expect(request.contains("接球转身") && request.contains("route") && !request.contains("12 号"))
        let phases = try batch.parse(answer,focus:hero,timeline:timeline)
        #expect(phases.count == 2 && phases[0].actions.count == 2)
        #expect(phases[0].state == .gained && phases[1].state == .away)
        let decision = phases[0].actions[0]
        #expect(decision.time == batch.times[1])
        #expect(decision.video.first == hero.position(at:decision.time,proposed:false)?.point)
        #expect(decision.video.count == 3 && decision.ice.isEmpty)
        var settings = initial.settings
        settings.film = TacticalFilm(key:initial.key,model:"fixture",phases:phases)
        let restored = report(try JSONDecoder().decode(ReviewSettings.self,from:JSONEncoder().encode(settings)))
        #expect(restored.stages.count == 2 && restored.current(at:decision.time)?.action(at:decision.time) == decision)
        #expect(restored.current(at:phases[1].start)?.title == "回防")
        #expect(restored.stages[0].actual == initial.stages[0].actual.prefix(restored.stages[0].actual.count).map{$0})
        let edited = StageReport.prepare(play:RinkPlay(tokens:[player(299)]),start:0,end:30,number:"12",timeline:timeline,settings:settings,demo:false)
        #expect(edited.settings.film == nil)
    }
    @Test func replaceInvalidAnchorsBeforeSendingAnyFrames() throws {
        var hero = player(240)
        let boards = [IceZoneSample(time:0,zone:.left,confidence:0.4,boards:[0.45,0.45]),
                      IceZoneSample(time:24,zone:.left,confidence:0.4,boards:[0.45,0.45])]
        let timeline = IceTimeline(board:RinkBoard(coverage:IceCoverage(start:0,end:24,samples:boards)))
        for i in hero.samples.indices where hero.samples[i].time >= 5 && hero.samples[i].time <= 8 {
            hero.samples[i].point?.y = 0.26
        }
        let play = timeline.project(RinkPlay(tokens:[hero]))
        let report = StageReport.prepare(play:play,start:0,end:24,number:"",timeline:timeline,settings:nil,demo:false,rawFocus:hero)
        #expect(report.batches.count == 1)
        let batch = try #require(report.batches.first)
        #expect(!batch.times.contains { (5.0...8.0).contains($0) })
    }

    @Test func rejectBadFramesAndOffIceWaypoints() throws {
        let hero = player(300)
        let batch = try #require(FilmBatch.windows(hero.samples,start:0,end:30,cuts:[]).first)
        for bad in [answer.replacingOccurrences(of:"\"frame\":2", with:"\"frame\":99"),
                    answer.replacingOccurrences(of:"看防守人的杆",with:"向前滑3米")] {
            #expect(throws:LocalError.self) { try batch.parse(bad,focus:hero,timeline:IceTimeline()) }
        }
        let frame = IceMap(sample:IceZoneSample(time:0,zone:.unknown,boards:[0.40,0.40]))
        let start = CGPoint(x:0.3,y:0.6)
        #expect(FilmBatch.validated([[40,20]],from:start,map:frame).isEmpty)
        #expect(FilmBatch.validated([[130,55]],from:start,map:frame).isEmpty)
        #expect(FilmBatch.validated([[35,55]],from:start,map:frame).count == 2)
    }
    @Test func decoderBoundaryDoesNotSplitAnAttackButRespectsTurnoversAndManualMarks() {
        func phase(_ t:Double,_ state:RinkPossession) -> FilmPhase {
            FilmPhase(start:t,end:t+25,state:state,title:"接应",summary:"观察防守人",actions:[])
        }
        let a = phase(0,.gained), b = phase(25,.home)
        #expect(TacticalFilm.joined([[a],[b]],marks:[]).count == 1)
        #expect(TacticalFilm.joined([[a],[b]],marks:[25]).count == 2)
        #expect(TacticalFilm.joined([[a],[phase(25,.lost)]],marks:[]).count == 2)
    }

    @Test func decisionDoesNotReuseTechnicalNotesAtSameTime() {
        let movement = Moment(time:5,topic:.coordination)
        let decision = Moment(time:5,topic:.support)
        var clip = Highlight(sourceID:UUID(),start:0,end:10,moments:[movement,decision])
        clip.notes = [AnalysisNote(time:5,module:"技术评判",model:"fixture",question:"",reply:"",moment:movement.id),
                      AnalysisNote(time:5,module:"战术",model:"fixture",question:"",reply:"",moment:decision.id)]
        #expect(clip.moment(near:5,technique:false)?.id == decision.id)
        #expect(clip.moment(near:5,technique:true)?.id == movement.id)
        #expect(clip.tacticalNotes.map(\.moment) == [decision.id])
    }
}
