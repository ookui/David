import Foundation

/// The model ranks local paths. It cannot change a player's measured positions
/// or invent new coordinates for the rink and video overlays.
struct StageVerdict: Codable, Equatable, Identifiable {
    let id: Int
    let choice: Int
    let reason: String
    let comparison: String
    let cue: String
    /// What reaching the suggested end point gives the player. Optional for older answers.
    var target: String? = nil
}

enum StageCoach {
    /// The number is used to label the skater locally only. Context is the
    /// board's projection description, not a filename or a player's profile.
    static func prompt(stages: [ReviewStage], play: RinkPlay, number _: String,
                       possession: RinkPossession, direction: AttackDirection, context: String,
                       possessions: [Int: RinkPossession] = [:]) -> String {
        var parts = ["""
        你是青少年冰球教练。逐段为目标球员选一条值得练习的滑行路线，并说明与实际滑行相比，哪一步可以调整，或者哪一步值得保留。
        冰场按 60×30 米标准冰场换算，坐标用长、宽的百分比，白板左上为原点，向右、向下为正。球门线横坐标 \(pct(RinkGeometry.goalLine)) 和 \(pct(1 - RinkGeometry.goalLine))，蓝线 \(pct(RinkGeometry.blueLine)) 和 \(pct(1 - RinkGeometry.blueLine))，球门中心 (\(pct(RinkGeometry.goalLine)),50) 和 (\(pct(1 - RinkGeometry.goalLine)),50)。\(orientation(direction))\(context)
        我方进攻方向为\(direction.rawValue)。每段标注了该段开始时的场上状态：进攻、防守、守转攻（刚抢回球）、攻转守（刚丢球）或争抢，并给出该状态下的重点。选路必须服从这个重点：转换阶段最先完成的是前几步的方向，而不是理想站位。即使我方控球，也不能断定目标球员本人持球。坐标和阵营来自录像估计或手动标注。待确认球员和裁判只算占据空间，裁判不参与攻防。看不到冰球时不可猜测持球人，场外区域和被遮挡的队员均未知。不要估计米数、速度或成功率。
        逐段独立判断。只用该段开始时已知的站位和此前的运动方向来选路，注意接应角度、对手封堵、队友间距和身后空当。方向或球权不明时给出条件式建议。候选路线均为假设，序号不代表优先级。不要虚构传球、射门或进球。
        该段实际轨迹仅用于事后对照，不得用后续站位或结果倒推球员当时应该知道什么。箭头表示时间先后，起点站位中若有箭头，代表近半秒内的移动。
        """]
        for stage in stages {
            let choices = validChoices(stage)
            guard !choices.isEmpty else { continue }
            let indices = sampleIndices(count: stage.times.count)
            func route(_ path: [CGPoint]) -> String {
                indices.map { point(path[$0]) }.joined(separator: " → ")
            }
            let offsets = indices.map { seconds(stage.times[$0] - stage.start) }.joined(separator: "、")
            let state = possessions[stage.id] ?? possession
            let status = state.detail + " · 重点：" + state.priority
            var lines = [
                "阶段 id \(stage.id) · \(seconds(stage.start))–\(seconds(stage.end)) 秒 · \(status)",
                "目标起点 \(point(stage.actual[0]))",
                positions(play, at: stage.start),
                "各路线采样时刻距起点 \(offsets) 秒"
            ]
            for i in choices {
                let option = stage.options[i]
                lines.append("候选 \(i) · \(option.title)　\(route(option.path))")
            }
            lines.append("实际滑行（仅用于对照） \(route(stage.actual))")
            parts.append(lines.joined(separator: "\n"))
        }
        parts.append("""
        只返回一个 JSON 对象，结构为 {"stages":[{"id":1,"choice":0,"reason":"选路依据","comparison":"与实际路线相比的变化、适用条件和代价","target":"到达建议终点的好处","cue":"给孩子的一句动作提示"}]}。
        id 沿用给出的阶段编号，每段最多一次。choice 必须是该段已有的候选编号，从 0 开始。没有合理选择时省略该段。禁止自行生成坐标。
        用简短中文回答。reason 指出起点附近一处能观察到的空间或压力，并联系本段场上状态。target 在 40 字内说明站到建议终点后能做到什么，例如给持球队友一条传球线、封住射门角度。comparison 不重复两条路线的走向（界面已列出），只说明换成建议路线后场上关系的变化：对谁更有利、什么时候适用、会放弃什么；若实际更好，明确说明保留哪一步。cue 在 24 字内，告诉孩子先看哪里、再往哪滑，避免空泛鼓励。
        """)
        return parts.joined(separator: "\n\n")
    }

    private static func pct(_ v: CGFloat) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(v) * 100)
    }

    /// One frame of reference for every position word in the answer.
    static func orientation(_ direction: AttackDirection) -> String {
        switch direction {
        case .right:
            return "我方向白板右端进攻：右端球门是对方球门，左端是本方球门。描述位置一律用冰球术语：进攻区、中区、本方防区；左路、右路按我方球员面向对方球门时的左右（即白板上侧为左路、下侧为右路）；向前指朝对方球门，回撤指朝本方球门。不要用“左上、右下”之类的白板方位。"
        case .left:
            return "我方向白板左端进攻：左端球门是对方球门，右端是本方球门。描述位置一律用冰球术语：进攻区、中区、本方防区；左路、右路按我方球员面向对方球门时的左右（即白板下侧为左路、上侧为右路）；向前指朝对方球门，回撤指朝本方球门。不要用“左上、右下”之类的白板方位。"
        case .unknown:
            return "我方进攻方向未确认。描述位置时只说“白板左端 / 右端”和“白板上侧 / 下侧板墙”，不要猜哪边是本方球门，也不要使用左路、右路、向前、回撤。"
        }
    }

    private static func point(_ p: CGPoint) -> String {
        String(format: "(%.1f,%.1f)", locale: Locale(identifier: "en_US_POSIX"), Double(p.x)*100, Double(p.y)*100)
    }

    private static func seconds(_ t: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), t)
    }

    private static func sampleIndices(count: Int) -> [Int] {
        let n = min(count, 6)
        return (0..<n).map { $0 * (count - 1) / (n - 1) }
    }

    private static func positions(_ play: RinkPlay, at time: Double) -> String {
        var rows = [String]()
        for role in [RinkRole.teammate, .opponent, .unknown, .referee, .puck] {
            let marks = play.tokens.compactMap { token -> String? in
                guard token.role == role,
                      let current = token.position(at: time, proposed: false, causal: true),
                      let p = current.point, RinkBoard.onSurface(p) else { return nil }
                // Stop before gaps or a change in calibration. No samples
                // collected after the decision can enter the starting lineup.
                var earlier = current
                for s in token.samples.reversed() where s.time < current.time {
                    guard s.time >= time - 0.5, earlier.breakBefore != true,
                          earlier.time - s.time <= s.maxGap(for: role),
                          s.registration == current.registration,
                          let q = s.point, RinkBoard.onSurface(q) else { break }
                    earlier = s
                }
                if let q = earlier.point, earlier.time < current.time, point(q) != point(p) {
                    return "\(point(q)) → \(point(p))"
                }
                return point(p)
            }
            rows.append(role.label + (marks.isEmpty ? "未定位" : " " + marks.joined(separator: "、")))
        }
        return "起点站位　" + rows.joined(separator: "　")
    }

    /// Only offer paths that share the timeline and start of this observation.
    /// Apply exactly the same validation when interpreting a provider response.
    private static func validChoices(_ stage: ReviewStage) -> [Int] {
        guard let origin = stage.actual.first, stage.times.count >= 2,
              stage.times.count == stage.actual.count, stage.end > stage.start,
              stage.start.isFinite, stage.end.isFinite,
              stage.times.allSatisfy(\.isFinite),
              zip(stage.times, stage.times.dropFirst()).allSatisfy({ $0.0 < $0.1 }),
              stage.actual.allSatisfy(RinkBoard.onSurface) else { return [] }
        return stage.options.indices.filter { i in
            let path = stage.options[i].path
            guard let first = path.first, path.count == stage.times.count,
                  hypot(first.x - origin.x, first.y - origin.y) < 0.00001 else { return false }
            return path.allSatisfy(RinkBoard.onSurface)
        }
    }

    /// Decode independently to retain valid stages when another entry is
    /// malformed. Two answers for one ID are ambiguous even if one is invalid.
    private struct Row: Decodable {
        enum Key: CodingKey { case id }
        let id: Int?
        let value: StageVerdict?

        init(from decoder: Decoder) {
            id = try? decoder.container(keyedBy: Key.self).decode(Int.self, forKey: .id)
            value = try? StageVerdict(from: decoder)
        }
    }
    private struct Response: Decodable { let stages: [Row] }

    static func parse(_ answer: String, stages: [ReviewStage]) throws -> [StageVerdict] {
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let reply = try? JSONDecoder().decode(Response.self, from: Data(answer[start...end].utf8)) else {
            throw LocalError("AI 没有返回可解析的分段路线。可重试或先查看本地建议。")
        }
        func clean(_ text: String, limit: Int) -> String? {
            let value = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !value.isEmpty, value.count <= limit,
                  !["选路依据", "与实际路线相比的变化、适用条件和代价", "给孩子的一句动作提示", "到达建议终点的好处"].contains(value),
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return value
        }
        let verdicts = stages.compactMap { stage -> StageVerdict? in
            let matching = reply.stages.filter { $0.id == stage.id }
            guard matching.count == 1, let value = matching.first?.value,
                  validChoices(stage).contains(value.choice),
                  let reason = clean(value.reason, limit: 240),
                  let comparison = clean(value.comparison, limit: 320),
                  let cue = clean(value.cue, limit: 60) else { return nil }
            let target = value.target.flatMap { clean($0, limit: 120) }
            return StageVerdict(id: stage.id, choice: value.choice, reason: reason, comparison: comparison, cue: cue, target: target)
        }
        guard !verdicts.isEmpty else {
            throw LocalError("AI 没有为这些阶段选出有效路线。请核对球权和进攻方向，或先查看本地建议。")
        }
        return verdicts
    }
}
