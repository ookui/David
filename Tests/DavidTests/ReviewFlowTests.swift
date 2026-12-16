import Foundation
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
