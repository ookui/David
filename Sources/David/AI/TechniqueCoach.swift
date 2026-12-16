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
        for item in items { lines.append("\(item.item) · \(item.rating.rawValue)：\(item.comment)") }
        lines.append("最需要改：" + priority)
        lines.append("练习：" + drill)
        lines.append("下次复看：" + check)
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
        你是青少年冰球技术教练，学员 9–12 岁。下面是按时间顺序排列的连续画面，约两秒半，裁切在目标球员附近。\(reference ? "标为“对照”的画面只作动作参考，不评判。" : "")
        \(frames.joined(separator: "\n"))
        像教练在场边看一遍动作那样，直接给出总结性评判。从下列技术项中，只评判画面里确实出现的动作（例如在滑行就评滑行姿态，在后退滑就评防守蹬冰，没有持杆或射门动作就不评对应项）。每项按要点逐条判断，看的是连续动作，不报关节角度，不从画面推算力量、距离或速度。分辨不出目标球员时直接说明。
        \(items)
        只返回一个 JSON 对象：
        {"summary":"一句总评","items":[{"item":"技术项名称，与上面完全一致","rating":"到位|基本到位|需要改进|看不清","comment":"一句评语","checks":[{"n":1,"result":"对|不对|看不清","reason":"一句依据"}]}],"priority":"最需要改的一项动作及原因","drill":"一个适合这个年龄的冰上练习","check":"下次复看时重点看什么"}
        用简短中文。summary 40 字内，comment 和 reason 各 40 字内，priority、drill、check 各 60 字内。
        """
    }

    static func parse(_ answer: String, model: String) throws -> TechniqueAssessment {
        struct Check: Decodable { let n: Int; let result: String; let reason: String? }
        struct Item: Decodable { let item: String; let rating: String; let comment: String?; let checks: [Check]? }
        struct Reply: Decodable { let summary: String; let items: [Item]; let priority: String; let drill: String; let check: String }
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let reply = try? JSONDecoder().decode(Reply.self, from: Data(answer[start...end].utf8)) else {
            throw LocalError("AI 没有返回可读取的技术评判，可以重试。")
        }
        func clean(_ text: String?, _ limit: Int) -> String {
            let value = (text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return value.count > limit ? String(value.prefix(limit)) + "…" : value
        }
        var seen = Set<String>()
        let items = reply.items.compactMap { row -> TechniqueVerdict? in
            guard let focus = TechniqueFocus(rawValue: row.item.trimmingCharacters(in: .whitespaces)),
                  !seen.contains(focus.rawValue),
                  let rating = TechniqueRating(rawValue: row.rating.trimmingCharacters(in: .whitespaces)) else { return nil }
            seen.insert(focus.rawValue)
            var verdict = TechniqueVerdict(item: focus.rawValue, rating: rating, comment: clean(row.comment, 80))
            let points = focus.checkpoints
            for check in row.checks ?? [] where points.indices.contains(check.n - 1) {
                guard let result = CheckResult(rawValue: check.result.trimmingCharacters(in: .whitespaces)) else { continue }
                let id = points[check.n - 1].id
                verdict.checks[id] = result
                if let reason = check.reason, !reason.isEmpty { verdict.reasons[id] = clean(reason, 80) }
            }
            return verdict
        }
        guard !items.isEmpty else { throw LocalError("AI 没有在画面中评判任何技术项。请换到动作更完整的位置再试。") }
        return TechniqueAssessment(model: model, summary: clean(reply.summary, 80), items: items,
                                   priority: clean(reply.priority, 120), drill: clean(reply.drill, 120),
                                   check: clean(reply.check, 120))
    }
}
