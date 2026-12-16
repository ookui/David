import Foundation
import Testing
@testable import David

@Suite("同步白板、录像与战术建议")
struct SyncBoardTests {
    private let boxes = [
        PlayerBox(time:1,rect:CGRect(x:0.31,y:0.43,width:0.03,height:0.10),numberSeen:true),
        PlayerBox(time:1.08,rect:CGRect(x:0.32,y:0.43,width:0.03,height:0.10)),
        PlayerBox(time:1.16,rect:CGRect(x:0.35,y:0.43,width:0.03,height:0.10),breakBefore:true)
    ]

    private func scene() -> RinkBoard {
        var defense = RinkToken(role:.unknown)
        defense.insert(RinkSample(time:1,point:CGPoint(x:0.45,y:0.6)))
        defense.insert(RinkSample(time:1.25,point:CGPoint(x:0.49,y:0.58)))
        return RinkBoard(detected:DetectedPlayers(start:0,end:2,color:.blue,focus:boxes,tokens:[defense]))
    }

    @Test func followSkatesAndTeamsInCameraCoordinates() throws {
        let board = scene()
        let play = board.synchronizedPlay(boxes:boxes,start:0,end:2,color:.blue,imageSpace:true)
        #expect(play.tokens.count == 2)
        let focus = try #require(play.tokens.first(where:{ $0.id == RinkToken.hero }))
        let feet = try #require(ReviewTrack(boxes:boxes).foot(at:1.04))
        let sample = try #require(focus.position(at:1.04,proposed:false)?.point)
        #expect(abs(feet.x-sample.x) < 0.00001 && abs(feet.y-sample.y) < 0.00001)
        #expect(focus.trail(at:1.16,proposed:false).count == 1)
        let defense = try #require(play.tokens.first(where:{ $0.role == .unknown }))
        let moved = try #require(defense.position(at:1.125,proposed:false)?.point)
        #expect(abs(moved.x - 0.47) < 0.0001)
        #expect(defense.position(at:1.125,proposed:false,causal:true)?.point?.x == 0.45)
        #expect(defense.position(at:1.5,proposed:false) == nil)
        #expect(board.synchronizedPlay(boxes:boxes,start:0,end:2,color:.red,imageSpace:true).tokens.count == 1)
        #expect(board.synchronizedPlay(boxes:boxes,start:0,end:2,color:.blue,imageSpace:false).tokens.isEmpty)
    }

    @Test func manualCorrectionsSurviveWithoutDuplicatingSkaters() throws {
        var board = scene()
        var token = try #require(board.detected?.tokens.first)
        token.role = .opponent
        var edits = RinkPlay()
        edits.put(token,sample:RinkSample(time:1.08,point:CGPoint(x:0.55,y:0.57)))
        edits.put(token,sample:RinkSample(time:1.21,point:nil))
        board.imageEdits = edits
        let copy = try JSONDecoder().decode(RinkBoard.self,from:JSONEncoder().encode(board))
        let play = copy.synchronizedPlay(boxes:boxes,start:0,end:2,color:.blue,imageSpace:true)
        #expect(play.tokens.count == 2 && copy.actual.tokens.isEmpty)
        let corrected = try #require(play.tokens.first(where:{ $0.id == token.id }))
        #expect(corrected.role == .opponent)
        #expect(corrected.position(at:1.08,proposed:false)?.point?.x == 0.55)
        #expect(corrected.position(at:1.25,proposed:false) == nil)
        #expect(copy.detected?.tokens.first?.samples.count == 2)
        #expect(copy.detected?.tokens.first?.role == .unknown)
    }

    @Test func cameraBoardAndVideoUseSameInverseForUserEdits() throws {
        let play = scene().synchronizedPlay(boxes:boxes,start:0,end:2,color:.blue,imageSpace:true)
        let destination = CGPoint(x:0.80,y:0.74)
        let rect = play.viewport(also:[destination])
        let layout = IceLayout(CGSize(width:455,height:370),.full,viewport:rect)
        for p in play.tokens.flatMap({$0.samples.compactMap(\.point)}) + [destination] {
            let onScreen = layout.display(p)
            #expect(layout.frame.contains(onScreen))
            let original = try #require(layout.ice(onScreen))
            #expect(hypot(original.x-p.x,original.y-p.y) < 0.00001)
        }
    }

    @Test func arrowBackProjectionUsesTheOriginalCameraCalibration() throws {
        let image = [CGPoint(x:0.15,y:0.32),CGPoint(x:0.8,y:0.32),CGPoint(x:1,y:0.81),CGPoint(x:0,y:0.81)]
        let ice = [CGPoint.zero,CGPoint(x:1,y:0),CGPoint(x:1,y:1),CGPoint(x:0,y:1)]
        let calibration = RinkRegistration(time:0,image:image,ice:ice,fixed:true)
        var board = scene()
        board.calibrations = [calibration]
        let play = board.synchronizedPlay(boxes:boxes,start:0,end:2,color:.blue,imageSpace:false)
        #expect(play.tokens.count == 2)
        let hero = try #require(play.tokens.first(where:{ $0.id == RinkToken.hero }))
        let origin = try #require(hero.position(at:1,proposed:false)?.point)
        let end = try #require(calibration.transform?.project(CGPoint(x:0.61,y:0.57)))
        let advice = TacticalAdvice(time:1,space:.rink,registrationID:calibration.id,origin:origin,end:end,
                                    pass:true,label:"横传",reply:"观察队友")
        board.advice = [advice]
        let projected = try #require(board.videoAdvice.first)
        #expect(abs(projected.origin.x-0.325) < 0.0001 && abs(projected.origin.y-0.53) < 0.0001)
        #expect(abs(projected.end.x-0.61) < 0.0001 && abs(projected.end.y-0.57) < 0.0001)
        #expect(advice.active(at:1.02) && !advice.active(at:1.25))
        board.calibrations[0].id = UUID()
        #expect(board.videoAdvice.isEmpty && board.advice?.count == 1)
    }

    @Test func noInterpolatedHeroAcrossLowConfidenceOrAJump() throws {
        var low = boxes[0]
        low.time = 1.04
        low.confidence = 0.2
        var jump = boxes[1]
        jump.time = 1.16
        jump.rect.origin.x += 0.35
        let points = [boxes[0],low,boxes[1],jump]
        let play = RinkBoard().synchronizedPlay(boxes:points,start:0,end:2,color:.blue,imageSpace:true)
        let hero = try #require(play.tokens.first)
        for time in [1.04,1.12] {
            #expect(ReviewTrack(boxes:points).foot(at:time) == nil)
            #expect(hero.position(at:time,proposed:false) == nil)
        }
        #expect(hero.trail(at:1.16,proposed:false).count == 1)
    }

    @MainActor @Test func sourceCutInheritsSelectedTrackEvenFromAnotherClip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let store = LibraryStore(fileURL:directory.appendingPathComponent("matches.json"))
        let movie = MovieSource(url:directory.appendingPathComponent("game.mov"),duration:30,label:"比赛")
        let one = Highlight(sourceID:movie.id,start:0,end:8,boxes:boxes)
        let two = Highlight(sourceID:movie.id,start:15,end:28)
        let game = Match(number:"88",movies:[movie],clips:[one,two])
        store.archive.matches = [game]
        store.choose(game,clip:two)
        let saved = store.capture(game,movie,at:1.08,margin:1)
        #expect(saved.boxes == boxes)
        #expect(TechniqueSubject(boxes:saved.boxes,manual:nil).firstAnchor(in:0...2) == 1)
    }

    @Test func gapHintCannotBecomeARealPositionOrAdvice() throws {
        let a = PlayerBox(time:8.1367,rect:CGRect(x:0.435,y:0.530,width:0.016,height:0.065))
        var b = PlayerBox(time:8.6533,rect:CGRect(x:0.439,y:0.525,width:0.016,height:0.082),breakBefore:true)
        let t = 8.178
        let board = RinkBoard()
        func scene(_ destination: PlayerBox) -> RinkPlay {
            board.synchronizedPlay(boxes:[a,destination],start:0,end:16,color:.blue,imageSpace:true)
        }
        let play = scene(b)
        let token = try #require(play.tokens.first)
        #expect(ReviewTrack(boxes:[a,b]).foot(at:t) == nil)
        #expect(token.position(at:t,proposed:false) == nil)
        #expect(token.position(at:t,proposed:false,causal:true) == nil)
        #expect(token.lastKnownDuringGap(at:t) == CGPoint(x:a.rect.midX,y:a.rect.maxY))
        #expect(token.trail(at:t,proposed:false).isEmpty)
        #expect(play.snapshot(at:t).tokens.isEmpty)
        #expect(token.lastKnownDuringGap(at:b.time) == nil)
        #expect(token.trail(at:b.time,proposed:false).count == 1)
        b.rect.origin.x += 0.3
        #expect(scene(b).tokens.first?.lastKnownDuringGap(at:t) == nil)
        b.rect = a.rect
        b.time = 10
        #expect(scene(b).tokens.first?.lastKnownDuringGap(at:t) == nil)
    }

    @Test func calibratingOneFrameInsideAGapDoesNotRestoreTheOldPosition() {
        let corners = [CGPoint.zero, CGPoint(x:1,y:0), CGPoint(x:1,y:1), CGPoint(x:0,y:1)]
        let t = 1.12
        var board = scene()
        board.calibrations = [RinkRegistration(time:t,image:corners,ice:corners,fixed:false)]
        let play = board.synchronizedPlay(boxes:boxes,start:0,end:2,color:.blue,imageSpace:false)
        #expect(ReviewTrack(boxes:boxes).foot(at:t) == nil)
        #expect(play.tokens.contains { $0.role == .unknown })
        #expect(!play.snapshot(at:t).tokens.contains { $0.role == .focus })
    }

    @Test func whiteboardScaleIsIndependentOfAnnotationsAndRecommendations() {
        var board = scene()
        let original = board.cameraViewport(boxes:boxes,start:0,end:2,color:.blue)
        var manual = RinkPlay()
        manual.put(RinkToken(role:.opponent),sample:RinkSample(time:1,point:CGPoint(x:0.97,y:0.92)))
        board.imageEdits = manual
        board.plans.append(RinkPlan(name:"向前",time:1,play:manual,imageSpace:true))
        board.advice = [TacticalAdvice(time:1,space:.image,registrationID:nil,origin:CGPoint(x:0.31,y:0.44),
                                        end:CGPoint(x:0.02,y:0.09),pass:false,label:"接应",reply:"左侧接应")]
        #expect(board.cameraViewport(boxes:boxes,start:0,end:2,color:.blue) == original)
    }

    @Test func oldBoardDecodesWithoutAutoTrackingOrAdvice() throws {
        let old = #"{"actual":{"tokens":[],"arrows":[]},"calibrations":[],"plans":[]}"#
        let board = try JSONDecoder().decode(RinkBoard.self,from:Data(old.utf8))
        #expect(board.advice == nil && board.detected == nil && board.imageEdits == nil)
    }
}
