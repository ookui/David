import Foundation

enum TechniqueRating: String, Codable, CaseIterable {
    case good = "到位", fair = "基本到位", work = "需要改进", unclear = "看不清"
}

/// The model's verdict on one technique item seen in the frames.
struct TechniqueVerdict: Codable, Equatable, Identifiable {
    var item: String
    var rating: TechniqueRating
    var comment: String
    var checks: [String: CheckResult] = [:]
    var reasons: [String: String] = [:]
    /// Resolved locally from frame indices. An AI response cannot choose
    /// arbitrary footage times or point into the comparison lane.
    var evidence: [Double]? = nil
    var cue: String? = nil
    var id: String { item }
    var focus: TechniqueFocus? { TechniqueFocus(rawValue: item) }
}

/// A whole-movement assessment kept on a moment: overall verdict, each visible
/// item, and one thing to practise. People can still correct single points.
struct TechniqueAssessment: Codable, Equatable {
    var date = Date()
    var model: String
    var summary: String
    var items: [TechniqueVerdict]
    var priority: String
    var drill: String
    var check: String
    var weakest: TechniqueVerdict? {
        items.first { $0.rating == .work } ?? items.first { $0.rating == .fair }
    }
    var text: String {
        var lines = [summary]
        for item in items {
            lines.append("\(item.focus?.title ?? item.item) · \(item.rating.rawValue)  \(item.comment)")
            if let cue = item.cue, !cue.isEmpty { lines.append(cue) }
            if let times = item.evidence, !times.isEmpty {
                lines.append("回看 " + times.map(TechniqueMath.clock).joined(separator:"、"))
            }
        }
        lines.append("动作重点  " + priority)
        lines.append("练习  " + drill)
        lines.append("下次复看  " + check)
        return lines.joined(separator: "\n")
    }
}

enum TechniqueCoach {
    static func prompt(frames: [String], reference: Bool) -> String {
        let items = TechniqueFocus.allCases.map { focus in
            let points = focus.checkpoints.enumerated().map { "  \($0.offset + 1). \($0.element.text)（\($0.element.look)）" }
            return "【\(focus.rawValue)】\(focus.question)\n" + points.joined(separator: "\n")
        }.joined(separator: "\n")
        return """
        你是青少年冰球个人技术教练。只评本人动作。禁止讨论队形、战术跑位、接应选择、攻守转换、推荐路线或目标点。
        下方为同一段动作按时间抽取的局部画面，间隔不等。身体框为百分比坐标 [左,上,右,下]，左上角为原点，供辨认目标。每张裁切都跟随身体，不能从画面位移推断滑行路线或速度。\(reference ? "对照只用来比较同阶段动作，不能给对照者评分，不能把对照的动作当成本人证据。" : "")
        \(frames.joined(separator: "\n"))
        必须分别回答三项。滑行姿态看支撑腿、蹬伸和收腿。身体协调看换脚时髋部相对冰刀的位置、头肩起伏和手脚节奏。控球技术看连续运拨、正反手换面和护球。看不到冰球与杆刃的相对变化时把控球技术标为看不清，持杆不证明持球。其他动作只在清晰出现时补充。
        逐项说明动作是否合适、对比哪些画面得出结论、应该保留或怎样改。不得由单帧猜测身体疲劳、受伤、肌力、视线或关节角度。动作阶段不同要区分，不能要求每一步都完全伸直。球员交叠、部位被挡或视角无法区分时说明具体缺口，标为看不清，不给分、不猜动作。所有判断仅限本人。
        \(items)
        只返回一个 JSON 对象，格式为
        {"summary":"一句动作总评","items":[{"item":"滑行姿态","rating":"到位|基本到位|需要改进|看不清","frames":[1,3],"comment":"哪些身体部位如何变化，对动作有何影响","cue":"孩子下一次能执行的动作提示","checks":[{"n":1,"result":"对|不对|看不清","reason":"可见依据"}]}],"priority":"最值得先调整或保留的一点","drill":"对应的一项简单练习","check":"下次录像能看见什么变化"}
        item 使用清单中完全相同的名称，务必包括滑行姿态、身体协调、控球技术。frames 使用 2 到 3 个本人图号，控球技术只引用能看清冰球与杆刃的图号。看不清时 frames 为空数组，cue 留空。checks 只列有依据的要点，编号对应本项清单。comment 直接写动作变化，界面会标出时间。用简短中文，每段不超过 60 字。
        """
    }

    static func parse(_ answer: String, model: String, targetTimes: [Double]? = nil) throws -> TechniqueAssessment {
        struct Check: Decodable { let n: Int; let result: String; let reason: String? }
        struct Item: Decodable {
            let item: String
            let rating: String
            let comment: String?
            let checks: [Check]?
            let frames: [Int]?
            let cue: String?
        }
        struct Reply: Decodable { let summary: String; let items: [Item]; let priority: String; let drill: String; let check: String }
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(answer[start...end].utf8)) else {
            throw LocalError("AI 没有返回可读取的技术评判，可以重试。")
        }
        func clean(_ text: String?, _ limit: Int) -> String {
            let value = (text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return value.count > limit ? String(value.prefix(limit)) + "…" : value
        }
        if targetTimes != nil {
            let language = [reply.summary,reply.priority,reply.drill,reply.check] + reply.items.flatMap {
                [$0.comment ?? "",$0.cue ?? ""] + ($0.checks ?? []).compactMap(\.reason)
            }
            let drift = ["推荐路线","跑位","接应路线","接应点","攻守转换","守转攻","攻转守","战术站位","传球线路","盯人补位"]
            if language.contains(where: { text in drift.contains(where:{ text.contains($0) }) }) {
                throw LocalError("本次回答包含战术建议，未写入个人技术评判。请重试。")
            }
        }
        var seen = Set<String>()
        var items = try reply.items.compactMap { row -> TechniqueVerdict? in
            guard let focus = TechniqueFocus(rawValue: row.item.trimmingCharacters(in: .whitespaces)),
                  !seen.contains(focus.rawValue),
                  let rating = TechniqueRating(rawValue: row.rating.trimmingCharacters(in: .whitespaces)) else { return nil }
            seen.insert(focus.rawValue)
            var verdict = TechniqueVerdict(item: focus.rawValue, rating: rating, comment: clean(row.comment, 80))
            if let targetTimes {
                if rating == .unclear {
                    if verdict.comment.isEmpty { verdict.comment = "当前画面无法看清这项动作。" }
                    return verdict
                }
                let indices = Set(row.frames ?? []).sorted()
                guard indices.count >= 2, indices.count <= 3,
                      indices.allSatisfy({ $0 > 0 && $0 <= targetTimes.count }),
                      !verdict.comment.isEmpty else {
                    throw LocalError("本次评判缺少能核对的本人画面，未保存。请重新评判。")
                }
                let times = indices.map { targetTimes[$0 - 1] }
                guard times.allSatisfy(\.isFinite), zip(times,times.dropFirst()).allSatisfy({ $0 < $1 }) else {
                    throw LocalError("动作证据帧时间无效，未保存。")
                }
                verdict.evidence = times
                verdict.cue = clean(row.cue, 80)
            }
            let points = focus.checkpoints
            for check in row.checks ?? [] where check.n > 0 && check.n <= points.count {
                guard let result = CheckResult(rawValue: check.result.trimmingCharacters(in: .whitespaces)) else { continue }
                let id = points[check.n - 1].id
                verdict.checks[id] = result
                if let reason = check.reason, !reason.isEmpty { verdict.reasons[id] = clean(reason, 80) }
            }
            return verdict
        }
        guard !items.isEmpty else { throw LocalError("AI 没有在画面中评判任何技术项。请换到动作更完整的位置再试。") }
        if targetTimes != nil {
            let ordered = TechniqueFocus.core.compactMap { focus in items.first { $0.focus == focus } }
            guard ordered.count == TechniqueFocus.core.count else {
                throw LocalError("评判需分别说明滑行、身体协调和控球，本次回答缺项。请重试。")
            }
            items = ordered + items.filter { !TechniqueFocus.core.map(\.rawValue).contains($0.item) }
            if items.allSatisfy({ $0.rating == .unclear }) {
                return TechniqueAssessment(model:model, summary:"这段录像看不清完整动作。", items:items,
                    priority:"换到目标球员没有被遮挡的时刻。", drill:"", check:"同时看清头肩、冰刀、杆刃和冰球。")
            }
        }
        return TechniqueAssessment(model: model, summary: clean(reply.summary, 80), items: items,
                                   priority: clean(reply.priority, 120), drill: clean(reply.drill, 120),
                                   check: clean(reply.check, 120))
    }
}
