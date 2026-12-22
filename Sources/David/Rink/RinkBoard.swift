import Foundation
import SwiftUI

// Video and rink coordinates each run from (0,0) at top left to (1,1) at bottom right.
// A four-point registration takes precedence over automatic landmark estimates.
/// IIHF rink, 60 m × 30 m, in board coordinates: x runs along the length
/// from the left end (0) to the right end (1), y across from the top boards
/// (0) to the bottom boards (1). Every drawing, projection and route uses
/// these values so that the board, the video estimate and the advice agree.
enum RinkGeometry {
    static let lengthMetres = 60.0
    static let widthMetres = 30.0
    /// Board width divided by height.
    static let aspect: CGFloat = 2.0
    static let goalLine: CGFloat = 4.0 / 60
    static let blueLine: CGFloat = 22.86 / 60
    static let cornerRadius: CGFloat = 8.5 / 30
    static let endSpotX: CGFloat = (4.0 + 6.0) / 60
    static let neutralSpotX: CGFloat = (22.86 + 1.5) / 60
    static let spotY: CGFloat = 0.5 - 7.0 / 30
    static let circleRadius: CGFloat = 4.5 / 30
    static let creaseRadius: CGFloat = 1.8 / 30
    static let netWidth: CGFloat = 1.83 / 30
    static let netDepth: CGFloat = 1.1 / 30
    static func metres(_ dx: CGFloat, _ dy: CGFloat) -> Double {
        hypot(Double(dx) * lengthMetres, Double(dy) * widthMetres)
    }
}

struct RinkRegistration: Codable, Equatable, Identifiable {
    var id = UUID()
    var time: Double
    var image: [CGPoint]
    var ice: [CGPoint]
    var fixed: Bool

    func imagePoint(for icePoint: CGPoint) -> CGPoint? { RinkTransform(ice, image)?.project(icePoint) }
    var transform: RinkTransform? { RinkTransform(image, ice) }
}

/// Solve the eight independent parameters of a planar perspective transform.
/// Reject degenerate point sets, folds through the visible patch and off-ice results.
struct RinkTransform {
    private let h: [Double]

    init?(_ from: [CGPoint], _ to: [CGPoint]) {
        guard from.count == 4, to.count == 4 else { return nil }
        var m = [[Double]]()
        for (p, q) in zip(from, to) {
            let (x, y, u, v) = (Double(p.x), Double(p.y), Double(q.x), Double(q.y))
            m.append([x,y,1,0,0,0,-u*x,-u*y,u])
            m.append([0,0,0,x,y,1,-v*x,-v*y,v])
        }
        for i in 0..<8 {
            guard let best = (i..<8).max(by: { abs(m[$0][i]) < abs(m[$1][i]) }),
                  abs(m[best][i]) > 1e-7 else { return nil }
            m.swapAt(i,best)
            let pivot = m[i][i]
            for j in i...8 { m[i][j] /= pivot }
            let row = m[i]
            for k in 0..<8 where i != k {
                let f = m[k][i]
                for j in i...8 { m[k][j] -= f * row[j] }
            }
        }
        h = m.map { $0[8] }
        let denoms = from.map { h[6] * $0.x + h[7] * $0.y + 1 }
        guard denoms.allSatisfy({ $0 > 1e-6 }) || denoms.allSatisfy({ $0 < -1e-6 }) else { return nil }
        for (p, q) in zip(from, to) {
            guard let out = project(p), hypot(out.x - q.x, out.y - q.y) < 1e-5 else { return nil }
        }
    }

    func project(_ p: CGPoint) -> CGPoint? {
        let d = h[6] * p.x + h[7] * p.y + 1
        guard abs(d) > 1e-6 else { return nil }
        let x = (h[0] * p.x + h[1] * p.y + h[2]) / d
        let y = (h[3] * p.x + h[4] * p.y + h[5]) / d
        guard (-0.00001...1.00001).contains(x), (-0.00001...1.00001).contains(y) else { return nil }
        return CGPoint(x: max(0,min(x,1)), y: max(0,min(y,1)))
    }
}

enum RinkRole: String, CaseIterable, Codable {
    case focus = "主角", teammate = "队友", opponent = "对手", unknown = "待确认", referee = "裁判", puck = "冰球"

    var label: String { self == .focus ? "目标球员" : rawValue }
}

struct RinkSample: Codable, Equatable {
    var time: Double
    var point: CGPoint? // Explicit nil = stop showing a player or puck.
    var registration: UUID? = nil
    var through: Double? = nil
    var knownNumber = false
    var detected: Bool? = nil
    var breakBefore: Bool? = nil
    var bridgedUntil: Double? = nil

    func maxGap(for role: RinkRole) -> Double {
        if detected == true && role != .focus {
            return bridgedUntil.map { max(0.40, min(1.05, $0 - time) + 1e-6) } ?? 0.40
        }
        return registration != nil || detected == true ? 0.145 : (role == .puck ? 0.65 : 2)
    }
    func hold(for role: RinkRole) -> Double {
        if detected == true && role != .focus { return 0.17 }
        return registration != nil || detected == true ? 0.075 : (role == .puck ? 0.25 : 0.6)
    }
}

struct RinkToken: Codable, Equatable, Identifiable {
    static let hero = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    static let puck = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    var id: UUID
    var role: RinkRole
    var samples: [RinkSample] = []
    /// A goalkeeper stays out of the formation. nil until read or corrected.
    var keeper: Bool? = nil

    init(role: RinkRole) {
        self.id = role == .focus ? Self.hero : role == .puck ? Self.puck : UUID()
        self.role = role
    }

    mutating func insert(_ s: RinkSample) {
        samples.removeAll { abs($0.time - s.time) < 0.001 }
        let i = samples.firstIndex(where: { $0.time > s.time }) ?? samples.endIndex
        samples.insert(s, at: i)
    }

    /// Samples are inserted and merged in presentation order. Playback and
    /// the tactical engine share this lookup, including long multi-shift clips.
    func lastSampleIndex(at time: Double) -> Int? {
        guard time.isFinite else { return nil }
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = lo + (hi-lo)/2
            if samples[mid].time <= time + 1e-6 { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }

    /// In the recorded play, only bridge nearby observations from the same camera setup.
    /// For AI use causal=true so no later sample can affect the observed position.
    func position(at t: Double, proposed: Bool, causal: Bool = false) -> RinkSample? {
        guard let i = lastSampleIndex(at:t),
              let p = samples[i].point else { return nil }
        let s = samples[i]
        if let until = s.through, t >= until { return nil }
        let maxGap = s.maxGap(for: role)
        if !causal && i + 1 < samples.count {
            let n = samples[i+1], dt = n.time - s.time
            if let q = n.point, dt > 0, proposed || (dt <= maxGap && s.registration == n.registration && n.breakBefore != true && s.detected == n.detected) {
                let f = min(1, max(0,(t - s.time) / dt))
                return RinkSample(time: t, point: CGPoint(x: p.x + (q.x - p.x) * f, y: p.y + (q.y - p.y) * f),
                                  registration: s.registration, through: s.through, knownNumber: s.knownNumber && n.knownNumber, detected: s.detected)
            }
        }
        // A tactical prompt only receives a last known location from the
        // preceding sampling interval, never an interpolation from the future.
        var hold = s.hold(for:role)
        if causal && s.detected == true { hold = role == .focus ? 0.095 : 0.26 }
        if role == .focus && s.detected == true && i+1 < samples.count &&
            samples[i+1].breakBefore == true { hold = 0.035 }
        if !proposed && t - s.time > hold { return nil }
        return s
    }

    /// Display-only hint. Never enter this position in snapshots, AI context
    /// or trails. A manual hide, a camera cut or a long loss clears the hint.
    func lastKnownDuringGap(at time: Double) -> CGPoint? {
        guard role == .focus, position(at:time,proposed:false) == nil,
              let i = lastSampleIndex(at:time), i+1 < samples.count else { return nil }
        let previous = samples[i], next = samples[i+1]
        guard previous.detected == true, next.detected == true, next.breakBefore == true,
              next.registration == previous.registration, time < (previous.through ?? .infinity),
              next.time - previous.time <= 0.65, let a = previous.point, let b = next.point,
              hypot(a.x-b.x,a.y-b.y) < 0.09 else { return nil }
        return a
    }

    func trail(at t: Double, proposed: Bool, causal: Bool = false) -> [CGPoint] {
        guard let current = position(at: t, proposed: proposed, causal: causal), let p = current.point else { return [] }
        var points = [p]
        var last = current.time
        guard let index = lastSampleIndex(at:t) else { return [] }
        for s in samples[...index].reversed() {
            guard let q = s.point, t - s.time <= 4,
                  proposed || (last - s.time <= s.maxGap(for: role) && s.registration == current.registration && s.detected == current.detected) else { break }
            if q != points.last { points.append(q) }
            last = s.time
            if s.breakBefore == true && !proposed { break }
        }
        return points.reversed()
    }
}

struct RinkArrow: Codable, Equatable, Identifiable {
    var id = UUID()
    var time: Double
    var path: [CGPoint]
    var pass: Bool
}

struct RinkPlay: Codable, Equatable {
    var tokens: [RinkToken] = []
    var arrows: [RinkArrow] = []

    mutating func put(_ token: RinkToken, sample: RinkSample) {
        if let i = tokens.firstIndex(where: { $0.id == token.id }) {
            tokens[i].insert(sample)
        } else {
            var player = token
            player.samples = [sample]
            tokens.append(player)
        }
    }

    /// For the formation only: when our player is hidden for a moment, hold
    /// their last place so that the whole shape does not blink off and on.
    func keepingFocus(at t: Double) -> RinkPlay {
        guard let i = tokens.firstIndex(where: { $0.role == .focus }),
              let p = tokens[i].lastKnownDuringGap(at: t), let k = tokens[i].lastSampleIndex(at: t) else { return self }
        var result = self
        result.tokens[i].samples = [RinkSample(time: t, point: p, registration: tokens[i].samples[k].registration, detected: true)]
        return result
    }

    func snapshot(at t: Double) -> RinkPlay {
        var result = RinkPlay()
        for token in tokens {
            guard var s = token.position(at: t, proposed: false, causal: true) else { continue }
            s.time = t
            s.through = nil
            s.registration = nil
            if token.role == .focus && s.detected == true { s.knownNumber = true }
            s.detected = nil
            s.breakBefore = nil
            result.put(token, sample: s)
        }
        return result
    }

    var times: [Double] {
        arrows.map(\.time) + tokens.flatMap { $0.samples.map(\.time) }
    }
}

struct RinkPlan: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var time: Double
    var play: RinkPlay
    var imageSpace: Bool? = nil
}

struct RinkBoard: Codable, Equatable {
    var actual = RinkPlay()
    var plans: [RinkPlan] = []
    var calibrations: [RinkRegistration] = []
    var imageEdits: RinkPlay? = nil
    var detected: DetectedPlayers? = nil
    var advice: [TacticalAdvice]? = nil
    var coverage: IceCoverage? = nil
    var area: IceZone? = nil
    var review: ReviewSettings? = nil

    // Match the rounded boards used by the display. Positions beyond the boards,
    // including the four rectangular corners, cannot be skate observations.
    static func onSurface(_ p: CGPoint) -> Bool {
        guard (0...1).contains(p.x), (0...1).contains(p.y) else { return false }
        let r = RinkGeometry.cornerRadius
        let dx = max(0,r - min(p.x,1-p.x) * RinkGeometry.aspect)
        let dy = max(0,r - min(p.y,1-p.y))
        return hypot(dx,dy) <= r + 0.000001
    }

    func registration(at t: Double) -> RinkRegistration? {
        guard let r = calibrations.filter({ $0.time <= t + 1e-6 }).max(by: { $0.time < $1.time }),
              !r.image.isEmpty, r.fixed || abs(t - r.time) < 0.001 else { return nil }
        return r
    }

    func observed(boxes: [PlayerBox], start: Double, end: Double) -> RinkPlay {
        synchronizedPlay(boxes: boxes, start: start, end: end,
                         color: detected?.color ?? .any, imageSpace: false)
    }

}

/// Game state from our team's side at the start of a stage. Transitions are
/// separate states because the first strides after a turnover differ.
enum RinkPossession: String, CaseIterable, Codable {
    case unknown = "未确认", home = "进攻", away = "防守", gained = "守转攻", lost = "攻转守", loose = "争抢"
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        let legacy: [String: RinkPossession] = ["我方控球": .home, "对方控球": .away, "争抢中": .loose]
        self = Self(rawValue: raw) ?? legacy[raw] ?? .unknown
    }
    /// Who holds the puck, which decides the geometry of the local routes.
    var side: RinkPossession {
        switch self {
        case .gained: return .home
        case .lost: return .away
        default: return self
        }
    }
    /// A transition lasts one stage; the next stage continues as attack or defense.
    var after: RinkPossession { side }
    var detail: String {
        switch self {
        case .unknown: return "场上状态未确认"
        case .home: return "进攻（我方控球）"
        case .away: return "防守（对方控球）"
        case .gained: return "守转攻（我方刚抢回球）"
        case .lost: return "攻转守（我方刚丢球）"
        case .loose: return "争抢（球权未定）"
        }
    }
    /// What the recommendation should prioritise in this state.
    var priority: String {
        switch self {
        case .unknown: return "先确认球在哪一方。"
        case .home: return "先确认谁持球。持球时看逼抢和出球选择，无球时看接应角度。"
        case .away: return "站在对手和本方球门之间，封住中路和传球线。"
        case .gained: return "持球时先看如何摆脱第一名对手，无球时与队友错开，给出接应角度。"
        case .lost: return "前几步先回到冰球与本方球门之间，不追身后的球。"
        case .loose: return "靠近但不扑球，准备接应第二点或马上回位。"
        }
    }
    var tint: Color {
        switch self {
        case .home: return Color(red: 0.16, green: 0.62, blue: 0.34)
        case .away: return Color(red: 0.86, green: 0.26, blue: 0.24)
        case .gained, .lost: return .orange
        case .loose: return .purple
        case .unknown: return .secondary
        }
    }
}

struct RinkQuestion {
    var possession = RinkPossession.unknown
    var roles = ""
    var question = ""
    var defendersKnown = false

    func prompt(play: RinkPlay, plan: RinkPlan?, number: String, time t: Double, imageSpace: Bool = false) -> String {
        func point(_ p: CGPoint) -> String { String(format: "(%.1f, %.1f)", p.x * 100, p.y * 100) }
        func compact<T>(_ values: [T]) -> [T] {
            guard values.count > 16 else { return values }
            return (0..<16).map { values[$0 * (values.count-1) / 15] }
        }
        var facts: [String] = []
        var hasOpponent = false
        for token in play.tokens {
            guard let s = token.position(at: t, proposed: false, causal: true), let p = s.point else { continue }
            if token.role == .opponent { hasOpponent = true }
            let tag = token.role == .focus && (s.knownNumber || s.detected == true) && !number.isEmpty ? " #\(number)" : ""
            let source = s.detected == true ? "自动跟踪，阵营为估计" : (s.registration == nil ? "手动标注" : "框底投影，存在误差")
            let path = compact(token.trail(at: t, proposed: false, causal: true)).map(point).joined(separator: " → ")
            facts.append("\(token.role.label)\(tag) \(point(p))，\(source)，最近 4 秒内可见位置 \(path)")
        }
        let clear = possession != .unknown && defendersKnown && hasOpponent && !roles.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let space = imageSpace ? "坐标为原片画面百分比，受透视和镜头运动影响，不给出绝对距离或速度" : "坐标为冰场百分比"
        var context = """
        以青少年冰球教练的口吻，用容易理解的中文讨论暂停时的决策。禁止倒推赛果或引用此刻之后的录像。只依据画面中可见的球员分析。\(space)，原点在左上，向右和向下为正。
        决策时刻 \(String(format: "%.3f", t)) 秒。\(possession.detail)，此时的重点：\(possession.priority)关键防守人\(defendersKnown && hasOpponent ? "已标出" : "不明确")。攻防方向与分工 \(roles.isEmpty ? "未知" : roles)
        当前已知站位
        \(facts.isEmpty ? "没有可靠定位" : facts.joined(separator: "\n"))
        """
        if let plan {
            context += "\n下面仅为假设方案，禁止当成录像事实。\n"
            for token in plan.play.tokens {
                let route = compact(token.samples).compactMap { sample in
                    sample.point.map { String(format: "+%.2fs ", sample.time - plan.time) + point($0) }
                }
                context += token.role.label + " " + route.joined(separator: " → ") + "\n"
            }
            for a in plan.play.arrows {
                context += (a.pass ? "传球" : "滑行") + " " + compact(a.path).map(point).joined(separator: " → ") + "\n"
            }
        }
        context += "\n孩子的问题 " + (question.isEmpty ? "此刻应该先观察哪里？" : question)
        context += clear ? "\n仅在信息足够时提出一到两个选择，逐一讲清适用条件、好处和代价。若关键对手、球权、分工或目标位置不清，只提问。" : "\n关键信息不足。此轮只问一到两个能帮助孩子观察缺失信息的问题，不给结论或动作建议。"
        return context
    }
}
