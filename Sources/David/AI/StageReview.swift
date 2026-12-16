import CoreGraphics
import Foundation

/// Direction of *our* attack on the board. Camera motion and the position
/// of the visible goal alone cannot tell us which side owns that goal.
enum AttackDirection: String, CaseIterable, Codable {
    case unknown = "方向未定", left = "向左进攻", right = "向右进攻"
}

struct RouteOption: Codable, Equatable {
    let path: [CGPoint]
    let title: String
    let reason: String
    let comparison: String
}

struct ReviewStage: Identifiable, Codable, Equatable {
    let id: Int
    let start: Double
    let end: Double
    /// Source presentation times shared by actual and all suggested paths.
    let times: [Double]
    let actual: [CGPoint]
    let observation: String
    let options: [RouteOption]
    private var choice = 0

    init(id: Int, start: Double, end: Double, times: [Double], actual: [CGPoint],
         observation: String, options: [RouteOption]) {
        self.id = id
        self.start = start
        self.end = end
        self.times = times
        self.actual = actual
        self.observation = observation
        self.options = options
    }

    var selectedIndex: Int? { options.indices.contains(choice) ? choice : nil }
    private var selection: RouteOption? { selectedIndex.map { options[$0] } }
    var candidates: [[CGPoint]] { options.map(\.path) }
    var suggested: [CGPoint] { selection?.path ?? [] }
    var title: String { selection?.title ?? "先观察站位" }
    var reason: String { selection?.reason ?? "当前可见范围内没有找到可绕开球员的路线。请核对站位和可见冰区。" }
    var comparison: String { selection?.comparison ?? "仅显示已记录的滑行路线。" }

    func select(_ index: Int) -> ReviewStage {
        var copy = self
        if options.indices.contains(index) { copy.choice = index }
        return copy
    }
}

/// Local, conditional alternatives in standard rink coordinates. All distances
/// are fractions of the illustrated rink's short side, never measured metres.
/// The coach selects among feasible paths. None of them is a skater detection.
enum StageReview {
    private struct Frame {
        let time: Double
        let point: CGPoint
    }

    private struct Run {
        var frames: [Frame]
        var leadIn: CGPoint?
        var duration: Double { frames.last!.time - frames[0].time }
    }

    static func analyze(play: RinkPlay, start: Double, end: Double,
                        possession: RinkPossession = .unknown, direction: AttackDirection = .unknown,
                        visible: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                        possessions: [Int: RinkPossession] = [:],
                        canDisplay: ((Double, CGPoint) -> Bool)? = nil) -> [ReviewStage] {
        guard start.isFinite, end.isFinite, start >= 0, end > start,
              let focus = play.tokens.first(where: { $0.role == .focus }) else { return [] }
        let region = visible.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !region.isEmpty else { return [] }
        let segments = phases(focus.samples, within: start...end)
        return segments.enumerated().map { offset, segment in
            let frames = segment.frames
            let now = frames[0].time
            let actual = frames.map(\.point)
            let scene = Scene(play: play, frames: frames, possession: possessions[offset + 1] ?? possession,
                              direction: direction, visible: region)
            return ReviewStage(id: offset + 1, start: now, end: frames.last!.time,
                               times: frames.map(\.time), actual: actual,
                               observation: scene.describe(actual),
                               options: scene.paths(run: segment, canDisplay: canDisplay))
        }
    }

    // A missed observation, hidden player or calibration change is a hard cut.
    // Favor the longest continuous intervals when many small fragments remain.
    static let minimumStage = 1.0

    private static func phases(_ samples: [RinkSample], within range: ClosedRange<Double>) -> [Run] {
        var runs: [Run] = []
        var frames: [Frame] = []
        var previous: RinkSample?
        func finish() {
            // A fragment under a second, bounded by tracking gaps, is too short to
            // show a route or teach a decision. Leave it out of the stages.
            if frames.count > 1, frames.last!.time - frames[0].time >= minimumStage {
                runs.append(Run(frames: frames))
            }
            frames = []
            previous = nil
        }
        for s in samples where range.contains(s.time) {
            guard let point = s.point, RinkBoard.onSurface(point), s.time < (s.through ?? .infinity) else {
                finish()
                continue
            }
            if let last = previous {
                let dt = s.time - last.time
                if s.breakBefore == true || dt <= 0 || dt > last.maxGap(for: .focus) + 1e-6 ||
                    last.registration != s.registration || last.detected != s.detected ||
                    s.time >= (last.through ?? .infinity) {
                    finish()
                }
            }
            frames.append(Frame(time: s.time, point: point))
            previous = s
        }
        finish()
        guard !runs.isEmpty else { return [] }
        if runs.count > 6 {
            runs = Array(runs.sorted { $0.duration > $1.duration }.prefix(6))
                .sorted { $0.frames[0].time < $1.frames[0].time }
        }
        let duration = runs.reduce(0.0) { $0 + $1.duration }
        let target = max(duration >= 2 ? 2 : 1, Int(ceil(min(18, duration) / 3.3)))
        while runs.count < target {
            let viable = runs.indices.filter { runs[$0].duration >= 2 * minimumStage && runs[$0].frames.count >= 3 }
            guard let i = viable.max(by: { runs[$0].duration < runs[$1].duration }) else { break }
            let run = runs[i]
            let f = run.frames
            let split = turn(in: run)
            let lead = f[..<split].last { f[split].time - $0.time >= 0.35 }?.point ?? f[0].point
            let a = Run(frames: Array(f[...split]), leadIn: run.leadIn)
            let b = Run(frames: Array(f[split...]), leadIn: lead)
            guard min(a.duration, b.duration) >= minimumStage else { break }
            runs.replaceSubrange(i...i, with: [a, b])
        }
        return runs
    }

    /// Look for a change of direction or pace near the middle of the run.
    /// Compare windows, not consecutive detections, to reduce tracking jitter.
    private static func turn(in run: Run) -> Int {
        let f = run.frames
        var best = f.count / 2, quality = -Double.infinity
        var a = 0, b = 1
        for i in 1..<(f.count - 1) {
            let middle = f[i]
            let progress = (middle.time - f[0].time) / run.duration
            guard (0.28...0.72).contains(progress) else { continue }
            while a + 1 < i && middle.time - f[a+1].time >= 0.38 { a += 1 }
            b = max(b, i + 1)
            while b + 1 < f.count && f[b].time - middle.time < 0.38 { b += 1 }
            let incoming = offset(f[a].point, middle.point)
            let outgoing = offset(middle.point, f[b].point)
            let bend = length(CGPoint(x: incoming.x - outgoing.x, y: incoming.y - outgoing.y))
            let score = min(0.12, bend) - abs(0.5 - progress) * 0.13
            if score > quality { best = i; quality = score }
        }
        return best
    }

    // Use isotropic units for bearings, obstacle distances and curve generation.
    private static func offset(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: RinkGeometry.aspect * (b.x - a.x), y: b.y - a.y)
    }

    private static func length(_ v: CGPoint) -> CGFloat { hypot(v.x, v.y) }
    private static func gap(_ a: CGPoint, _ b: CGPoint) -> CGFloat { length(offset(a, b)) }

    /// Shortest distance of a *relative* motion segment to zero. The same
    /// calculation covers moving skaters, a fixed obstacle and a passing lane.
    private static func clearance(_ a: CGPoint, _ b: CGPoint, from p: CGPoint, to q: CGPoint) -> CGFloat {
        let u = offset(p, a), v = offset(q, b)
        let dx = v.x - u.x, dy = v.y - u.y
        let t = min(1, max(0, -(u.x * dx + u.y * dy) / max(1e-12, dx * dx + dy * dy)))
        return hypot(u.x + t * dx, u.y + t * dy)
    }

    private struct Obstacle {
        let a: CGPoint
        let b: CGPoint
        let radius: CGFloat
    }

    private struct Scene {
        /// Who holds the puck. `phase` keeps whether it changed hands just now.
        let possession: RinkPossession
        let phase: RinkPossession
        let direction: AttackDirection
        let visible: CGRect
        let origin: CGPoint
        let others: [CGPoint]
        let teammates: [CGPoint]
        let opponents: [CGPoint]
        /// Officials take up space on the ice but play for neither side.
        let referees: [CGPoint]
        let puck: CGPoint?
        let avoid: [[Obstacle]]

        init(play: RinkPlay, frames: [Frame], possession: RinkPossession,
             direction: AttackDirection, visible: CGRect) {
            self.possession = possession.side
            self.phase = possession
            self.direction = direction
            self.visible = visible
            let start = frames[0].point
            origin = start
            let tokens = play.tokens.filter { $0.role != .focus }
            let initial = tokens.compactMap { token -> (RinkRole, CGPoint)? in
                guard let p = token.position(at: frames[0].time, proposed: false, causal: true)?.point,
                      RinkBoard.onSurface(p) else { return nil }
                return (token.role, p)
            }.sorted { gap(start, $0.1) < gap(start, $1.1) }
            others = initial.filter { $0.0 != .puck }.map { $0.1 }
            teammates = initial.filter { $0.0 == .teammate }.map { $0.1 }
            opponents = initial.filter { $0.0 == .opponent }.map { $0.1 }
            referees = initial.filter { $0.0 == .referee }.map { $0.1 }
            puck = initial.first { $0.0 == .puck }?.1

            // Rank routes from information at the decision frame. Later tracks
            // only veto a collision in this replay, never imply puck ownership.
            let fixed = others.map { Obstacle(a: $0, b: $0, radius: min(0.035, gap(start, $0) * 0.94)) }
            var edges = Array(repeating: fixed, count: frames.count - 1)
            for token in tokens where token.role != .puck {
                var prior: RinkSample?
                var firstSeen: Frame?
                for (i, frame) in frames.enumerated() {
                    let next = token.position(at: frame.time, proposed: false)
                    if firstSeen == nil, let point = next?.point {
                        firstSeen = Frame(time: frame.time, point: point)
                    }
                    if i > 0, let firstSeen, let a = prior?.point ?? next?.point, let b = next?.point ?? prior?.point {
                        // A skater may emerge right beside the origin after an
                        // occlusion. Allow the route to separate from them but
                        // never to cut through them. Restore full space as it moves.
                        let elapsed = max(0, frames[i-1].time - firstSeen.time)
                        let r = min(0.032, gap(start, firstSeen.point) * 0.94 + 0.04 * elapsed)
                        if next?.breakBefore == true || next?.registration != prior?.registration {
                            // A new sighting after a cut is not a sweep across the ice.
                            edges[i - 1].append(Obstacle(a: a, b: a, radius: r))
                            edges[i - 1].append(Obstacle(a: b, b: b, radius: r))
                        } else {
                            edges[i - 1].append(Obstacle(a: a, b: b, radius: r))
                        }
                    }
                    prior = next
                }
            }
            avoid = edges
        }

        // Positions are named in hockey terms from our team's attack, so they
        // read the same whatever the camera side: zones by our attack, lanes
        // as seen by our skater facing the opponent's goal. Without a known
        // direction the board's own ends and sides are named explicitly.
        func zone(_ p: CGPoint) -> String {
            let g = RinkGeometry.self
            let low = p.x < g.blueLine, high = p.x > 1 - g.blueLine
            switch direction {
            case .unknown: return low ? "白板左端区" : (high ? "白板右端区" : "中区")
            case .right: return low ? "本方防区" : (high ? "进攻区" : "中区")
            case .left: return high ? "本方防区" : (low ? "进攻区" : "中区")
            }
        }

        func lane(_ p: CGPoint) -> String {
            if abs(p.y - 0.5) < 0.14 { return "中路" }
            switch direction {
            case .unknown: return p.y < 0.5 ? "靠白板上侧板墙" : "靠白板下侧板墙"
            case .right: return p.y < 0.5 ? "左路" : "右路"
            case .left: return p.y > 0.5 ? "左路" : "右路"
            }
        }

        func place(_ p: CGPoint) -> String {
            let g = RinkGeometry.self
            if p.x < g.goalLine || p.x > 1 - g.goalLine { return zone(p) + "球门线后" }
            return zone(p) + lane(p)
        }

        /// Motion in our attacking frame: forward is toward the opponent's goal.
        func heading(_ a: CGPoint, _ b: CGPoint) -> String {
            let d = offset(a, b)
            let along = abs(d.x) > 0.35 * abs(d.y)
            let across = abs(d.y) > 0.35 * abs(d.x)
            let inward = abs(b.y - 0.5) < abs(a.y - 0.5)
            let forward: String
            switch direction {
            case .unknown: forward = d.x < 0 ? "朝白板左端" : "朝白板右端"
            case .right: forward = d.x > 0 ? "向前" : "回撤"
            case .left: forward = d.x < 0 ? "向前" : "回撤"
            }
            let side = inward ? "中路" : "边路"
            if along && across { return forward + "偏" + side }
            if along { return forward }
            return "向" + side
        }

        /// Where b lies compared with a, in the same frame.
        func relative(_ a: CGPoint, _ b: CGPoint) -> String {
            let d = offset(a, b)
            var parts: [String] = []
            if abs(d.x) > 0.02 {
                switch direction {
                case .unknown: parts.append(d.x < 0 ? "更靠白板左端" : "更靠白板右端")
                case .right: parts.append(d.x > 0 ? "更靠前" : "更靠后")
                case .left: parts.append(d.x < 0 ? "更靠前" : "更靠后")
                }
            }
            if abs(abs(b.y - 0.5) - abs(a.y - 0.5)) > 0.02 {
                parts.append(abs(b.y - 0.5) < abs(a.y - 0.5) ? "更靠中路" : "更靠边路")
            }
            return parts.isEmpty ? "位置相近" : parts.joined(separator: "、")
        }

        func describe(_ actual: [CGPoint]) -> String {
            let final = actual.last!
            let start = place(origin)
            let finish = place(final)
            let movement: String
            if gap(origin, final) < 0.022 {
                movement = "在\(start)" + (actual.contains { gap(origin, $0) > 0.055 } ? "滑出后回到起点附近" : "，起点和终点相近")
            } else if zone(origin) != zone(final) || lane(origin) != lane(final) {
                movement = "从\(start)\(heading(origin, final))滑到\(finish)"
            } else {
                movement = "在\(start)\(heading(origin, final))滑行"
            }
            let near = others.filter { gap(origin, $0) < 0.22 }.count
            if near == 0 { return movement + "。起点附近未标出其他球员。" }
            let team = teammates.filter { gap(origin, $0) < 0.22 }.count
            let rival = opponents.filter { gap(origin, $0) < 0.22 }.count
            let official = referees.filter { gap(origin, $0) < 0.22 }.count
            var labels: [String] = []
            if team > 0 { labels.append("\(team) 名队友") }
            if rival > 0 { labels.append("\(rival) 名对手") }
            if official > 0 { labels.append("\(official) 名裁判") }
            if team + rival + official < near { labels.append("\(near - team - rival - official) 人阵营待确认") }
            return movement + "。起点附近标出 " + labels.joined(separator: "、") + "。"
        }

        /// Enumerate short arcs in both turning directions, then suppress
        /// near-duplicates so the alternatives represent different choices.
        func paths(run: Run, canDisplay: ((Double, CGPoint) -> Bool)?) -> [RouteOption] {
            let span = min(0.27, run.duration * 0.105)
            let progress = run.frames.map { ($0.time - run.frames[0].time) / run.duration }
            let actual = run.frames.map(\.point)
            let shorter = possession == .unknown && run.leadIn == nil &&
                (others.first.map { gap(origin, $0) > 0.22 } ?? true)
            var feasible: [(score: Double, path: [CGPoint])] = []
            for i in 0..<16 {
                let theta = Double(i) * .pi / 8
                let dx = cos(theta), dy = sin(theta)
                for scale in [1.0, 0.58] {
                    let reach = span * scale
                    for bend in [-0.15, 0.15] {
                        let path = progress.map { t -> CGPoint in
                            let arc = 4 * bend * t * (1 - t)
                            return CGPoint(x: origin.x + reach * (dx * t - dy * arc) / RinkGeometry.aspect,
                                           y: origin.y + reach * (dy * t + dx * arc))
                        }
                        guard feasiblePath(path) else { continue }
                        let value = score(path, lead: run.leadIn) + scale * (shorter ? -0.04 : 0.035)
                        feasible.append((value, path))
                    }
                }
            }
            var choices: [RouteOption] = []
            for candidate in feasible.sorted(by: { $0.score > $1.score }) {
                let path = candidate.path
                guard let dest = path.last, choices.allSatisfy({ gap($0.path.last!, dest) > span * 0.53 }) else { continue }
                // A half-rink bounding box can extend past a slanted blue line.
                // The view may supply its inverse map to keep the whole route
                // visible when paused and each point visible as playback advances.
                if let canDisplay {
                    let now = run.frames[0].time
                    guard path.indices.allSatisfy({ i in
                        canDisplay(now, path[i]) && canDisplay(run.frames[i].time, path[i]) &&
                            canDisplay(run.frames.last!.time, path[i])
                    }) else { continue }
                }
                let option = explain(path, actual: actual)
                choices.append(option)
                if choices.count == 3 { break }
            }
            return choices
        }

        /// A net is much shallower than its width. Keep the lane directly
        /// behind it open and test entire edges, not just sampled points.
        private func crossesNet(_ a: CGPoint, _ b: CGPoint) -> Bool {
            let low = 0.5 - 0.042, high = 0.5 + 0.042
            guard max(a.y, b.y) >= low, min(a.y, b.y) <= high else { return false }
            var x1 = a.x, x2 = b.x
            if abs(b.y - a.y) > 1e-10 {
                func clippedX(_ edge: CGFloat) -> CGFloat {
                    a.x + (b.x - a.x) * min(1, max(0, (edge - a.y) / (b.y - a.y)))
                }
                x1 = clippedX(low)
                x2 = clippedX(high)
            }
            let extent = min(x1, x2)...max(x1, x2)
            let g = RinkGeometry.self
            let depth = g.netDepth / g.aspect
            return extent.overlaps((g.goalLine - depth)...g.goalLine) || extent.overlaps((1 - g.goalLine)...(1 - g.goalLine + depth))
        }

        private func feasiblePath(_ path: [CGPoint]) -> Bool {
            for (i, p) in path.enumerated() {
                guard RinkBoard.onSurface(p), p.x >= visible.minX, p.x <= visible.maxX,
                      p.y >= visible.minY, p.y <= visible.maxY else { return false }
                // Do not send a skater into the attacking zone ahead of an
                // unconfirmed puck. Our direction is supplied by the coach.
                if possession == .home {
                    let far = 1 - RinkGeometry.blueLine, near = RinkGeometry.blueLine
                    if direction == .right, origin.x <= far, p.x > far, (puck?.x ?? 0) <= far { return false }
                    if direction == .left, origin.x >= near, p.x < near, (puck?.x ?? 1) >= near { return false }
                }
                guard i > 0 else { continue }
                if crossesNet(path[i - 1], p) { return false }
                for object in avoid[i - 1] {
                    let distance = clearance(path[i - 1], p, from: object.a, to: object.b)
                    if distance < max(0.001, object.radius) { return false }
                }
            }
            return true
        }

        private var cover: CGPoint? {
            guard possession == .away, direction != .unknown else { return nil }
            let ownGoal = CGPoint(x: direction == .right ? RinkGeometry.goalLine : 1 - RinkGeometry.goalLine, y: 0.5)
            guard let danger = puck ?? opponents.first else {
                return CGPoint(x: direction == .right ? 0.14 : 0.86, y: 0.5)
            }
            let fraction = min(0.76, 0.25 / max(0.01, gap(danger, ownGoal)))
            return CGPoint(x: danger.x + (ownGoal.x - danger.x) * fraction,
                           y: danger.y + (ownGoal.y - danger.y) * fraction)
        }

        private func laneOpen(_ a: CGPoint, _ b: CGPoint) -> Bool {
            opponents.allSatisfy { clearance(a, b, from: $0, to: $0) > 0.055 }
        }

        private func score(_ path: [CGPoint], lead: CGPoint?) -> Double {
            let end = path.last!
            let free = others.map { gap(end, $0) }.min() ?? 0.3
            let room = min(0.25, free)
            // Do not reward skating into a corner just because it is empty.
            let edge = min(end.y, 1 - end.y, end.x * RinkGeometry.aspect, (1 - end.x) * RinkGeometry.aspect)
            var value = 0.65 * room + 0.8 * min(0.13, edge) - abs(end.y - 0.5) * 0.09
            if let lead, gap(lead, origin) > 0.009 {
                let a = offset(lead, origin), b = offset(origin, path[1])
                value += 0.093 * (a.x * b.x + a.y * b.y) / max(1e-9, length(a) * length(b))
            }
            if let target = cover {
                // Just after losing the puck the first strides must go back.
                value -= (phase == .lost ? 2.3 : 1.65) * gap(end, target)
            } else if possession == .loose, let puck {
                let support = teammates.contains { gap($0, puck) < gap(origin, puck) }
                value -= 1.25 * abs(gap(end, puck) - (support ? 0.20 : 0.09))
            } else if possession == .home {
                if let team = teammates.first {
                    value -= 0.52 * abs(gap(end, team) - 0.32)
                    if laneOpen(end, team) { value += 0.12 }
                    value += 0.32 * min(0.19, abs(end.y - team.y))
                }
                if direction != .unknown {
                    // Just after winning it back, get open and move up before the opponent recovers.
                    value += (direction == .right ? 1 : -1) * (end.x - origin.x) * (phase == .gained ? 1.45 : 1.10)
                }
                if phase == .gained { value += 0.18 * min(0.3, abs(end.y - origin.y)) }
            } else if possession == .away {
                // Without a known goal side, prefer an inside position.
                value -= 0.85 * abs(end.y - 0.5)
            } else if let team = teammates.first, gap(origin, team) < 0.28 {
                value += min(0.25, gap(end, team)) * 0.45
            }
            return value
        }

        /// Distance along a polyline, in metres on the standard rink.
        private func metres(_ path: [CGPoint]) -> Double {
            zip(path, path.dropFirst()).reduce(0) { $0 + RinkGeometry.metres($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        }

        private func m(_ value: Double) -> String {
            value < 1 ? "不到 1 米" : "约 \(Int(value.rounded())) 米"
        }

        /// Where b lies compared with a, with each component in metres.
        func shift(_ a: CGPoint, _ b: CGPoint) -> String {
            let along = Double(b.x - a.x) * RinkGeometry.lengthMetres
            let wide = (Double(abs(b.y - 0.5)) - Double(abs(a.y - 0.5))) * RinkGeometry.widthMetres
            var parts: [String] = []
            if abs(along) >= 1 {
                switch direction {
                case .unknown: parts.append((along < 0 ? "往白板左端 " : "往白板右端 ") + m(abs(along)))
                case .right: parts.append((along > 0 ? "往前 " : "往后 ") + m(abs(along)))
                case .left: parts.append((along < 0 ? "往前 " : "往后 ") + m(abs(along)))
                }
            }
            if abs(wide) >= 1 { parts.append((wide < 0 ? "往中路 " : "往边路 ") + m(abs(wide))) }
            return parts.isEmpty ? "基本在同一位置" : parts.joined(separator: "、")
        }

        /// Three fixed lines: what was done, what is suggested, and what the
        /// difference changes on the ice. Every figure comes from the board.
        func contrast(_ path: [CGPoint], actual: [CGPoint]) -> String {
            let dest = path.last!, final = actual.last!
            let ownMove = gap(origin, final) < 0.022 ? "在\(place(origin))附近来回，基本没有离开起点"
                : "从\(place(origin))\(heading(origin, final))滑到\(place(final))，全程\(m(metres(actual)))"
            let advice = gap(origin, dest) < 0.022 ? "留在起点附近观察"
                : "从同一起点\(heading(origin, dest))滑到\(place(dest))，全程\(m(metres(path)))"
            var lines = ["实际：" + ownMove + "。", "建议：" + advice + "。"]
            if gap(final, dest) > 0.032 {
                var effect: [String] = []
                if let rival = opponents.min(by: { gap(final, $0) < gap(final, $1) }) {
                    let before = RinkGeometry.metres(rival.x - final.x, rival.y - final.y)
                    let after = RinkGeometry.metres(rival.x - dest.x, rival.y - dest.y)
                    if abs(after - before) >= 1 {
                        effect.append("离最近对手的起始位置由\(m(before))变为\(m(after))")
                    }
                }
                if let mate = teammates.min(by: { gap(final, $0) < gap(final, $1) }) {
                    let was = laneOpen(final, mate), now = laneOpen(dest, mate)
                    if was != now { effect.append(now ? "与最近队友之间的传球线从被挡变为畅通" : "与最近队友之间的传球线会被挡住，这是代价") }
                }
                if let target = cover {
                    let before = RinkGeometry.metres(target.x - final.x, target.y - final.y)
                    let after = RinkGeometry.metres(target.x - dest.x, target.y - dest.y)
                    if abs(after - before) >= 1 {
                        effect.append("离需要封堵的位置由\(m(before))变为\(m(after))")
                    }
                }
                let tail = effect.isEmpty ? "终点周围的站位差别不大，重点看两条线的方向。" : effect.joined(separator: "；") + "。"
                lines.append("差别：建议终点比实际终点" + shift(final, dest) + "；" + tail)
            } else {
                let middle = min(path.count, actual.count) / 2
                if path.indices.contains(middle), actual.indices.contains(middle), gap(path[middle], actual[middle]) > 0.032 {
                    lines.append("差别：两条线终点相近，建议路线在中段" + shift(actual[middle], path[middle]) + "，先绕开起点附近的球员再到同一位置。")
                } else {
                    lines.append("差别：两条线几乎重合，实际路线可以保留，重点回看转身前有没有抬头观察。")
                }
            }
            return lines.joined(separator: "\n")
        }

        private func explain(_ path: [CGPoint], actual: [CGPoint]) -> RouteOption {
            let dest = path.last!, final = actual.last!
            let heading = self.heading(origin, dest)
            let title: String
            let reason: String
            if (origin.x < RinkGeometry.goalLine || origin.x > 1 - RinkGeometry.goalLine) && abs(origin.y - 0.5) < 0.12 {
                title = "\(heading)绕出门后"
                reason = "从球门后方沿弧线绕开球网，出门前先看近侧有没有人封堵。"
            } else if let target = cover, gap(dest, target) < gap(origin, target) {
                title = "\(heading)回防"
                let goal = "本方"
                if puck != nil {
                    reason = "对方控球，先往冰球与\(goal)球门之间滑，缩小正面射门角度。"
                } else if !opponents.isEmpty {
                    reason = "对方控球，先往最近对手与\(goal)球门之间靠，转头确认球在哪里。"
                } else {
                    reason = "对方控球，先朝\(goal)球门前方回收，转头观察哪名对手正在跟进。"
                }
            } else if possession == .home, direction != .unknown,
                      (direction == .right ? ((1 - RinkGeometry.blueLine - 0.08)...(1 - RinkGeometry.blueLine)).contains(origin.x)
                                           : (RinkGeometry.blueLine...(RinkGeometry.blueLine + 0.08)).contains(origin.x)),
                      (direction == .right ? dest.x <= 1 - RinkGeometry.blueLine : dest.x >= RinkGeometry.blueLine) {
                title = "\(heading)兜弧等球"
                reason = "接近进攻蓝线。若你没有持球，先横向兜弧，等冰球过线后再跟进。"
            } else if possession == .home, let mate = teammates.first, laneOpen(dest, mate) {
                title = "\(heading)拉开接应"
                let pass = laneOpen(origin, mate) ? "换一个接球角度" : "绕开起点时挡在传球线上的对手"
                reason = "若球在队友手中，这条线可以\(pass)。先确认他能看见你，再亮出杆面。"
            } else if possession == .home, direction != .unknown,
                      (direction == .right ? dest.x > origin.x : dest.x < origin.x) {
                title = "\(heading)跟进"
                reason = "我方控球，若你负责前场接应，先看身侧有没有队友，再朝进攻方向跟进。"
            } else if possession == .loose, let puck {
                let second = teammates.contains { gap($0, puck) < gap(origin, puck) }
                title = second ? "\(heading)接应第二点" : "\(heading)观察争球"
                reason = second ? "有队友离球更近，先与他错开，准备接应他拨出的球。" :
                    "观察争球方向，留出转弯空间，球弹出时再决定是否上前。"
            } else if possession == .away, abs(dest.y - 0.5) < abs(origin.y - 0.5) {
                title = "\(heading)收住中路"
                reason = "对方控球，先观察中路有没有漏人，确认本方球门的位置再决定跟防方向。"
            } else if possession == .away {
                title = "\(heading)调整防守站位"
                reason = "对方控球。先确认球的位置和自己的防守对象，保持可以转身回追的角度。"
            } else if let rival = opponents.first, gap(origin, rival) < 0.22, gap(dest, rival) > gap(origin, rival) {
                title = "\(heading)拉开距离"
                reason = "起点附近标有对手。若需要摆脱盯防，可以先绕开他的站位，再回头看球。"
            } else if let mate = teammates.first, gap(origin, mate) < 0.22, gap(dest, mate) > gap(origin, mate) {
                title = "\(heading)错开队友"
                reason = "起点与队友较近。若你负责接应，先与他错开，让持球队员多一个选择。"
            } else if abs(dest.y - 0.5) + 0.05 < abs(origin.y - 0.5) {
                title = "\(heading)内切观察"
                reason = "向中路靠一点，给自己留出两侧转弯的空间。先看内侧有没有来人。"
            } else {
                title = "\(heading)滑小弧线"
                reason = "用小弧线保持滑行，转头找球和身边的对手。看清球权后再决定是否加速。"
            }

            let compare = contrast(path, actual: actual)
            let lead = phase == .lost ? "刚丢球，前三步先回位。" : (phase == .gained ? "刚抢回球，先给持球队友出口。" : "")
            return RouteOption(path: path, title: title, reason: lead + reason, comparison: compare)
        }
    }
}
