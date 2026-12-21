import Foundation
import CryptoKit

/// A phase can contain several decisions, each in the coordinate system of
/// its own movie frame. Never splice the proposed moves into a measured track.
struct TacticalAction: Codable, Equatable, Identifiable {
    let time: Double
    let label: String
    let video: [CGPoint]
    let ice: [CGPoint]
    var reason = ""
    var cue = ""
    var id: Double { time }
}

struct FilmPhase: Codable, Equatable {
    let start: Double
    let end: Double
    let state: RinkPossession
    let title: String
    let summary: String
    let actions: [TacticalAction]
}

struct TacticalFilm: Codable, Equatable {
    let key: String
    let model: String
    let phases: [FilmPhase]

    /// A decoder batch has no tactical meaning. Join adjacent descriptions
    /// of the same attack/defence unless a turnover or a user mark says otherwise.
    static func joined(_ groups: [[FilmPhase]], marks: [Double]) -> [FilmPhase] {
        var output = [FilmPhase]()
        for var group in groups where !group.isEmpty {
            if let a = output.last, let b = group.first,
               a.end == b.start, a.state.side == b.state,
               b.state == .home || b.state == .away,
               a.actions.count + b.actions.count <= 6,
               !marks.contains(where:{ abs($0-b.start) < 0.001 }) {
                let summary = a.summary == b.summary ? a.summary : a.summary + "\n" + b.summary
                output[output.count-1] = FilmPhase(start:a.start,end:b.end,state:a.state,title:a.title,
                                                   summary:summary,actions:a.actions+b.actions)
                group.removeFirst()
            }
            output += group
        }
        return output
    }
}

/// Sampling windows only bound the size of each vision request. The coach
/// marks actual changes in play within a window. A turn, a missed observation
/// or re-reading the jersey number is not evidence of a change of possession.
struct FilmBatch: Equatable, Codable {
    let start: Double
    let end: Double
    let times: [Double]
    var state: RinkPossession = .unknown
    var task: AttackTask = .unknown

    static func windows(_ samples: [RinkSample], start: Double, end: Double, cuts: [Double]) -> [Self] {
        let observations = samples.compactMap { s -> Double? in
            guard let p = s.point, s.time >= start, s.time <= end, p.x.isFinite, p.y.isFinite else { return nil }
            return s.time
        }
        var groups = [[Double]]()
        var group = [Double]()
        for time in observations {
            if let prior = group.last {
                if time <= prior { continue }
                if time-prior > 6 {
                    if prior-group[0] >= 1 { groups.append(group) }
                    group = []
                }
            }
            group.append(time)
        }
        if let last = group.last, last-group[0] >= 1 { groups.append(group) }
        var result: [Self] = []
        for g in groups {
            var edges = [0]
            for t in cuts.sorted() {
                guard let i = g.firstIndex(where:{ abs($0-t) < 0.001 }),
                      g[i]-g[edges.last!] >= 1, g.last!-g[i] >= 1 else { continue }
                edges.append(i)
            }
            edges.append(g.count-1)
            for (first,last) in zip(edges,edges.dropFirst()) {
                // Keep the windows balanced. Prefer a real gap to an arbitrary cut.
                let count = max(1,Int(ceil((g[last]-g[first])/38)))
                var a = first
                for i in 1...count {
                    let goal = g[first] + (g[last]-g[first])*Double(i)/Double(count)
                    var b = last
                    if i < count {
                        var best = Double.infinity
                        for j in (a+1)..<last where g[j]-g[a] >= 7 && g[last]-g[j] >= 7 {
                            let cost = abs(g[j]-goal) - min(3,g[j]-g[j-1])*1.6
                            if cost < best { best = cost; b = j }
                        }
                    }
                    let n = min(14, max(4, Int(ceil((g[b]-g[a])/1.25))+1))
                    var frames = [Double]()
                    for k in 0..<n {
                        let t = g[a]+(g[b]-g[a])*Double(k)/Double(n-1)
                        if let nearest = g[a...b].min(by:{ abs($0-t) < abs($1-t) }),
                           nearest - (frames.last ?? -.infinity) > 0.12 {
                            frames.append(nearest)
                        }
                    }
                    if frames.count >= 2 { result.append(Self(start:g[a],end:g[b],times:frames)) }
                    if b == last { break }
                    a = b
                }
            }
        }
        // A shared endpoint belongs to the next batch. A recommendation
        // anchored there must be visible when the playhead selects it.
        for i in result.indices.dropLast() where result[i].times.last == result[i+1].start {
            let window = result[i]
            let earlier = window.times.dropLast()
            if earlier.count >= 2 {
                result[i] = Self(start:window.start,end:window.end,times:Array(earlier))
            }
        }
        return result
    }

    func prompt(focus: RinkToken, play: RinkPlay, timeline: IceTimeline, direction: AttackDirection) -> String {
        func xy(_ p: CGPoint) -> String {
            String(format:"[%.1f,%.1f]",locale:Locale(identifier:"en_US_POSIX"),Double(p.x*100),Double(p.y*100))
        }
        let rows = times.enumerated().map { i,t -> String in
            let map = timeline.map(at:t, continuous:true)
            let player = focus.position(at:t,proposed:false)?.point.map(xy) ?? "遮挡"
            let other = play.tokens.compactMap { token -> String? in
                guard [.teammate,.opponent,.puck].contains(token.role),
                      let sample = token.position(at:t,proposed:false), let p = sample.point,
                      let v = map.image(p), TacticalSpace.image.contains(v) else { return nil }
                return token.role.label + xy(v)
            }
            return "图\(i+1)  +\(String(format:"%.2f", t-start))秒  目标\(player)  " + other.joined(separator:" ")
        }
        let hint = state == .unknown ? "请根据画面判断球权。" : "用户确认开始时为" + state.detail + "。"
        let role = task == .unknown ? "" : "起始任务为" + task.rawValue + "。"
        let orientation = direction == .unknown ? "攻防方向未知。只分析可见的逼抢、接球空间和队友间距，不指定哪端是本方球门，不判定向前或回防。" : direction.rawValue + "。"
        return """
        你是青少年冰球战术教练。按时间看完这一组比赛画面。黄色小圈是目标球员的冰刀，站位是自动识别的参考，画面可纠正误识别。忽略场外教练、替补、观众和裁判。只分析目标球员。
        \(orientation)\(hint)\(role) 坐标都是各张原始画面的百分比，左上为 [0,0]，右下为 [100,100]，向右和向下为正。镜头在动，不能跨图照搬坐标。每张图如下。
        \(rows.joined(separator:"\n"))
        按球权和主要攻防任务的改变划分回合。第一回合从图1起，只有明确转换才另分回合。本组最多 \(maximumPhases) 个回合。无球接应、准备接球、接球转身、持球推进、传后再接应等属于同回合内的动作。禁止根据画面间隔、跟踪中断或转身机械分段。
        每回合挑选一至三个关键时刻。根据每个时刻当时可见的队友、对手、冰球、球门和分工，独立生成目标球员下一至两秒的滑行路线。route 是该图内一至三个依次经过的点，最后一个是终点。起点由软件补在黄圈，不要重复。只给冰面上避开防守人和球门的近距离可行路线，不画传球线；实际跑位合理也请给出值得保持的方向。接球前看接应角度，持球看如何避开第一名防守人，丢球后看如何保护门前。说明做得对或错的可见依据和影响，给孩子一句纠正动作。看不清球或任务时明确指出，不能臆测持球人；无法支持路线时 route 填 []。不得写米数、速度、坐标说明或虚构比赛结果。
        仅返回 JSON 对象。begin 和 frame 为从 1 开始的图号，各回合与动作按图号递增。state 仅限 进攻、防守、守转攻、攻转守、争抢、未确认。title 用简短中文概括本回合。格式如下。
        {"phases":[{"begin":1,"state":"守转攻","title":"抢回球后向外接应","summary":"对这一回合站位的判断","actions":[{"frame":2,"label":"无球接应","reason":"本人起步与队友、对手的位置关系和影响","cue":"给孩子的动作提示","route":[[48,58],[55,62]]}]}]}
        """
    }

    var maximumPhases: Int { end-start >= 19 ? 2 : 1 }

    private struct Reply: Decodable {
        struct Phase: Decodable {
            let begin: Int
            let state: RinkPossession
            let title, summary: String
            let actions: [Move]
        }
        struct Move: Decodable {
            let frame: Int
            let label, reason, cue: String
            let route: [[Double]]?
        }
        let phases: [Phase]
    }

    func parse(_ answer: String, focus: RinkToken, timeline: IceTimeline) throws -> [FilmPhase] {
        let invalid = LocalError("AI 返回的回合、图号或动作说明无效。请重试。")
        guard let a = answer.firstIndex(of:"{"),let b = answer.lastIndex(of:"}"), a < b,
              let reply = try? JSONDecoder().decode(Reply.self,from:Data(answer[a...b].utf8)),
              reply.phases.first?.begin == 1, reply.phases.count <= maximumPhases else { throw invalid }
        func clean(_ text:String, _ maxCount:Int) throws -> String {
            let s = text.split(whereSeparator: \.isWhitespace).joined(separator:" ")
            guard !s.isEmpty, s.count <= maxCount,
                  s.range(of:#"[0-9０-９一二两三四五六七八九十百半几]\s*(米|公尺|[mM]\b)"#,options:.regularExpression) == nil
            else { throw invalid }
            return s
        }
        var phases: [FilmPhase] = []
        for (i,phase) in reply.phases.enumerated() {
            let next = i+1 < reply.phases.count ? reply.phases[i+1].begin : times.count+1
            guard phase.begin >= 1, phase.begin < next, next <= times.count+1,
                  (1...3).contains(phase.actions.count) else { throw invalid }
            let from = i == 0 ? start : times[phase.begin-1]
            let to = next > times.count ? end : times[next-1]
            guard to-from >= (reply.phases.count == 1 ? 1 : 3) else { throw invalid }
            var result = [TacticalAction]()
            for move in phase.actions {
                guard (phase.begin..<next).contains(move.frame) else { throw invalid }
                let time = times[move.frame-1]
                guard time > (result.last?.time ?? -.infinity),
                      let feet = focus.position(at:time,proposed:false)?.point else { throw invalid }
                let map = timeline.map(at:time,continuous:true)
                let video = Self.validated(move.route ?? [],from:feet,map:map)
                let ice = timeline.hasReliableGeometry(at:time) ? video.compactMap(map.projectOnIce) : []
                result.append(TacticalAction(time:time,label:try clean(move.label,24),video:video,
                    ice:ice.count == video.count ? ice : [],reason:try clean(move.reason,230),cue:try clean(move.cue,90)))
            }
            phases.append(FilmPhase(start:from,end:to,state:i == 0 && state != .unknown ? state : phase.state,
                                    title:try clean(phase.title,38),summary:try clean(phase.summary,260),actions:result))
        }
        return phases
    }

    /// Reuse the actual skate observation. Model coordinates may only specify
    /// future waypoints. Check intervening points against the boards too.
    static func validated(_ route:[[Double]],from foot:CGPoint,map:IceMap) -> [CGPoint] {
        guard (1...4).contains(route.count), map.projectOnIce(foot) != nil else { return [] }
        var points = [foot], length = 0.0
        for pair in route {
            guard pair.count == 2, pair.allSatisfy({ $0.isFinite && (0...100).contains($0) }) else { return [] }
            let p = CGPoint(x:pair[0]/100,y:pair[1]/100)
            let prev = points.last!
            let d = hypot(p.x-prev.x,p.y-prev.y)
            if d < 0.009 { continue }
            length += d
            guard length <= 0.55 else { return [] }
            for i in 1...12 {
                let k = Double(i)/12
                let v = CGPoint(x:prev.x+(p.x-prev.x)*k,y:prev.y+(p.y-prev.y)*k)
                guard let q = map.projectOnIce(v) else { return [] }
                if map.registration != nil || map.goal != nil {
                    let x = min(q.x,1-q.x)
                    if x < RinkGeometry.goalLine && x >= RinkGeometry.goalLine-RinkGeometry.netDepth/2 &&
                        abs(q.y-0.5) < RinkGeometry.netWidth/2 { return [] }
                }
            }
            points.append(p)
        }
        return points.count > 1 ? points : []
    }
}

extension StageReport {
    /// In a real clip the timeline groups shifts and annotated turnovers.
    /// Draw breaks within a shift without treating them as coach decisions.
    static func filmReport(play: RinkPlay, rawFocus: RinkToken?, start: Double, end: Double,
                           timeline: IceTimeline, settings: ReviewSettings) -> Self {
        guard let hero = play.tokens.first(where:{ $0.role == .focus }) else { return Self(settings:settings) }
        let source = rawFocus ?? hero
        // Choose valid frames before sampling, so a missed foot or a point in
        // the stands is replaced by a nearby visible instant, not sent to AI.
        let eligible = source.samples.filter { sample in
            guard let point = sample.point else { return false }
            if rawFocus == nil { return RinkBoard.onSurface(point) }
            guard let match = hero.position(at:sample.time,proposed:false), match.point != nil,
                  timeline.map(at:sample.time,continuous:true).projectOnIce(point) != nil else { return false }
            return match.detected == true || match.time == sample.time
        }
        let batches = FilmBatch.windows(eligible,start:start,end:end,cuts:settings.splits ?? [])
        guard !batches.isEmpty else { return Self(settings:settings) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256()
        func append<T:Encodable>(_ value:T) {
            if let data = try? encoder.encode(value) { hash.update(data:data) }
        }
        append("film-v1")
        append(batches)
        append(play.tokens)
        append(source.samples)
        append(timeline.samples)
        append(timeline.setups)
        append(timeline.area)
        append(settings.direction)
        // Annotation indices change after AI segmentation. Key all explicit
        // possession and task edits by their source timestamp instead.
        for i in stride(from:0,to:settings.boundaries.count,by:2) {
            guard let batch = batches.first(where:{ abs($0.start-settings.boundaries[i]) < 0.001 }) else { continue }
            let id = i/2+1
            if let state = settings.possessions[id], state != .unknown { append(batch.start); append(state) }
            if let task = settings.tasks?[id], task != .unknown { append(batch.start); append(task) }
        }
        let key = Data(hash.finalize()).base64EncodedString()
        var prefs = settings
        prefs.response = nil
        if prefs.film?.key != key { prefs.film = nil }
        let phases = prefs.film?.phases ?? []
        let spans = phases.isEmpty ? batches.map { ($0.start,$0.end) } : phases.map { ($0.start,$0.end) }
        var stages: [ReviewStage] = []
        for (index,span) in spans.enumerated() {
            let (begin,finish) = span
            var points: [CGPoint] = [], times: [Double] = [], cuts: [Double] = []
            var previous: RinkSample?
            var interrupted = false
            var good = true
            for s in hero.samples where s.time >= begin && s.time <= finish {
                guard let p = s.point else { interrupted = true; continue }
                if let prev = previous, interrupted || s.breakBefore == true ||
                    s.time-prev.time > prev.maxGap(for:.focus)+1e-6 || s.detected != prev.detected ||
                    s.registration != prev.registration || s.time >= (prev.through ?? .infinity) { cuts.append(s.time) }
                times.append(s.time)
                points.append(p)
                previous = s
                interrupted = false
                good = good && timeline.hasReliableGeometry(at:s.time)
            }
            let phase = phases.indices.contains(index) ? phases[index] : nil
            var stage = ReviewStage(id:index+1,start:begin,end:finish,times:times,actual:points,
                                    observation:phase?.summary ?? "",options:[])
            stage.isFilm = true
            stage.breaks = cuts
            stage.reliableIce = good && times.count > 1
            stage.actions = phase?.actions ?? []
            stage.phaseTitle = phase?.title ?? "待分析"
            stage.phaseState = phase?.state
            stages.append(stage)
        }
        prefs = prefs.resolved(for:stages)
        var prompts = batches
        for i in prompts.indices {
            guard let s = stages.first(where:{ abs($0.start-prompts[i].start) < 0.001 }) else { continue }
            prompts[i].state = prefs.possessions[s.id] ?? .unknown
            if prompts[i].state.side == .home { prompts[i].task = prefs.tasks?[s.id] ?? .unknown }
        }
        return Self(stages:stages,settings:prefs,key:key,batches:prompts)
    }
}
