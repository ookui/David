import Foundation

enum TacticalSpace: String, Codable, Equatable {
    case image, rink, estimated

    var title: String { self == .image ? "原片画面" : (self == .estimated ? "估算冰场" : "校准冰场") }

    func contains(_ point: CGPoint) -> Bool {
        guard point.x.isFinite, point.y.isFinite, (0...1).contains(point.x), (0...1).contains(point.y) else { return false }
        return self == .image || RinkBoard.onSurface(point)
    }
}

/// The start is always a local observation at the decision time. Only the
/// proposed destination comes from the coach. Screen and rink units never mix.
struct TacticalContext: Equatable {
    let space: TacticalSpace
    let origin: CGPoint
    var registrationID: UUID? = nil
    var projection: IceMap? = nil

    var description: String {
        let coords = String(format: "(%.2f, %.2f)", locale: Locale(identifier: "en_US_POSIX"),
                            Double(origin.x) * 100, Double(origin.y) * 100)
        return "目标球员在\(space.title)中的脚下位置为 \(coords)。横纵坐标分别是宽度、高度的百分比，原点在左上角，向右、向下为正。"
    }
}

struct TacticalAdvice: Identifiable, Codable, Equatable {
    var id = UUID()
    let time: Double
    let space: TacticalSpace
    let registrationID: UUID?
    let origin: CGPoint
    let end: CGPoint
    let pass: Bool
    let label: String
    let reply: String
    var projection: IceMap? = nil

    var arrow: RinkArrow { RinkArrow(id: id, time: time, path: [origin, end], pass: pass) }

    func canShowInMovie(on board: RinkBoard) -> Bool {
        video(on: board) != nil
    }
}

struct CoachTurn: Identifiable {
    let id: UUID
    let question: String
    let reply: String
    let advice: TacticalAdvice?
    let notice: String
}

/// All configured providers use the same text protocol, including local CLI.
/// Coordinates are percentages in the request and normalized in the archive.
enum TacticalCoach {
    private struct Reply: Decodable { let reply: String }
    private struct Route: Decodable {
        enum Action: String, Decodable { case pass, skate }
        let action: Action
        let space: TacticalSpace
        let xPercent: Double
        let yPercent: Double
        let label: String
    }
    private struct Response: Decodable { let route: Route? }

    static func request(initial: String, history: [CoachTurn], question: String,
                        context: TacticalContext?, attachments: Bool, conclude: Bool) -> String {
        var parts = [initial,"只评价有画面或标注支持的选择，说明局势、原因和可改进的动作。合理的跑位可以保留。不要用米数比较路线。"]
        if !history.isEmpty {
            parts.append("以下是同一决策点的问答。第一轮提问要求仅适用于当时的信息。请根据后续补充作答。")
            for (i, turn) in history.enumerated() {
                if i != 0 { parts.append("球员补充\n" + turn.question) }
                parts.append("教练上次的回答\n" + turn.reply)
                if let advice = turn.advice {
                    parts.append(String(format: "上次建议终点（百分比） (%.2f, %.2f)，", locale: Locale(identifier: "en_US_POSIX"),
                                        Double(advice.end.x)*100, Double(advice.end.y)*100) + advice.label)
                }
            }
            if !question.isEmpty { parts.append("球员本轮补充\n" + question) }
        }
        if !attachments { parts.append("本轮仅有文字。只依据上述已说明的信息回答。") }
        if conclude {
            parts.append("请结束本轮复盘。先说目标球员当前位置是否合适及原因，再给出一个首选动作、适用条件和代价。如果无法确认方向或球权，请明确指出缺少哪条信息，给出可行的观察建议。")
        } else if !history.isEmpty {
            parts.append("根据补充信息明确说出你建议的动作及理由。如果还缺决定性信息，再问一个具体问题。")
        }
        guard let context, context.space.contains(context.origin) else {
            parts.append("本次没有目标球员可靠的脚下位置。请用中文纯文本回答，不生成坐标。")
            return parts.joined(separator: "\n\n")
        }
        let space = context.space.rawValue
        if context.space == .estimated {
            parts.append("冰面范围为\(context.projection?.title ?? "估算")，坐标是相对位置，不能据此给出精确距离、越位判断或速度。")
        }
        let guidance = context.space == .image
            ? "请以决策时刻的画面为准。镜头运动和透视会影响画面坐标，不能据此估算实际距离。"
            : "终点需根据白板上的冰场站位计算。请勿把附图中的像素比例用作冰场坐标。"
        parts.append("""
        \(context.description)
        \(guidance)
        只输出一个 JSON 对象，reply 字段为给孩子看的简短中文。route 字段为一条建议路线或 null。提问、方向不明、无法确定目标或缺少足够证据时，route 必须为 null。
        提出可定位的动作时，route 包含 space、action、xPercent、yPercent、label 五个字段。space 固定为 "\(space)"。action 取 "skate"（目标球员滑行）或 "pass"（目标球员传球，须确认本人持球且可找到接球队友）。xPercent 和 yPercent 为建议终点的 0 到 100 数值，无百分号。label 为不超过 12 个字的动作提示。起点由软件确定。终点应在可见冰面，优先给出可在原片上核对的近距离建议。建议属于假设，禁止当作实际发生的动作。
        """)
        return parts.joined(separator: "\n\n")
    }

    static func parse(_ answer: String, question: String, context: TacticalContext?, time: Double) -> CoachTurn {
        let id = UUID()
        let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        func plain(_ reply: String, _ notice: String = "") -> CoachTurn {
            CoachTurn(id: id, question: question, reply: reply, advice: nil, notice: notice)
        }
        guard let context, context.space.contains(context.origin), time.isFinite, time >= 0 else {
            return plain(text, "这个时刻没有可靠的脚下位置。换到能看清脚步的画面，或先在白板上定位目标。")
        }
        // Permit a fenced object or a short introduction. Multiple objects
        // and malformed payloads stay text-only. Never guess a direction.
        let invalid = "本轮路线格式不完整或位置无效。可补充攻防方向和目标位置，再生成建议。"
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            return plain(text, "本轮仅有文字。可回答教练的问题，再生成建议路线。")
        }
        let bytes = Data(text[start...end].utf8)
        let decoder = JSONDecoder()
        guard let body = try? decoder.decode(Reply.self, from: bytes),
              !body.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return plain(text, invalid)
        }
        guard let response = try? decoder.decode(Response.self, from: bytes) else { return plain(body.reply, invalid) }
        guard let route = response.route else {
            return plain(body.reply, "教练暂未给出路线。可以继续补充场上情况。")
        }
        let target = CGPoint(x: route.xPercent/100, y: route.yPercent/100)
        let label = route.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard route.space == context.space, route.space.contains(target),
              hypot(target.x - context.origin.x, target.y - context.origin.y) >= 0.005,
              !label.isEmpty, label.rangeOfCharacter(from: .controlCharacters) == nil else {
            return plain(body.reply, invalid)
        }
        let advice = TacticalAdvice(id: id, time: time, space: context.space, registrationID: context.registrationID,
                                    origin: context.origin, end: target, pass: route.action == .pass,
                                    label: String(label.prefix(12)), reply: body.reply, projection: context.projection)
        return CoachTurn(id: id, question: question, reply: body.reply, advice: advice, notice: "")
    }
}
