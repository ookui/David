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
                       possessions: [Int: RinkPossession] = [:], tasks: [Int: AttackTask] = [:]) -> String {
        var parts = ["""
        你是青少年冰球教练。先独立判断目标球员在该局势下的前几步是否合理，指出对应的站位依据、影响及下一步。合理的跑位要说明为什么值得保留。
        坐标用示意冰场长、宽的百分比，白板左上为原点，向右、向下为正。球门线横坐标 \(pct(RinkGeometry.goalLine)) 和 \(pct(1 - RinkGeometry.goalLine))，蓝线 \(pct(RinkGeometry.blueLine)) 和 \(pct(1 - RinkGeometry.blueLine))，球门中心 (\(pct(RinkGeometry.goalLine)),50) 和 (\(pct(1 - RinkGeometry.goalLine)),50)。\(orientation(direction))\(context)
        我方进攻方向为\(direction.rawValue)。每段标注了该段开始时的场上状态：进攻、防守、守转攻（刚抢回球）、攻转守（刚丢球）或争抢，并给出该状态下的重点。选路必须服从这个重点：转换阶段最先完成的是前几步的方向，而不是理想站位。即使我方控球，也不能断定目标球员本人持球。坐标和阵营来自录像估计或手动标注。待确认球员和裁判只算占据空间，裁判不参与攻防。看不到冰球时不可猜测持球人，场外区域和被遮挡的队员均未知。禁止换算或描述距离数值、速度、成功率。队友连线仅表示位置，不证明传球线畅通。
        逐段独立判断。只用该段开始时已知的站位和此前的运动方向来选路，注意接应角度、对手封堵、队友间距和身后空当。方向、任务或球权不明时不判错，说明还要看哪里。候选路线均为假设，序号不代表优先级。不要虚构传球、射门或进球。
        该段实际轨迹仅用于事后对照，不得用后续站位或结果倒推球员当时应该知道什么。方括号内 P 编号仅用于辨认同一条轨迹，不是背号。箭头表示时间先后，起点站位中若有箭头，代表近半秒内的移动。
        """]
        for stage in stages {
            let choices = validChoices(stage)
            guard stage.canReview, validTrack(stage), !choices.isEmpty || stage.assessment != nil else { continue }
            let indices = sampleIndices(count: stage.times.count)
            func route(_ path: [CGPoint]) -> String {
                indices.map { point(path[$0]) }.joined(separator: " → ")
            }
            let offsets = indices.map { seconds(stage.times[$0] - stage.start) }.joined(separator: "、")
            let state = possessions[stage.id] ?? possession
            let task = state.side == .home ? (tasks[stage.id] ?? .unknown) : .unknown
            let priority = task == .carry ? "本人持球，先判断前方压力、可用空间和出球选择。" : state.priority
            let status = state.detail + "，" + priority + (state.side == .home ? "目标球员任务为" + task.rawValue : "")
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
            if stage.assessment != nil, let i = stage.times.lastIndex(where: { $0 - stage.start <= 0.85 }) {
                lines.append("前几步结束时（仅供事后对照）目标在 \(point(stage.actual[i]))，" +
                             positions(play, at:stage.times[i]).replacingOccurrences(of:"起点站位",with:"当时站位"))
                lines.append("允许选择 -1，仅分析局势并保留实际跑位或不画路线。")
            }
            parts.append(lines.joined(separator: "\n"))
        }
        parts.append("""
        只返回一个 JSON 对象，结构为 {"stages":[{"id":1,"choice":0,"reason":"跑位判断和证据","comparison":"影响与调整时机","cue":"给孩子的一句动作提示"}]}。
        id 沿用阶段编号，每段最多一次。choice 只能用该段列出的候选编号。标明允许 -1 时，实际跑位合理、没有合适候选或依据不足均选 -1。禁止自行生成坐标。
        用简短中文回答。reason 先给判断，再用起点和前几步时的队友、对手或冰球位置解释。守转攻区分带球和无球，检查接应线路是否打开。攻转守检查内侧保护与上抢分工，不能默认最近的对手持球。comparison 指出具体错误及影响，实际合理时说明保留哪个动作和适用条件。cue 在 24 字内，告诉孩子先看哪里。不得给出米数。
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
            let marks = play.tokens.enumerated().compactMap { index, token -> String? in
                guard token.role == role,
                      let current = token.position(at: time, proposed: false, causal: true),
                      let p = current.point, RinkBoard.onSurface(p) else { return nil }
                // Stop before gaps or a change in calibration. No samples
                // collected after the decision can enter the starting lineup.
                let tag = role == .puck ? "" : " [P\(index + 1)]"
                var earlier = current
                for s in token.samples.reversed() where s.time < current.time {
                    guard s.time >= time - 0.5, earlier.breakBefore != true,
                          earlier.time - s.time <= s.maxGap(for: role),
                          s.registration == current.registration,
                          let q = s.point, RinkBoard.onSurface(q) else { break }
                    earlier = s
                }
                if let q = earlier.point, earlier.time < current.time, point(q) != point(p) {
                    return "\(point(q)) → \(point(p))" + tag
                }
                return point(p) + tag
            }
            rows.append(role.label + (marks.isEmpty ? "未定位" : " " + marks.joined(separator: "、")))
        }
        return "起点站位　" + rows.joined(separator: "　")
    }

    /// Only offer paths that share the timeline and start of this observation.
    /// Apply exactly the same validation when interpreting a provider response.
    private static func validTrack(_ stage: ReviewStage) -> Bool {
        stage.times.count >= 2 && stage.times.count == stage.actual.count &&
        stage.start == stage.times.first && stage.end == stage.times.last &&
        stage.times.allSatisfy(\.isFinite) &&
        zip(stage.times, stage.times.dropFirst()).allSatisfy { $0.0 < $0.1 } &&
        stage.actual.allSatisfy(RinkBoard.onSurface)
    }

    private static func validChoices(_ stage: ReviewStage) -> [Int] {
        guard validTrack(stage), let origin = stage.actual.first else { return [] }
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
                  !["跑位判断和证据", "影响与调整时机", "选路依据", "与实际路线相比的变化、适用条件和代价", "给孩子的一句动作提示", "到达建议终点的好处"].contains(value),
                  value.rangeOfCharacter(from: .controlCharacters) == nil,
                  value.range(of: #"[0-9０-９一二两三四五六七八九十百半几]\s*(米|公尺|[mM]\b)"#, options: .regularExpression) == nil
            else { return nil }
            return value
        }
        let verdicts = stages.compactMap { stage -> StageVerdict? in
            let matching = reply.stages.filter { $0.id == stage.id }
            guard matching.count == 1, let value = matching.first?.value,
                  stage.canReview, validTrack(stage), stage.accepts(value.choice),
                  value.choice == -1 || validChoices(stage).contains(value.choice),
                  let reason = clean(value.reason, limit: 240),
                  let comparison = clean(value.comparison, limit: 320),
                  let cue = clean(value.cue, limit: 60) else { return nil }
            let target = value.target.flatMap { clean($0, limit: 120) }
            return StageVerdict(id: stage.id, choice: value.choice, reason: reason, comparison: comparison, cue: cue, target: target)
        }
        guard !verdicts.isEmpty else {
            throw LocalError("AI 没有返回可用的局势分析。请核对球权和进攻方向，或先查看本地建议。")
        }
        return verdicts
    }
}
