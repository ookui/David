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
    var assessment: StageAssessment?
    var reliableIce = true
    var isFilm = false
    var actions: [TacticalAction] = []
    var breaks: [Double] = []
    var phaseState: RinkPossession?
    var phaseTitle: String?

    func action(at time: Double) -> TacticalAction? {
        actions.filter { FilmRoute.visible(anchor:$0.time,at:time,breaks:breaks) }
            .min { abs($0.time-time) < abs($1.time-time) }
    }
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
    var title: String { phaseTitle ?? assessment?.judgment.rawValue ?? selection?.title ?? "先观察站位" }
    var reason: String { selection?.reason ?? assessment?.cue ?? "核对站位和可见冰区。" }
    var comparison: String { selection?.comparison ?? assessment?.basis ?? "仅显示已记录的滑行路线。" }

    var canReview: Bool {
        reliableIce && (assessment.map { $0.judgment != .check } ?? !options.isEmpty)
    }

    func accepts(_ index: Int) -> Bool {
        options.indices.contains(index) || (index == -1 && assessment != nil && canReview)
    }

    func select(_ index: Int) -> ReviewStage {
        var copy = self
        if accepts(index) { copy.choice = index }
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
                        tasks: [Int: AttackTask] = [:],
                        splits: [Double] = [],
                        reliable: ((Double) -> Bool)? = nil,
                        videoPoint: ((Double, CGPoint) -> CGPoint?)? = nil,
                        canDisplay: ((Double, CGPoint) -> Bool)? = nil) -> [ReviewStage] {
        guard start.isFinite, end.isFinite, start >= 0, end > start,
              let focus = play.tokens.first(where: { $0.role == .focus }) else { return [] }
        let region = visible.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !region.isEmpty else { return [] }
        var segments = phases(focus.samples, within:start...end)
        // Apply user-marked turnovers after automatic splitting. The rest of
        // the shift and its decisions must not move when one stage changes.
        for cut in splits.sorted() {
            guard let i = segments.firstIndex(where: { $0.frames[0].time < cut && $0.frames.last!.time > cut }),
                  let k = segments[i].frames.firstIndex(where: { abs($0.time-cut) < 0.001 }),
                  k > 0, k < segments[i].frames.count-1 else { continue }
            let f = segments[i].frames
            let a = Run(frames:Array(f[...k]),leadIn:segments[i].leadIn)
            let b = Run(frames:Array(f[k...]),leadIn:f[..<k].last(where: { cut-$0.time >= 0.35 })?.point)
            if min(a.duration,b.duration) >= minimumStage { segments.replaceSubrange(i...i,with:[a,b]) }
        }
        return segments.enumerated().map { offset, segment in
            let frames = segment.frames
            let now = frames[0].time
            let actual = frames.map(\.point)
            let id = offset + 1
            let trusted = reliable.map { check in frames.allSatisfy { check($0.time) } } ?? true
            let scene = Scene(play: play, frames: frames, possession: possessions[id] ?? possession,
                              direction: direction, visible: region, task: tasks[id] ?? .unknown)
            let assessment = scene.assess(run: segment, reliable: trusted, videoPoint: videoPoint)
            let routes = assessment.judgment == .adjust ? scene.paths(run: segment, canDisplay: canDisplay) : []
            var stage = ReviewStage(id: id, start: now, end: frames.last!.time,
                                    times: frames.map(\.time), actual: actual,
                                    observation: trusted ? scene.describe(actual) : "冰面定位不稳定，白板仅示意相对站位。",
                                    options: routes)
            stage.assessment = assessment
            stage.reliableIce = trusted
            return stage
        }
    }

    // A missed observation, hidden player or calibration change is a hard cut.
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
        let duration = runs.reduce(0.0) { $0 + $1.duration }
        let target = max(duration >= 2 ? 2 : 1, Int(ceil(duration / 3.3)))
        while runs.count < target || runs.contains(where: { $0.duration > 5.5 }) {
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
            guard (0.28...0.72).contains(progress), middle.time - f[0].time >= minimumStage, f.last!.time - middle.time >= minimumStage else { continue }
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
        let task: AttackTask
        let early: CGPoint
        let earlyTime: Double
        let reference: CGPoint?
        let partnerMotion: (start: CGPoint, after: CGPoint)?
        let earlyOpponents: [CGPoint]

        init(play: RinkPlay, frames: [Frame], possession: RinkPossession,
             direction: AttackDirection, visible: CGRect, task: AttackTask) {
            self.possession = possession.side
            self.phase = possession
            self.direction = direction
            self.visible = visible
            let start = frames[0].point
            origin = start
            self.task = task
            let decision = frames[0].time
            let firstMoves = frames.last(where: { $0.time - decision <= 0.85 }) ?? frames[0]
            early = firstMoves.point
            earlyTime = firstMoves.time
            let tokens = play.tokens.filter { token in
                token.role != .focus && (token.samples.first?.time ?? .infinity) <= frames.last!.time &&
                    (token.samples.last?.time ?? -.infinity) >= decision - 0.60
            }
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

            // Compare the same teammate at both instants. A new identity or a
            // reappearance after an occlusion cannot serve as a moving reference.
            let puckAtStart = initial.first { $0.0 == .puck }?.1
            let nearby = initial.filter { $0.0 == .teammate }
            let partner: CGPoint?
            if let puckAtStart {
                let nearPuck = nearby.filter { gap($0.1,puckAtStart) < 0.14 }
                partner = nearPuck.count == 1 ? nearPuck[0].1 : nil
            } else {
                partner = nearby.first?.1
            }
            reference = partner
            var movement: (CGPoint, CGPoint)?
            if let partner, let mate = tokens.first(where: {
                $0.role == .teammate && $0.position(at:decision,proposed:false,causal:true)?.point == partner
            }), let first = mate.position(at:decision,proposed:false,causal:true),
               let last = mate.position(at:firstMoves.time,proposed:false,causal:true), let q = last.point,
               first.registration == last.registration, last.time - first.time > 0.25 {
                var previous = first
                var continuous = true
                for s in mate.samples where s.time > first.time && s.time <= last.time {
                    if s.breakBefore == true || s.point == nil || s.registration != first.registration ||
                        s.time - previous.time > previous.maxGap(for:.teammate) { continuous = false; break }
                    previous = s
                }
                if continuous { movement = (partner,q) }
            }
            partnerMotion = movement
            earlyOpponents = tokens.filter { $0.role == .opponent }.compactMap {
                $0.position(at:firstMoves.time,proposed:false,causal:true)?.point
            }
            // Rank routes from information at the decision frame. Later tracks
            // only veto a collision in this replay, never imply puck ownership.
            guard possession != .unknown, direction != .unknown else { avoid = []; return }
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
            var feasible: [(score: Double, path: [CGPoint])] = []
            for i in 0..<16 {
                let theta = Double(i) * .pi / 8
                let dx = cos(theta), dy = sin(theta)
                for scale in [1.0, 0.58] {
                    let reach = span * scale
                    for bend in [0.0, -0.13, 0.13] {
                        let path = progress.map { t -> CGPoint in
                            let arc = 4 * bend * t * (1 - t)
                            return CGPoint(x: origin.x + reach * (dx * t - dy * arc) / RinkGeometry.aspect,
                                           y: origin.y + reach * (dy * t + dx * arc))
                        }
                        guard fitsTask(path), feasiblePath(path) else { continue }
                        let value = score(path, lead: run.leadIn) - 0.08 * abs(bend)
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
                let option = explain(path)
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
                if possession == .home && task != .carry {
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

        private var sign: CGFloat { direction == .right ? 1 : -1 }

        private var ownGoal: CGPoint {
            CGPoint(x: direction == .right ? RinkGeometry.goalLine : 1 - RinkGeometry.goalLine, y: 0.5)
        }

        /// A marked puck is the priority. Otherwise use the visible goal-side
        /// threat as a conditional reference, never as a presumed carrier.
        private var threat: CGPoint? {
            puck ?? opponents.min { gap($0, ownGoal) < gap($1, ownGoal) }
        }

        private func cover(from position: CGPoint) -> CGPoint? {
            guard possession == .away, direction != .unknown, let danger = threat else { return nil }
            let vector = offset(ownGoal, danger)
            if vector.x * sign < 0.12 {
                return CGPoint(x: ownGoal.x + sign * 0.048, y: danger.y < 0.5 ? 0.44 : 0.56)
            }
            // Project onto the shooting lane, staying goal-side of the threat.
            // Never pull a defender who is already inside back out to the puck.
            let here = offset(ownGoal, position)
            let d = length(vector)
            let along = (here.x * vector.x + here.y * vector.y) / d
            let f = max(0.07, min(d * 0.84, along)) / d
            return CGPoint(x: ownGoal.x + f * (danger.x-ownGoal.x), y: ownGoal.y + f * (danger.y-ownGoal.y))
        }

        private var cover: CGPoint? { cover(from:origin) }

        private func between(_ rival: CGPoint, _ a: CGPoint, _ b: CGPoint, tolerance: CGFloat) -> Bool {
            let v = offset(a,b), r = offset(a,rival)
            let along = (v.x*r.x + v.y*r.y) / max(1e-9,v.x*v.x + v.y*v.y)
            return (0.06...0.94).contains(along) && clearance(a,b,from:rival,to:rival) < tolerance
        }

        private func laneOpen(_ a: CGPoint, _ b: CGPoint) -> Bool {
            !opponents.contains { between($0,a,b,tolerance:0.055) }
        }

        private func facesPressure(_ dest: CGPoint) -> Bool {
            opponents.contains { rival in
                let v = offset(origin,dest), r = offset(origin,rival)
                // A defender already next to us must not count as a new
                // obstruction if the skater is moving away from that defender.
                return v.x*r.x + v.y*r.y > 0 && clearance(origin,dest,from:rival,to:rival) < 0.055
            }
        }

        private var second: Bool {
            guard let puck else { return false }
            return teammates.contains { gap($0,puck) + 0.04 < gap(origin,puck) }
        }

        /// A useful change must address the specific problem from the first
        /// strides. Maximising open space alone could send the player backwards.
        private func fitsTask(_ path: [CGPoint]) -> Bool {
            guard let dest = path.last, path.count > 1 else { return false }
            let step = path[1]
            switch possession {
            case .home:
                guard (dest.x-origin.x)*sign >= -0.012 else { return false }
                if task == .carry {
                    return (dest.x-origin.x)*sign > 0.01 && !facesPressure(dest)
                }
                guard let mate = reference else { return false }
                let width = abs(dest.y - mate.y)
                return gap(dest,mate) > 0.115 && laneOpen(dest,mate) &&
                    (width > min(0.14,abs(origin.y-mate.y) + 0.025) ||
                     (!laneOpen(origin,mate) && width > 0.06))
            case .away:
                guard let target = cover else { return false }
                return gap(dest,cover(from:dest) ?? target) + 0.02 < gap(origin,target) &&
                    gap(step,target) <= gap(origin,target) && (dest.x-origin.x)*sign <= 0.012
            case .loose:
                guard let puck else { return false }
                let ideal = second ? 0.20 : 0.09
                return abs(gap(dest,puck)-ideal) + 0.018 < abs(gap(origin,puck)-ideal) &&
                    (!second || teammates.allSatisfy { gap(dest,$0) > 0.09 })
            default: return false
            }
        }

        private func score(_ path: [CGPoint], lead: CGPoint?) -> Double {
            let end = path.last!
            let free = others.map { gap(end, $0) }.min() ?? 0.3
            let edge = min(end.y, 1 - end.y, end.x * RinkGeometry.aspect, (1 - end.x) * RinkGeometry.aspect)
            var value = 0.6 * min(0.22, free) + 0.65 * min(0.13, edge)
            if let lead, gap(lead, origin) > 0.009 {
                let a = offset(lead, origin), b = offset(origin, path[1])
                value += 0.07 * (a.x * b.x + a.y * b.y) / max(1e-9, length(a) * length(b))
            }
            if let target = cover(from:end) {
                value -= (phase == .lost ? 2.3 : 1.65) * gap(end, target)
            } else if possession == .loose, let puck {
                value -= 1.25 * abs(gap(end, puck) - (second ? 0.20 : 0.09))
            } else if possession == .home {
                if task == .support, let team = reference {
                    value -= 0.52 * abs(gap(end, team) - 0.32)
                    value += 0.6 * min(0.19, abs(end.y - team.y))
                }
                value += sign * (end.x - origin.x) * (phase == .gained ? 1.45 : 1.10)
            }
            return value
        }

        /// Even without a rink calibration, a straight passing lane projects
        /// to a line in the same frame. Only discuss visible alignment. Do not
        /// infer distance, direction, possession, or an ice destination here.
        private func screenLanes(start: Double, videoPoint: (Double, CGPoint) -> CGPoint?) -> StageAssessment? {
            guard possession == .home, task == .support, let partner = partnerMotion,
                  let a = videoPoint(start,origin), let b = videoPoint(start,partner.start),
                  let c = videoPoint(earlyTime,early), let d = videoPoint(earlyTime,partner.after),
                  gap(a,b) > 0.09, gap(c,d) > 0.09 else { return nil }
            let before = opponents.compactMap { videoPoint(start,$0) }
            let after = earlyOpponents.compactMap { videoPoint(earlyTime,$0) }
            let blocked = after.contains { between($0,c,d,tolerance:0.031) }
            let wasBlocked = before.contains { between($0,a,b,tolerance:0.031) }
            if blocked {
                let action = wasBlocked ? "起步前后都有对手位于你和队友的连线上。" : "起步后有对手位于你和队友的连线上。"
                return StageAssessment(.check,action + "如果这名队友准备传球，直传有被截的风险。","回看能否先向防守人侧面移动，露出杆面。")
            }
            if wasBlocked && !after.isEmpty {
                return StageAssessment(.check,"起步时你和队友之间有对手，随后画面中这条连线上没有标出的对手。","若是这名队友持球，回看他抬头时你的杆面是否已经露出来。")
            }
            if !before.isEmpty && !after.isEmpty {
                return StageAssessment(.check,"起步前后，画面中标出的对手都没有站在你和这名队友的连线上。","如果他正准备传球，回看自己的杆面是否可见，对手能否伸杆拦截。")
            }
            return nil
        }

        func assess(run: Run, reliable: Bool, videoPoint: ((Double, CGPoint) -> CGPoint?)?) -> StageAssessment {
            guard phase != .unknown else {
                return StageAssessment(.check,"轨迹能显示球员怎么滑，无法据此判断哪一方刚拿到球。","在上方选择这段开始时的场上状态。")
            }
            guard direction != .unknown else {
                return StageAssessment(.check,"进攻方向未定，无法区分回防和向前跟进。","先确认本方球门在哪一端。")
            }
            let context = phase == .gained ? "守转攻时，" : (phase == .lost ? "刚丢球时，" : "")
            if possession == .home && task == .unknown {
                return StageAssessment(.check,context + "持球推进和无球接应的判断标准不同。","请确认目标球员在这次进攻中是否持球。")
            }
            guard reliable else {
                if let videoPoint, let observation = screenLanes(start:run.frames[0].time,videoPoint:videoPoint) {
                    return observation
                }
                let hint: String
                switch phase {
                case .gained, .home:
                    hint = task == .carry ? "看拿球时正面有没有人逼抢，侧面有没有队友接应。" : "看起步后是否与持球队友错开，能否让他看到接球的杆面。"
                case .lost, .away: hint = "看回滑时有没有留在对手与本方球门之间。"
                default: hint = "先看谁更接近冰球，再判断是否该上抢。"
                }
                return StageAssessment(.check,"地标不足，无法把镜头移动和球员的冰上位移可靠分开。",hint + "固定机位可在白板齿轮菜单校准冰面。")
            }
            let forward = (early.x-origin.x)*sign
            guard run.frames.count >= 3, run.frames.contains(where: { (0.40...0.85).contains($0.time-run.frames[0].time) }) else {
                return StageAssessment(.check,"起步阶段缺少连续的冰刀位置。","先核对目标球员的追踪。")
            }
            if possession == .home {
                if task == .carry {
                    if let puck, gap(puck,origin) > 0.16 {
                        return StageAssessment(.check,"标出的冰球离目标球员较远，与本人持球的标注不符。","核对冰球位置和起步时的持球人。")
                    }
                    guard !opponents.isEmpty else {
                        return StageAssessment(.check,"看不到防守人的位置，无法判断持球方向是否合适。","在白板补上第一名防守人。")
                    }
                    if facesPressure(early), gap(origin,early) > 0.025 {
                        return StageAssessment(.adjust,context + "带球起步朝向对手原来的封堵位置，容易被伸杆干扰。","先看防守人的杆位，侧移避开正面压力。")
                    }
                    if forward > 0.014 && !facesPressure(early) {
                        return StageAssessment(.keep,context + "持球向前，起步线路避开了已标出的防守人。","保留这个方向，再看有没有队友从侧面跟进。")
                    }
                    return StageAssessment(.check,"起步没有明显向前。护球和等队友跟上也可能需要减速。","回看接球时身体朝向和对手的杆位。")
                }
                guard let partner = partnerMotion else {
                    if puck != nil && reference == nil {
                        return StageAssessment(.check,"冰球旁没有唯一可辨认的队友，无法确定接应对象。","核对冰球位置和附近球员的阵营。")
                    }
                    return StageAssessment(.check,"起步前后没有连续定位到同一名队友，无法判断接应角度的变化。","核对队友阵营和位置，可在白板补标冰球。")
                }
                let width = abs(early.y - partner.after.y)
                let before = abs(origin.y - partner.start.y)
                let after = gap(early,partner.after)
                let blocked = earlyOpponents.contains { between($0,early,partner.after,tolerance:0.047) }
                if after < 0.115 || (after < 0.46 && width < 0.075 && before > width + 0.04) {
                    return StageAssessment(.adjust,context + "起步后与队友挤到同一条线路上，一名防守人就可能兼顾两人。","先向侧面错开，再跟进接应，让队友多一个出球角度。")
                }
                if blocked && after < 0.70 {
                    if puck == nil && teammates.count > 1 {
                        return StageAssessment(.check,context + "你和最近的队友之间有防守人，其他队友也在画面中。","在白板标出冰球，核对你在接应哪名队友。")
                    }
                    return StageAssessment(.adjust,context + "起步后你和队友之间有防守人。若他准备传给你，直传容易被截。","先横移到防守人一侧，让传球线离开他的杆位。")
                }
                if width > 0.10 && after < 0.64 && (width > before + 0.025 || forward > 0.014) {
                    return StageAssessment(.keep,context + "前几步与队友保持了横向间隔，给侧向接应留出了角度。","保留这个间隔，接球前回头看防守人。")
                }
                return StageAssessment(.check,context + "仅凭与一名队友的间距，看不出是否错过接球机会。","回看持球队员抬头时，自己是否在他能传到的一侧。")
            }
            if let target = cover {
                let source = puck == nil ? "以画面中离本方球门最近的对手为参照，" : "以冰球的起始位置为参照，"
                let remaining = gap(early,cover(from:early) ?? target)
                let change = remaining - gap(origin,target)
                if remaining > 0.065 && (change > 0.025 || (gap(origin,target) > 0.15 && change > -0.012)) {
                    return StageAssessment(.adjust,context + source + "前几步未能收住通往门前的线路。若由你保护中路，对手会有向内切入的空间。","先保护门前的传射线路，再判断是否上抢。")
                }
                if change < -0.022 || remaining <= 0.065 {
                    return StageAssessment(.keep,context + source + "前几步靠近或守住了门前的封堵位置，能限制对手从中路接近球门。","继续保持内侧位置，转头检查身后的接应人。")
                }
                return StageAssessment(.check,source + "起步后对门前线路的保护没有明显变化。","确认自己负责上抢还是保护门前。")
            }
            if possession == .loose, let puck {
                let delta = gap(early,puck) - gap(origin,puck)
                if second && gap(early,puck) < 0.12 && delta < -0.02 {
                    return StageAssessment(.adjust,"已有队友更接近球，你也滑向同一点，球弹到外侧时可能没人接应。","与上抢的队友错开，准备接第二点。")
                }
                if !second && delta < -0.03 {
                    return StageAssessment(.keep,"起步靠近了争抢点，画面中没有队友明显比你更靠近球。","接近时看对手杆位，准备把球拨给队友。")
                }
                return StageAssessment(.check,"球权未定，冰球反弹方向会改变上抢时机。","先看冰球的下一次移动。")
            }
            return StageAssessment(.check, possession == .loose ? "没有标出争抢点。" : "没有标出冰球或对手，无法判断回防线路。",
                                   "在白板上标出冰球或关键球员，再看起步方向。")
        }

        private func explain(_ path: [CGPoint]) -> RouteOption {
            let dest = path.last!
            let title: String, reason: String
            if possession == .away {
                title = "保护门前"
                reason = "沿这条线回滑能缩小门前的空当。若队友已补位，先确认分工。"
            } else if possession == .loose {
                title = "接应第二点"
                reason = "给先到球旁的队友留出转身空间，同时照顾可能弹出的球。"
            } else if task == .carry {
                title = "避开正面压力"
                reason = "从防守人侧面推进，避免把球直接带向他的杆位。"
            } else {
                title = "拉开接应"
                reason = "和起点的队友错开，让开已标出对手的封堵位置。先确认持球队员能看到你。"
            }
            let action = heading(origin,dest) + "，" + title + "。"
            return RouteOption(path:path,title:title,reason:reason,comparison:action)
        }
    }
}
