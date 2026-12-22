import Foundation

/// Which net is ours, and who stands in it. A goalkeeper lives in the crease
/// for the whole shift, so the crease, not the pads or the shirt, decides.
struct KeeperFinder {
    /// Our own net on the board. nil when the clip does not settle it.
    let ownNet: AttackDirection
    let keepers: Set<UUID>
    /// Who stood nearest to each net, per quarter second. Identities can
    /// change hands in a scramble, so the keeper is also read moment by moment.
    private let posts: [String: [Int: UUID]]
    /// Metres to the nearer net, per quarter second.
    private let range: [UUID: [Int: Double]]
    /// Our attack is away from our own net.
    var attack: AttackDirection {
        switch ownNet { case .left: return .right; case .right: return .left; default: return .unknown }
    }

    private static func metres(_ p: CGPoint, left: Bool) -> Double {
        RinkGeometry.metres(p.x - (left ? RinkGeometry.goalLine : 1-RinkGeometry.goalLine), p.y-0.5)
    }

    init(play: RinkPlay, attack known: AttackDirection = .unknown, reliable: (Double) -> Bool) {
        struct Seen { let id: UUID, time: Double, role: RinkRole, left: Double, right: Double }
        var seen: [Seen] = []
        for token in play.tokens where [.teammate, .opponent, .unknown].contains(token.role) {
            for s in token.samples where s.detected == true {
                guard let p = s.point, reliable(s.time) else { continue }
                seen.append(Seen(id:token.id, time:s.time, role:token.role,
                                 left:Self.metres(p,left:true), right:Self.metres(p,left:false)))
            }
        }
        func moments(_ role: RinkRole, left: Bool) -> Int {
            Set(seen.filter { $0.role == role && (left ? $0.left : $0.right) < 2.4 }.map { Int(($0.time*4).rounded()) }).count
        }
        let ours = (moments(.teammate,left:true) + moments(.opponent,left:false),
                    moments(.teammate,left:false) + moments(.opponent,left:true))
        var net = AttackDirection.unknown
        if max(ours.0,ours.1) >= 10 {
            if ours.0*2 >= ours.1*3 { net = .left } else if ours.1*2 >= ours.0*3 { net = .right }
        }
        if net == .unknown {
            switch known { case .right: net = .left; case .left: net = .right; default: break }
        }
        ownNet = net

        // At each instant one player per team and net can be the keeper.
        var closest: [String: Seen] = [:]
        for s in seen where s.role != .unknown {
            for left in [true, false] {
                let ownEnd = (net == .left) == left
                if net != .unknown, (s.role == .teammate) != ownEnd { continue }
                let d = left ? s.left : s.right
                guard d < 3.4 else { continue }
                let key = "\(s.role.rawValue)\(left)\(Int((s.time*4).rounded()))"
                if let other = closest[key], (left ? other.left : other.right) <= d { continue }
                closest[key] = s
            }
        }
        var nearest: [String: [Int: UUID]] = [:]
        for s in closest.values where net != .unknown {
            let left = s.left < s.right
            guard min(s.left,s.right) < 2.8 else { continue }
            nearest["\(s.role.rawValue)\(left)",default:[:]][Int((s.time*4).rounded())] = s.id
        }
        posts = nearest
        var metres: [UUID: [Int: Double]] = [:]
        for s in seen { metres[s.id,default:[:]][Int((s.time*4).rounded())] = min(s.left,s.right) }
        range = metres
        var wins: [UUID: Int] = [:]
        for s in closest.values { wins[s.id, default: 0] += 1 }
        let totals = Dictionary(grouping:seen, by:\.id).mapValues(\.count)
        keepers = Set(wins.compactMap { id, n in
            let all = totals[id] ?? 0
            // Without a known net, ask for a long stay before naming anybody.
            let needed = net == .unknown ? 12 : 2
            return n >= needed && n*100 >= all*(net == .unknown ? 85 : 60) ? id : nil
        })
    }

    /// The players tending a net around this moment.
    func tending(at time: Double) -> Set<UUID> {
        let now = Int((time*4).rounded())
        var result = Set<UUID>()
        for post in posts.values {
            var votes: [UUID: Int] = [:]
            for k in (now-10)...(now+10) { if let id = post[k] { votes[id,default:0] += 1 } }
            if let best = votes.max(by:{ $0.value == $1.value ? $0.key.uuidString < $1.key.uuidString : $0.value < $1.value }),
               best.value >= 5 { result.insert(best.key) }
        }
        return result
    }

    /// Votes look a few seconds ahead. A skater on the way to the crease is
    /// not a goalkeeper yet, nor is one who has left it.
    private func away(_ id: UUID, at time: Double) -> Bool {
        let now = Int((time*4).rounded())
        guard let track = range[id], let d = [0,-1,1,-2,2].lazy.compactMap({ track[now+$0] }).first else { return false }
        return d > 5
    }

    /// The same players with the goalkeepers of this moment marked. A mark
    /// set by hand always stands.
    func marking(_ play: RinkPlay, at time: Double, ids: (UUID) -> [UUID] = { [$0] }, manual: Set<UUID> = []) -> RinkPlay {
        let now = Set(tending(at:time).filter { !away($0,at:time) }.flatMap(ids))
        let lasting = Set(keepers.filter { !away($0,at:time) }.flatMap(ids))
        let tended = Set(play.tokens.filter { now.contains($0.id) }.map(\.role))
        var result = play
        for i in result.tokens.indices {
            let token = result.tokens[i]
            guard token.role == .teammate || token.role == .opponent, !manual.contains(token.id) else { continue }
            // Somebody else is in the crease now: not a goalkeeper after all.
            result.tokens[i].keeper = now.contains(token.id) || (!tended.contains(token.role) && lasting.contains(token.id)) ? true : nil
        }
        return result
    }

    func marking(_ play: RinkPlay) -> RinkPlay {
        var result = play
        for i in result.tokens.indices where result.tokens[i].keeper == nil && keepers.contains(result.tokens[i].id) {
            result.tokens[i].keeper = true
        }
        return result
    }
}

/// A clip that shows a line-up, handshakes or warm-up instead of play.
enum ClipScene: String, Codable { case play = "比赛回合", other = "非比赛画面" }

enum SceneJudge {
    /// Skaters on the ice through the clip. Benches are outside the boards and
    /// officials are not counted.
    static func crowd(_ play: RinkPlay, start: Double, end: Double, reliable: (Double) -> Bool) -> [Int] {
        stride(from:start+0.25, to:end, by:0.5).compactMap { t in
            guard reliable(t) else { return nil }
            return play.tokens.filter { token in
                [.teammate, .opponent, .unknown, .focus].contains(token.role)
                    && token.position(at:t,proposed:false)?.point.map(RinkBoard.onSurface) == true
            }.count
        }
    }
    /// Twelve players are allowed on the ice. A line change can briefly show
    /// more, so only a crowd that lasts is taken as something else.
    static func scene(_ counts: [Int]) -> ClipScene? {
        guard counts.count >= 8 else { return nil }
        let middle = counts.sorted()[counts.count/2]
        return middle >= 14 && counts.filter({ $0 >= 13 }).count*10 >= counts.count*6 ? .other : .play
    }
}

/// What one shift shows about our player. Only measured time counts: seconds
/// without a reliable position are reported as missing, never filled in.
struct ShiftStats: Equatable {
    static let columns = 30, rows = 15
    var clipID: UUID
    var start = 0.0, end = 0.0
    var located = 0.0
    /// Seconds in our end, the neutral zone and their end. When the attack
    /// direction is unknown: left, middle and right.
    var zones = [0.0, 0.0, 0.0]
    /// Seconds per cell, turned so that we always attack to the right.
    var heat = [Double](repeating:0,count:Self.columns*Self.rows)
    var attack = AttackDirection.unknown
    /// Read from the goalkeepers rather than set by the reviewer.
    var inferred = false
    var length: Double { end-start }

    init(clipID: UUID, start: Double, end: Double, focus: RinkToken?, attack: AttackDirection,
         inferred: Bool = false, reliable: (Double) -> Bool) {
        self.clipID = clipID
        self.start = start
        self.end = end
        self.attack = attack
        self.inferred = inferred
        guard let samples = focus?.samples else { return }
        for (a,b) in zip(samples,samples.dropFirst()) {
            let dt = b.time-a.time
            guard dt > 0, dt <= 0.5, b.breakBefore != true, var p = a.point, var q = b.point,
                  reliable(a.time), reliable(b.time) else { continue }
            if attack == .left { p = CGPoint(x:1-p.x,y:1-p.y); q = CGPoint(x:1-q.x,y:1-q.y) }
            let x = (p.x+q.x)/2, y = (p.y+q.y)/2
            located += dt
            zones[x < RinkGeometry.blueLine ? 0 : x > 1-RinkGeometry.blueLine ? 2 : 1] += dt
            let c = min(Self.columns-1,max(0,Int(x*CGFloat(Self.columns))))
            let r = min(Self.rows-1,max(0,Int(y*CGFloat(Self.rows))))
            heat[r*Self.columns+c] += dt
        }
    }
}

extension Match {
    /// The rig solved for another clip of the same recording. One tripod
    /// position serves the whole file.
    func knownRig(_ source: UUID, except clip: UUID? = nil) -> RinkRig? {
        clips.lazy.filter { $0.sourceID == source && $0.id != clip }.compactMap { $0.board.coverage?.rig }.first
    }
}

/// Everything the board, the summary and the scene check read from one clip.
struct ClipReading {
    let play: RinkPlay
    let timeline: IceTimeline
    let finder: KeeperFinder

    init(clip: Highlight, color: JerseyColor, defaultAttack: AttackDirection, demo: Bool) {
        let depth = clip.board.cameraViewport(boxes:clip.boxes,start:clip.start,end:clip.end,color:color)
        let map = IceTimeline(board:clip.board,depth:depth)
        let raw = clip.board.onIce(boxes:clip.boxes,start:clip.start,end:clip.end,color:color,timeline:map,demo:demo)
        let set = clip.board.review?.direction ?? .unknown
        let steady = SteadyPlay(play:raw) { demo || map.hasReliableGeometry(at:$0) }
        finder = KeeperFinder(play:steady.play,attack:set == .unknown ? defaultAttack : set) { demo || map.hasReliableGeometry(at:$0) }
        timeline = map
        play = steady.marking(raw,keepers:finder.keepers)
    }

    func scene(_ clip: Highlight) -> ClipScene? {
        SceneJudge.scene(SceneJudge.crowd(play,start:clip.start,end:clip.end) { timeline.hasReliableGeometry(at:$0) })
    }

    func stats(_ clip: Highlight, defaultAttack: AttackDirection, demo: Bool) -> ShiftStats {
        let set = clip.board.review?.direction ?? .unknown
        let attack = set != .unknown ? set : finder.attack != .unknown ? finder.attack : defaultAttack
        return ShiftStats(clipID:clip.id,start:clip.start,end:clip.end,
                          focus:play.tokens.first { $0.role == .focus },attack:attack,
                          inferred:set == .unknown && finder.attack != .unknown) { demo || timeline.hasReliableGeometry(at:$0) }
    }
}
