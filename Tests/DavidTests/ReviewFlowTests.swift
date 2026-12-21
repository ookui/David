import Foundation
import CoreGraphics
import Testing
@testable import David

@Suite("场上状态与技术清单")
struct ReviewFlowTests {
    @Test func gameStatesCarryForwardAndTransitionsLastOneStage() throws {
        var settings = ReviewSettings()
        settings.possessions = [1: .lost, 4: .gained]
        let states = settings.effective(count: 5)
        #expect(states[1] == .lost && states[2] == .away && states[3] == .away)
        #expect(states[4] == .gained && states[5] == .home)
        #expect(settings.inherited(2) && !settings.inherited(1))
        #expect(RinkPossession.lost.side == .away && RinkPossession.gained.side == .home)
        let old = try JSONDecoder().decode([RinkPossession].self, from: Data(#"["我方控球","对方控球","争抢中","x"]"#.utf8))
        #expect(old == [.home, .away, .loose, .unknown])
    }

    @Test func checklistDecodesOlderMomentsAndSummarisesJudgedPoints() throws {
        let older = try JSONDecoder().decode(Moment.self, from: Data(#"{"time":3,"topic":"滑行速度"}"#.utf8))
        #expect(older.topic == .posture && older.checks.isEmpty)
        var m = Moment(time: 2, topic: .defense)
        let points = m.checklist
        #expect(points.count == 5 && Set(points.map(\.id)).count == 5)
        m.checks[points[0].id] = .good
        m.checks[points[1].id] = .wrong
        m.checks[points[2].id] = .unclear
        #expect(m.checkSummary == "对 1 / 2 项")
        let copy = try JSONDecoder().decode(Moment.self, from: JSONEncoder().encode(m))
        #expect(copy == m)
        #expect(Topic.techniques.allSatisfy { $0.technique != nil })
        #expect(TechniqueFocus.allCases.allSatisfy { Topic(rawValue: $0.rawValue)?.kind == .technique })
    }

    @Test func stageAnswersMayExplainTheTargetPoint() throws {
        let stage = ReviewStage(id: 1, start: 0, end: 1, times: [0, 0.5, 1],
                                actual: [CGPoint(x: 0.4, y: 0.5), CGPoint(x: 0.42, y: 0.5), CGPoint(x: 0.44, y: 0.5)],
                                observation: "向右滑",
                                options: [RouteOption(path: [CGPoint(x: 0.4, y: 0.5), CGPoint(x: 0.4, y: 0.45), CGPoint(x: 0.4, y: 0.4)],
                                                      title: "向上拉开", reason: "给出传球线", comparison: "更靠边")])
        let reply = #"{"stages":[{"id":1,"choice":0,"reason":"中路有人","comparison":"实际贴得太近","target":"队友能直接把球传过来","cue":"先看球再拉开"}]}"#
        let verdict = try #require(StageCoach.parse(reply, stages: [stage]).first)
        #expect(verdict.target == "队友能直接把球传过来")
        let prompt = StageCoach.prompt(stages: [stage], play: RinkPlay(), number: "88", possession: .unknown,
                                       direction: .right, context: "", possessions: [1: .lost])
        #expect(prompt.contains("攻转守") && prompt.contains("前几步先回到冰球与本方球门之间"))
    }

    @Test @MainActor func askingWithoutAMomentAddsOne() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(fileURL: directory.appendingPathComponent("matches.json"))
        let movie = MovieSource(url: directory.appendingPathComponent("game.mov"), duration: 60, label: "整场")
        let clip = Highlight(sourceID: movie.id, start: 10, end: 30)
        let game = Match(number: "88", goal: Goal(topic: .support), movies: [movie], clips: [clip])
        store.archive.matches = [game]
        store.choose(game, clip: clip)
        store.ask(game, clip, time: 14)
        let saved = try #require(store.current?.clips.first)
        #expect(saved.moments.map(\.time) == [14] && saved.moments.first?.topic == .support)
        #expect(store.prompt?.moment == saved.moments.first?.id)
        store.ask(try #require(store.current), saved, time: 14.5)
        #expect(store.current?.clips.first?.moments.count == 1)
    }
}

@Suite("裁判识别与技术评判")
struct RefereeAndTechniqueTests {
    /// A 60×150 person crop: torso filled by `paint`, legs dark.
    private func person(_ paint: (CGContext, CGRect) -> Void) throws -> CGImage {
        let w = 60, h = 150
        let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4*w,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.85, green: 0.88, blue: 0.92, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // CoreGraphics origin is bottom-left: torso spans 30%–70% of the height from the bottom.
        let torso = CGRect(x: 10, y: 60, width: 40, height: 62)
        paint(context, torso)
        return try #require(context.makeImage())
    }

    @Test func stripedShirtIsARefereeButPlainJerseysAreNot() throws {
        let zebra = try person { c, torso in
            let stripe = torso.width / 8
            for i in 0..<8 {
                let shade: CGFloat = i % 2 == 0 ? 0.05 : 0.95
                c.setFillColor(CGColor(red: shade, green: shade, blue: shade, alpha: 1))
                c.fill(CGRect(x: torso.minX + CGFloat(i)*stripe, y: torso.minY, width: stripe, height: torso.height))
            }
        }
        #expect(RinkPlayerDetector.Observation.striped(zebra))
        #expect(RinkPlayerDetector.Observation(zebra, rect: CGRect(x: 0.4, y: 0.3, width: 0.05, height: 0.2), color: .white)?.role == .referee)
        let white = try person { c, torso in
            c.setFillColor(CGColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1)); c.fill(torso)
            // A dark number in the middle of the shirt.
            c.setFillColor(CGColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1))
            c.fill(CGRect(x: torso.midX - 8, y: torso.minY + 18, width: 6, height: 22))
            c.fill(CGRect(x: torso.midX + 3, y: torso.minY + 18, width: 6, height: 22))
        }
        #expect(!RinkPlayerDetector.Observation.striped(white))
        let red = try person { c, torso in
            c.setFillColor(CGColor(red: 0.85, green: 0.1, blue: 0.12, alpha: 1)); c.fill(torso)
        }
        #expect(!RinkPlayerDetector.Observation.striped(red))
    }

    @Test func techniqueVerdictKeepsKnownItemsAndMapsPoints() throws {
        let reply = """
        好的：{"summary":"滑行重心偏高","items":[
          {"item":"滑行姿态","rating":"需要改进","comment":"膝盖弯得不够","checks":[{"n":1,"result":"不对","reason":"腿几乎伸直"},{"n":9,"result":"对"}]},
          {"item":"飞行技术","rating":"到位","comment":"x"},
          {"item":"持杆姿态","rating":"基本到位","comment":"杆偶尔离冰","checks":[]}],
         "priority":"屈膝压低重心","drill":"压低姿势滑行 3 组","check":"看膝盖是否在脚尖上方"}
        """
        let result = try TechniqueCoach.parse(reply, model: "测试")
        #expect(result.items.map(\.item) == ["滑行姿态", "持杆姿态"])
        let knee = TechniqueFocus.posture.checkpoints[0].id
        #expect(result.items[0].checks == [knee: .wrong] && result.items[0].reasons[knee] == "腿几乎伸直")
        #expect(result.weakest?.item == "滑行姿态")
        var m = Moment(time: 1, topic: .posture)
        m.assessment = result
        #expect(m.result(knee) == .wrong && !m.corrected(knee))
        m.checks[knee] = .good
        #expect(m.result(knee) == .good && m.corrected(knee))
        let copy = try JSONDecoder().decode(Moment.self, from: JSONEncoder().encode(m))
        #expect(copy == m)
        #expect(throws: LocalError.self) { try TechniqueCoach.parse(#"{"summary":"","items":[],"priority":"","drill":"","check":""}"#, model: "x") }
    }
}

@Suite("冰场尺寸与方位")
struct RinkGeometryTests {
    @Test func boardFollowsTheIIHFRink() {
        let g = RinkGeometry.self
        #expect(g.aspect == 2)
        #expect(abs(g.metres(g.goalLine, 0) - 4) < 1e-9)
        #expect(abs(g.metres(g.blueLine, 0) - 22.86) < 1e-9)
        #expect(abs(g.metres(1 - 2 * g.blueLine, 0) - 14.28) < 1e-6)
        #expect(abs(g.metres(0, g.circleRadius) - 4.5) < 1e-9)
    }

    @Test func goalLineFollowsTheBlueLineSlantInAnObliqueView() throws {
        // Goal mouth at mid depth; blue line leans to the left nearer the camera.
        let sample = IceZoneSample(time: 0, zone: .left, goal: CGPoint(x: 0.30, y: 0.50),
                                   blue: IceBlueLine(slope: -0.6, intercept: 1.0))
        let map = IceMap(sample: sample, depth: CGRect(x: 0, y: 0.4, width: 1, height: 0.4))
        // Near the camera the goal line has moved left with the slant, so a skater
        // straight below the goal mouth is already in front of the goal line.
        let near = try #require(map.project(CGPoint(x: 0.30, y: 0.80)))
        #expect(near.x > RinkGeometry.goalLine)
        let behind = try #require(map.project(CGPoint(x: 0.08, y: 0.80)))
        #expect(behind.x < RinkGeometry.goalLine)
    }

    @Test func positionsAreNamedFromOurAttack() {
        let hero = RinkToken(role: .focus)
        var token = hero
        for i in 0..<13 {
            token.insert(RinkSample(time: Double(i) * 0.1, point: CGPoint(x: 0.2 + 0.014 * Double(i), y: 0.3), knownNumber: true))
        }
        let right = StageReview.analyze(play: RinkPlay(tokens: [token]), start: 0, end: 1.2, direction: .right).first
        #expect(right?.observation.hasPrefix("在本方防区左路向前") == true)
        let left = StageReview.analyze(play: RinkPlay(tokens: [token]), start: 0, end: 1.2, direction: .left).first
        #expect(left?.observation.hasPrefix("在进攻区右路回撤") == true)
        let unknown = StageReview.analyze(play: RinkPlay(tokens: [token]), start: 0, end: 1.2).first
        #expect(unknown?.observation.contains("白板左端区") == true)
        #expect(unknown?.observation.contains("左路") == false)
    }
}

@Suite("框选贴合球员")
struct SeedSnapTests {
    @Test func looseBoxSnapsToThePersonInsideIt() {
        // A loose box over the boards and one skater; another skater outside.
        let drawn = CGRect(x: 0.42, y: 0.45, width: 0.055, height: 0.19)
        let skater = CGRect(x: 0.435, y: 0.53, width: 0.02, height: 0.09)
        let other = CGRect(x: 0.60, y: 0.55, width: 0.02, height: 0.09)
        #expect(ShiftDetector.bestPerson(for: drawn, tap: false, among: [other, skater]) == skater)
        // Nobody mostly inside the box: keep the drawing.
        #expect(ShiftDetector.bestPerson(for: drawn, tap: false, among: [other]) == nil)
        // A click picks the person under the pointer.
        let click = CGRect(x: 0.44, y: 0.55, width: 0.01, height: 0.02)
        #expect(ShiftDetector.bestPerson(for: click, tap: true, among: [other, skater]) == skater)
    }

    @Test func ofTwoPeopleInsideTheOneNearTheCentreWins() {
        let drawn = CGRect(x: 0.40, y: 0.40, width: 0.12, height: 0.25)
        let centred = CGRect(x: 0.45, y: 0.47, width: 0.025, height: 0.11)
        let edge = CGRect(x: 0.405, y: 0.41, width: 0.025, height: 0.11)
        #expect(ShiftDetector.bestPerson(for: drawn, tap: false, among: [edge, centred]) == centred)
    }
}

@Suite("跟踪校正、号码牌与路线对比")
struct TrackingCorrectionTests {
    @Test func onlyAnUnambiguousDetectionCorrectsTheTracker() {
        let tracked = CGRect(x: 0.40, y: 0.50, width: 0.02, height: 0.08)
        let person = CGRect(x: 0.402, y: 0.505, width: 0.022, height: 0.09)
        #expect(ShiftDetector.match(tracked, among: [person]) == person)
        // Two players overlapping the box: crossing, keep the tracker.
        let other = CGRect(x: 0.405, y: 0.50, width: 0.022, height: 0.088)
        #expect(ShiftDetector.match(tracked, among: [person, other]) == nil)
        // A skater far away or of a different size is not a match.
        #expect(ShiftDetector.match(tracked, among: [CGRect(x: 0.5, y: 0.5, width: 0.02, height: 0.08)]) == nil)
        #expect(ShiftDetector.match(tracked, among: [CGRect(x: 0.39, y: 0.42, width: 0.05, height: 0.2)]) == nil)
    }

    @Test func smoothingRemovesJitterButKeepsConfirmedBoxesAndBreaks() {
        var boxes = (0..<12).map { i -> PlayerBox in
            let jitter = i % 2 == 0 ? 0.004 : -0.004
            let h = i % 3 == 0 ? 0.07 : 0.09
            return PlayerBox(time: Double(i) / 12, rect: CGRect(x: 0.3 + Double(i) * 0.003 + jitter, y: 0.6 - h, width: h / 4, height: h), confidence: 0.8)
        }
        boxes[8].breakBefore = true
        let smoothed = ShiftDetector.smooth(boxes, fixed: [boxes[4].time])
        #expect(smoothed[4] == boxes[4])
        #expect(smoothed[8].breakBefore == true)
        let raw = (1..<7).map { abs(boxes[$0].rect.midX - boxes[$0-1].rect.midX - 0.003) }.reduce(0, +)
        let calm = (1..<7).map { abs(smoothed[$0].rect.midX - smoothed[$0-1].rect.midX - 0.003) }.reduce(0, +)
        #expect(calm < raw * 0.6)
        #expect(Set(smoothed[1...3].map { ($0.rect.height * 1000).rounded() }).count == 1)
    }

    @Test func numberTagFloatsAboveTheHelmetWithALeaderLine() {
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let tag = CGSize(width: 44, height: 32)
        let high = VideoCutInstruction.tagPlacement(head: CGPoint(x: 600, y: 400), player: 70, tag: tag, bounds: bounds)
        #expect(high.origin.y >= 400 + 32)
        let line = try? #require(high.line)
        #expect(line?.x == 600 && line!.lowerBound > 400 && line!.upperBound > high.origin.y)
        // At the top of the frame the tag stays inside and drops the line.
        let top = VideoCutInstruction.tagPlacement(head: CGPoint(x: 1270, y: 712), player: 70, tag: tag, bounds: bounds)
        #expect(top.origin.y + tag.height <= 720 && top.origin.x + tag.width <= 1280)
        #expect(top.line == nil)
    }

    @Test func comparisonExplainsTheDecisionWithoutInventingDistances() throws {
        var hero = RinkToken(role: .focus)
        hero.samples = (0...40).map { RinkSample(time: Double($0) / 10, point: CGPoint(x: 0.42 + Double($0) * 0.003, y: 0.62), detected: true) }
        var rival = RinkToken(role: .opponent)
        rival.samples = (0...40).map { RinkSample(time: Double($0) / 10, point: CGPoint(x: 0.47, y: 0.58), detected: true) }
        let stages = StageReview.analyze(play: RinkPlay(tokens: [rival, hero]), start:0,end:4,
                                         possession:.gained,direction:.right,tasks:[1:.carry])
        let stage = try #require(stages.first)
        let assessment = try #require(stage.assessment)
        #expect(assessment.basis.contains("守转攻"))
        #expect(assessment.judgment == .keep || assessment.judgment == .adjust)
        #expect(!assessment.cue.isEmpty)
        #expect(![stage.observation,assessment.basis,assessment.cue,stage.comparison,stage.reason].joined().contains("米"))
    }

    @Test func fragmentsShorterThanASecondAreNotStages() {
        var hero = RinkToken(role: .focus)
        hero.samples = (0...60).map { RinkSample(time: Double($0) / 10, point: CGPoint(x: 0.3 + Double($0) * 0.002, y: 0.6), detected: true) }
        hero.samples[25].breakBefore = true
        hero.samples[32].breakBefore = true
        let stages = StageReview.analyze(play: RinkPlay(tokens: [hero]), start: 0, end: 6)
        #expect(stages.allSatisfy { $0.end - $0.start >= StageReview.minimumStage })
        #expect(!stages.contains { $0.start >= 2.5 && $0.end <= 3.2 })
    }
}
