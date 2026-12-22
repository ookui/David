import Foundation

/// The people on the whiteboard, joined over short losses of sight.
///
/// The detector loses a skater for a sample or two behind another player and
/// sometimes gives them a new identity afterwards. On the ice, in metres,
/// that is easy to settle: nobody covers more than a few metres in a second.
/// Joined passages are drawn fainter and are used only for the board. The
/// analysis and the AI keep reading the measured positions.
struct SteadyPlay {
    private(set) var play: RinkPlay
    /// Detector identities behind each person shown, for edits.
    private(set) var members: [UUID: [UUID]] = [:]
    /// When each person was really seen.
    private var seen: [UUID: [ClosedRange<Double>]] = [:]
    /// Whoever is there when the clip opens does not fade in.
    private var opening = -Double.infinity

    static let bridge = 2.5
    static let keeperBridge = 9.0
    static let fade = 0.5
    private static let people: [RinkRole] = [.teammate, .opponent, .unknown, .referee]

    init() { play = RinkPlay() }

    private struct Piece {
        let token: Int
        let role: RinkRole
        var samples: [RinkSample]
        var points: [SIMD2<Double>]
        /// The reviewer hid this person here; nothing may continue the path.
        var closed = false
        var start: Double { samples[0].time }
        var end: Double { samples[samples.count-1].time }
        func velocity(atEnd: Bool) -> SIMD2<Double> {
            guard points.count >= 3 else { return .zero }
            let near = atEnd ? points.count-1 : 0
            let anchor = samples[near].time
            guard let far = (atEnd ? Array(points.indices.reversed()) : Array(points.indices))
                .last(where: { abs(samples[$0].time-anchor) <= 0.8 }), far != near else { return .zero }
            let v = (points[near]-points[far]) / (samples[near].time-samples[far].time)
            let speed = SteadyPlay.length(v)
            return speed > 7 ? v*(7/speed) : v
        }
    }

    private static func metres(_ p: CGPoint) -> SIMD2<Double> {
        SIMD2(Double(p.x)*RinkGeometry.lengthMetres, Double(p.y)*RinkGeometry.widthMetres)
    }
    private static func length(_ v: SIMD2<Double>) -> Double { (v.x*v.x + v.y*v.y).squareRoot() }
    /// Which net somebody stands at, if any.
    private static func net(_ p: SIMD2<Double>) -> Int? {
        let x = Double(RinkGeometry.goalLine)*RinkGeometry.lengthMetres, y = RinkGeometry.widthMetres/2
        if length(p-SIMD2(x,y)) < 3 { return 0 }
        if length(p-SIMD2(RinkGeometry.lengthMetres-x,y)) < 3 { return 1 }
        return nil
    }

    /// - corrected: identities whose side was set by hand; that side wins.
    init(play source: RinkPlay, corrected: Set<UUID> = [], reliable: (Double) -> Bool) {
        var pieces: [Piece] = []
        for (k, token) in source.tokens.enumerated() where Self.people.contains(token.role) {
            var open: Piece?
            for s in token.samples {
                guard let p = s.point, reliable(s.time) else {
                    if s.point == nil, s.detected != true { open?.closed = true }
                    if let piece = open { pieces.append(piece) }
                    open = nil
                    continue
                }
                let m = Self.metres(p)
                if var piece = open, let last = piece.samples.last, s.breakBefore != true,
                   s.time-last.time <= last.maxGap(for:token.role)+1e-6,
                   Self.length(m-piece.points[piece.points.count-1]) <= 1.5+10*(s.time-last.time) {
                    piece.samples.append(s); piece.points.append(m)
                    open = piece
                } else {
                    if let piece = open { pieces.append(piece) }
                    open = Piece(token:k,role:token.role,samples:[s],points:[m])
                }
            }
            if let piece = open { pieces.append(piece) }
        }

        // Join the end of one piece to the start of a later one.
        struct Link { let from, to: Int; let cost: Double }
        var links: [Link] = []
        for (i,a) in pieces.enumerated() where !a.closed {
            let from = a.points[a.points.count-1], v = a.velocity(atEnd:true)
            for (j,b) in pieces.enumerated() where i != j {
                let gap = b.start-a.end
                guard gap > 0.001, gap <= Self.keeperBridge else { continue }
                let to = b.points[0], moved = Self.length(to-from)
                let same = a.token == b.token
                var roles = 0.0
                if a.role != b.role {
                    if a.role == .unknown || b.role == .unknown { roles = 0.5 }
                    // One or two misread shirts in the middle of a path.
                    else if min(a.samples.count,b.samples.count) <= 3, gap <= 0.6, moved < 1.2 { roles = 0.9 }
                    else { continue }
                }
                let post = Self.net(from)
                if gap > Self.bridge {
                    // Only a goalkeeper stays put unseen for this long.
                    guard let post, post == Self.net(to), a.role == b.role, moved < 2.2,
                          min(a.samples.count,b.samples.count) >= 3 else { continue }
                }
                let back = b.velocity(atEnd:false), reach = min(gap,0.8)
                let ahead = Self.length(to-(from+v*reach)), behind = Self.length((to-back*reach)-from)
                let error = min(moved,ahead,behind)
                guard moved <= 1.5+7.5*gap, error <= (same ? 2.2 : 1.4)+1.7*min(gap,2) else { continue }
                links.append(Link(from:i,to:j,cost:error/(1+gap)+0.45*gap+roles-(same ? 1.2 : 0)))
            }
        }
        var next = [Int](repeating:-1,count:pieces.count), taken = [Bool](repeating:false,count:pieces.count)
        for link in links.sorted(by:{ $0.cost < $1.cost }) where next[link.from] < 0 && !taken[link.to] {
            next[link.from] = link.to
            taken[link.to] = true
        }
        var chains: [[Int]] = []
        for i in pieces.indices where !taken[i] {
            var chain = [i]
            while next[chain[chain.count-1]] >= 0 { chain.append(next[chain[chain.count-1]]) }
            chains.append(chain)
        }

        // A dot that lives for a blink is noise more often than a player.
        let from = source.tokens.compactMap { $0.samples.first?.time }.min() ?? 0
        let until = source.tokens.compactMap { $0.samples.last?.time }.max() ?? 0
        opening = from+0.3
        if until-from > 3 {
            chains.removeAll { chain in
                chain.reduce(0) { $0 + pieces[$1].samples.count } <= 3 &&
                    !chain.contains { corrected.contains(source.tokens[pieces[$0].token].id) }
            }
        }

        // One person followed twice: drop the short copy.
        func place(_ chain: [Int], _ time: Double) -> SIMD2<Double>? {
            for k in chain {
                let p = pieces[k]
                guard time >= p.start-0.13, time <= p.end+0.13 else { continue }
                let i = p.samples.indices.min { abs(p.samples[$0].time-time) < abs(p.samples[$1].time-time) }!
                return p.points[i]
            }
            return nil
        }
        func side(_ chain: [Int]) -> RinkRole {
            if let k = chain.first(where:{ corrected.contains(source.tokens[pieces[$0].token].id) }) { return pieces[k].role }
            var votes: [RinkRole: Int] = [:]
            for k in chain { votes[pieces[k].role,default:0] += pieces[k].samples.count }
            let total = votes.values.reduce(0,+)
            if let n = votes[.referee], n*2 >= total { return .referee }
            let us = votes[.teammate] ?? 0, them = votes[.opponent] ?? 0
            guard max(us,them)*3 >= total else { return .unknown }
            return us >= them ? .teammate : .opponent
        }
        var roles = chains.map(side)
        let counts = chains.map { $0.reduce(0) { $0 + pieces[$1].samples.count } }
        var drop = Set<Int>()
        for i in chains.indices where counts[i] <= 12 {
            for j in chains.indices where j != i && !drop.contains(j) && counts[j] > counts[i] {
                guard roles[i] == roles[j] || roles[i] == .unknown || roles[j] == .unknown else { continue }
                var close = 0
                for k in chains[i] { for (n,s) in pieces[k].samples.enumerated() {
                    if let q = place(chains[j],s.time), Self.length(q-pieces[k].points[n]) < 0.8 { close += 1 }
                } }
                if close*10 >= counts[i]*7 { drop.insert(i); break }
            }
        }

        play = source
        play.tokens.removeAll { Self.people.contains($0.role) }
        var used = Set<UUID>()
        for (n,chain) in chains.enumerated() where !drop.contains(n) {
            let ids = chain.map { source.tokens[pieces[$0].token].id }
            // Keep the identity of the longest part, so that a selection holds.
            let main = chain.max { pieces[$0].samples.count < pieces[$1].samples.count }!
            var id = source.tokens[pieces[main].token].id
            if used.contains(id) { id = UUID() }
            used.insert(id)
            var token = RinkToken(role:roles[n])
            token.id = id
            token.keeper = chain.lazy.compactMap { source.tokens[pieces[$0].token].keeper }.first
            var ranges: [ClosedRange<Double>] = []
            for (i,k) in chain.enumerated() {
                let piece = pieces[k]
                if i > 0, let a = token.samples.last, let p = a.point, let q = piece.samples[0].point {
                    let gap = piece.start-a.time, steps = max(1,Int((gap/0.25).rounded(.up)))
                    for s in 1..<max(2,steps) where steps > 1 {
                        let f = Double(s)/Double(steps)
                        token.samples.append(RinkSample(time:a.time+gap*f,
                            point:CGPoint(x:p.x+(q.x-p.x)*f,y:p.y+(q.y-p.y)*f),detected:true))
                    }
                }
                ranges.append(piece.start...piece.end)
                token.samples += piece.samples.map { RinkSample(time:$0.time,point:$0.point,detected:true) }
            }
            for i in token.samples.indices.dropLast() where token.samples[i+1].time-token.samples[i].time > 0.39 {
                token.samples[i].bridgedUntil = token.samples[i+1].time
            }
            token.samples = TrackSmoothing.smoothed(token.samples,role:token.role)
            if let last = token.samples.last, !pieces[chain[chain.count-1]].closed {
                // Fade away where last seen instead of switching off.
                for step in [0.5,1.0] {
                    token.samples.append(RinkSample(time:last.time+Self.fade*step,point:last.point,detected:true))
                }
            }
            play.tokens.append(token)
            var unique: [UUID] = []
            for id in ids where !unique.contains(id) { unique.append(id) }
            members[id] = unique
            seen[id] = ranges
        }
        roles.removeAll()
    }

    /// 1 while seen, fainter while joined over a loss, 0 when gone.
    func presence(_ id: UUID, at time: Double) -> Double {
        guard let ranges = seen[id], let first = ranges.first, let last = ranges.last else { return 1 }
        let early = first.lowerBound <= opening
        if time < first.lowerBound { return early && first.lowerBound-time < 0.3 ? 1 : 0 }
        if time >= last.upperBound+0.17 { return max(0,1-(time-last.upperBound-0.17)/(Self.fade-0.17)) }
        let appear = early ? 1 : min(1,0.25+(time-first.lowerBound)/0.3)
        guard let i = ranges.lastIndex(where:{ $0.lowerBound <= time }) else { return appear }
        if time <= ranges[i].upperBound || i+1 >= ranges.count { return appear }
        // A single missed sample is not worth showing.
        guard ranges[i+1].lowerBound-ranges[i].upperBound > 0.6 else { return appear }
        let away = min(time-ranges[i].upperBound,ranges[i+1].lowerBound-time)
        return min(appear,1-0.55*min(1,away/0.35))
    }

    func ids(for id: UUID) -> [UUID] { members[id] ?? [id] }

    /// Goalkeepers read from the joined paths, for every identity they had.
    func marking(_ raw: RinkPlay, keepers: Set<UUID>) -> RinkPlay {
        let all = Set(keepers.flatMap { ids(for:$0) })
        var result = raw
        for i in result.tokens.indices where result.tokens[i].keeper == nil && all.contains(result.tokens[i].id) {
            result.tokens[i].keeper = true
        }
        return result
    }
}
