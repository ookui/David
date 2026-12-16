import Foundation
import Testing
@testable import David

@Suite("分阶段 AI 滑行路线")
struct StageCoachTests {
    private let origin = CGPoint(x: 0.18, y: 0.4)
    private let first = #"{"id":1,"choice":1,"reason":"中路有人封堵","comparison":"实际向前直滑，若队友持球，先横移更容易接应。","cue":" 先看中路，再横移。 "}"#
    private let second = #"{"id":2,"choice":0,"reason":"队友已拉开","comparison":"延续现有滑行方向，注意身后。","cue":"抬头看队友。"}"#

    private func stage(_ id: Int, options: [RouteOption]? = nil) -> ReviewStage {
        let t = Double(id)
        let paths = [
            RouteOption(path: [origin, CGPoint(x: 0.24, y: 0.45)], title: "向前接应", reason: "", comparison: ""),
            RouteOption(path: [origin, CGPoint(x: 0.19, y: 0.61)], title: "横向拉开", reason: "", comparison: "")
        ]
        return ReviewStage(id: id, start: t, end: t + 1, times: [t, t + 1],
                           actual: [origin, CGPoint(x: 0.23, y: 0.42)], observation: "", options: options ?? paths)
    }

    @Test func onlyAnonymousStartingPositionsAndDistinctAlternatives() {
        var other = RinkToken(role: .opponent)
        other.samples = [
            RinkSample(time: 0.8, point: CGPoint(x: 0.31, y: 0.41), detected: true),
            RinkSample(time: 0.95, point: CGPoint(x: 0.27, y: 0.42), detected: true),
            RinkSample(time: 1.10, point: CGPoint(x: 0.85, y: 0.57), detected: true)
        ]
        var missing = RinkToken(role: .teammate)
        missing.samples = [RinkSample(time: 0.1, point: CGPoint(x: 0.11, y: 0.29), detected: true)]
        let play = RinkPlay(tokens: [other, missing])
        let prompt = StageCoach.prompt(stages: [stage(1), stage(2, options: [])], play: play, number: "88",
                                       possession: .unknown, direction: .left, context: "左侧冰区")
        #expect(prompt.contains("左侧冰区"))
        #expect(prompt.contains("向左进攻"))
        #expect(prompt.contains("队友未定位"))
        #expect(prompt.contains("冰球未定位"))
        #expect(prompt.contains("对手 (31.0,41.0) → (27.0,42.0)"))
        #expect(!prompt.contains("85.0") && !prompt.contains("11.0"))
        #expect(!prompt.contains("88") && !prompt.contains(other.id.uuidString))
        #expect(prompt.contains("候选 0") && prompt.contains("候选 1"))
        #expect(prompt.contains("(19.0,61.0)") && prompt.contains("(23.0,42.0)"))
        #expect(!prompt.contains("阶段 id 2"))
    }

    @Test func possessionOverrideOnlyAffectsTheMarkedStage() {
        let prompt = StageCoach.prompt(stages: [stage(1), stage(2)], play: RinkPlay(), number: "88",
                                       possession: .away, direction: .unknown, context: "估计位置",
                                       possessions: [1: .home])
        let lines = prompt.split(separator: "\n").filter { $0.hasPrefix("阶段 id") }
        #expect(lines.count == 2)
        #expect(lines.first?.contains("我方控球") == true)
        #expect(lines.last?.contains("对方控球") == true)
    }

    @Test func repliesAreOrderedByTheOriginalStagesAndCoordinatesStayLocal() throws {
        let reply = "整理如下\n" + #"{"stages":["# + second + "," + first + "]}"
        let stages = [stage(1), stage(2)]
        let results = try StageCoach.parse(reply, stages: stages)
        #expect(results.map(\.id) == [1, 2])
        #expect(results.map(\.choice) == [1, 0])
        #expect(results.first?.cue == "先看中路，再横移。")
        let selected = stages[0].select(try #require(results.first).choice)
        #expect(selected.actual == stages[0].actual)
        #expect(selected.suggested == stages[0].options[1].path)
        let data = try JSONEncoder().encode(results)
        #expect(try JSONDecoder().decode([StageVerdict].self, from: data) == results)
    }

    @Test func malformedChoicesOnlySuppressTheirOwnStages() throws {
        let stages = [stage(1), stage(2)]
        for broken in ["null", first + "," + first, #"{"id":99,"choice":1}"#,
                       first.replacingOccurrences(of: #""choice":1"#, with: #""choice":true"#),
                       first.replacingOccurrences(of: #""choice":1"#, with: #""choice":-1"#),
                       first.replacingOccurrences(of: #""choice":1"#, with: #""choice":2"#),
                       first.replacingOccurrences(of: #""choice":1"#, with: #""choice":"0""#),
                       first.replacingOccurrences(of: "中路有人封堵", with: "选路依据"),
                       first.replacingOccurrences(of: "中路有人封堵", with: " ")] {
            let body = #"{"stages":["# + broken + "," + second + "]}"
            let verdicts = try StageCoach.parse(body, stages: stages)
            #expect(verdicts.map(\.id) == [2])
        }
    }

    @Test func noInventedRoutesForMissingOrInvalidCandidates() {
        let raw = #"{"stages":["# + first + "]}"
        for path in [[origin], [origin, CGPoint.zero], [CGPoint(x: 0.2, y: 0.3), origin]] {
            let invalid = RouteOption(path: path, title: "无效路线", reason: "", comparison: "")
            let bad = stage(1, options: [invalid, invalid])
            #expect(throws: LocalError.self) { try StageCoach.parse(raw, stages: [bad]) }
        }
        for answer in ["{}", "没有建议", raw + raw, #"{"stages":[]}"#] {
            #expect(throws: LocalError.self) { try StageCoach.parse(answer, stages: [stage(1)]) }
        }
        #expect(throws: LocalError.self) { try StageCoach.parse(raw, stages: [stage(1, options: [])]) }
    }
}
