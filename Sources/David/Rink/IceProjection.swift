import Foundation

/// Landmark observations use the upright image, measured from its top left.
/// Version separately from the player cache so an existing clip gains landmarks.
struct IceCoverage: Codable, Equatable {
    // Version 3 solves the camera itself instead of guessing the visible zone.
    var version = 4
    let start: Double
    let end: Double
    let samples: [IceZoneSample]
    var rig: RinkRig? = nil
    var shape: Double? = nil

    func covers(_ first: Double, _ last: Double) -> Bool {
        version == 4 && start <= first && end >= last && !samples.isEmpty
    }
}

extension IceZone {
    var title: String {
        switch self {
        case .left: return "左区"
        case .right: return "右区"
        case .center: return "中区"
        case .full: return "全场"
        case .unknown: return "区域待定"
        }
    }

    var visibleIce: CGRect {
        switch self {
        case .left: return CGRect(x:0, y:0, width:0.5, height:1)
        case .right: return CGRect(x:0.5, y:0, width:0.5, height:1)
        case .center, .unknown: return CGRect(x:0.23,y:0,width:0.54,height:1)
        case .full: return CGRect(x:0,y:0,width:1,height:1)
        }
    }
}

/// A reversible *estimate*, never measured ice distances. A goal fixes the
/// goal line and the depth midpoint. An oblique blue line is evaluated at
/// each skater's own depth. Neither the leftmost nor rightmost player defines
/// a rink boundary. Right-end footage uses the exact mirror of the left end.
struct IceMap: Codable, Equatable {
    let zone: IceZone
    let goal: CGPoint?
    let blue: IceBlueLine?
    let boards: [Double]?
    let depth: CGRect
    let registration: RinkRegistration?
    private let relative: RelativeIceView?
    /// The solved perspective. It replaces every estimate below.
    let sight: RinkSight?

    init(sample: IceZoneSample?, override: IceZone? = nil,
         depth: CGRect = ShiftDetector.unit, registration: RinkRegistration? = nil,
         relative: RelativeIceView? = nil, sight: RinkSight? = nil) {
        self.sight = registration == nil ? sight : nil
        let kind = override ?? sample?.zone ?? .unknown
        zone = kind
        self.relative = registration == nil ? relative : nil
        let compatible = relative == nil && kind == sample?.zone && (kind == .left || kind == .right)
        goal = compatible ? sample?.goal : nil
        blue = compatible ? sample?.blue : nil
        boards = sample?.boards
        self.depth = depth
        self.registration = registration
    }

    var title: String {
        if let registration { return registration.fixed ? "已校准 · 固定机位" : "已校准 · 当前帧" }
        if sight != nil { return "已定位冰面" }
        if relative != nil { return zone == .unknown ? "相对站位 · 区域待定" : zone.title + " · 相对站位" }
        return zone == .unknown ? "区域待定 · 可指定" : zone.title + " · 估算"
    }

    /// Piecewise linear maps retain off-crop coordinates for a reversible
    /// preview. Values beyond the camera's range have no video counterpart.
    private func transfer(_ t: CGFloat, from a: [CGFloat], to b: [CGFloat]) -> CGFloat? {
        guard t.isFinite, t >= a[0]-1e-7, t <= a[a.count-1]+1e-7 else { return nil }
        for i in 1..<a.count where t <= a[i]+1e-7 {
            let w = a[i]-a[i-1]
            guard w > 1e-8 else { return nil }
            let fraction = min(1,max(0,(t-a[i-1])/w))
            return b[i-1] + fraction * (b[i]-b[i-1])
        }
        return nil
    }

    private func edge(at x: CGFloat) -> CGFloat? {
        guard let boards, boards.count > 1, x.isFinite else { return nil }
        let u = max(0,min(1,x))*CGFloat(boards.count-1)
        let i = min(boards.count-2,Int(u))
        return boards[i] + (boards[i+1]-boards[i])*(u-CGFloat(i))
    }

    private var middle: CGFloat {
        let y = relative?.mid ?? goal?.y ?? depth.midY
        return max(0.12,min(0.88,y))
    }
    private var span: CGFloat { min(1,max(0.26,depth.height)) }
    private var farEdge: CGFloat {
        let plate: CGFloat?
        if let relative { plate = relative.far }
        else { plate = edge(at:0.5) }
        let far = min(middle-0.045, plate ?? (middle-span*0.52))
        return max(middle*0.12,far)
    }

    private func vertical(_ value: CGFloat, inverse: Bool) -> CGFloat? {
        // Compensate the pan before applying the nonlinear depth transform.
        // Moving only the centre/far points would also stretch the near half.
        // Pad the reference view to cover the full range of camera offsets.
        let offset = relative?.shift.y ?? 0
        let pad: CGFloat = relative == nil ? 0 : IceCameraTrack.verticalLimit
        let input: [CGFloat] = [-pad,farEdge,middle,
                                min(1-(1-middle)*0.12,middle+span*0.59),1+pad]
        let ice: [CGFloat] = [0.005,0.025,0.5,0.83,0.95]
        if !inverse { return transfer(value-offset,from:input,to:ice) }
        guard let reference = transfer(value,from:ice,to:input) else { return nil }
        let y = reference+offset
        guard y >= -1e-7, y <= 1+1e-7 else { return nil }
        return min(1,max(0,y))
    }

    private func horizontal(_ p: CGFloat, videoY: CGFloat, iceY: CGFloat, inverse: Bool) -> CGFloat? {
        if let relative {
            let center: CGFloat, width: CGFloat
            switch zone {
            case .left: center = 0.25; width = 0.40
            case .right: center = 0.75; width = 0.40
            case .full: center = 0.50; width = 0.94
            case .center: center = 0.50; width = 0.44
            case .unknown: center = 0.50; width = 0.52
            }
            let start = center - width * (0.5 + relative.shift.x)
            return inverse ? transfer(p,from:[start,start+width],to:[0,1])
                           : transfer(p,from:[0,1],to:[start,start+width])
        }
        // Keep positions inside the rounded boards even in a corner.
        let r = RinkGeometry.cornerRadius
        let dy = max(0,r-min(iceY,1-iceY))
        let margin = 0.012 + (r - sqrt(max(0,r*r-dy*dy))) / RinkGeometry.aspect
        let flip = zone == .right
        func oriented(_ x: CGFloat) -> CGFloat { flip ? 1-x : x }
        var input: [CGFloat] = [0,1], ice: [CGFloat]
        switch zone {
        case .left, .right:
            // In an oblique camera the goal line is slanted like the blue line.
            // Evaluate both at the skater's own depth, so a player near the
            // camera beside the goal is not put behind the goal line.
            let g = RinkGeometry.self
            let rawGoal: CGFloat
            if let goal, let blue {
                rawGoal = oriented(goal.x + CGFloat(blue.slope) * (videoY - goal.y))
            } else {
                rawGoal = goal.map { oriented($0.x) } ?? 0.19
            }
            let net = min(0.78,max(0.045,rawGoal))
            let line = blue.map { oriented(CGFloat($0.x(at:Double(videoY)))) } ?? 1
            let boundary = max(net + 0.12, min(1.8,line))
            // Near the curved corner boards the goal line starts further in.
            let goalLine = max(g.goalLine, margin + 0.004)
            let slope = (g.blueLine - goalLine) / (boundary-net)
            input = [0,net]
            ice = [margin,goalLine]
            if boundary < 0.9999 {
                input.append(boundary)
                ice.append(g.blueLine)
            }
            input.append(1)
            ice.append(min(0.485,goalLine+(1-net)*slope))
        case .full: ice = [margin,1-margin]
        case .center: ice = [0.28,0.72]
        case .unknown: ice = [0.24,0.76]
        }
        let v = oriented(p)
        return (inverse ? transfer(v,from:ice,to:input) : transfer(v,from:input,to:ice)).map(oriented)
    }

    func project(_ p: CGPoint) -> CGPoint? {
        if let registration {
            guard let out = registration.transform?.project(p), RinkBoard.onSurface(out) else { return nil }
            return out
        }
        if let sight { return sight.project(p).flatMap(Self.settled) }
        guard let y = vertical(p.y,inverse:false),
              let x = horizontal(p.x,videoY:p.y,iceY:y,inverse:false) else { return nil }
        return CGPoint(x:x,y:y)
    }

    /// A skate box a few pixels off puts a skater at the far boards slightly
    /// outside them. Bring that back, but never someone on the near bench.
    private static func settled(_ p: CGPoint) -> CGPoint? {
        guard p.x > -0.03, p.x < 1.03, p.y > -0.07, p.y < 1.012 else { return nil }
        let q = CGPoint(x:min(0.994,max(0.006,p.x)), y:min(0.99,max(0.012,p.y)))
        if RinkBoard.onSurface(q) { return q }
        for step in 1...5 {
            let f = 1 - 0.02*CGFloat(step)
            let r = CGPoint(x:0.5+(q.x-0.5)*f, y:0.5+(q.y-0.5)*f)
            if RinkBoard.onSurface(r) { return r }
        }
        return nil
    }

    /// The reversible map also covers the stands so that it can be edited.
    /// A tracked foot there must not be squeezed onto the edge of the rink.
    func projectOnIce(_ p: CGPoint) -> CGPoint? {
        // The skates of somebody close to the camera may be just below the picture.
        guard (0...1).contains(p.x), (0...1.15).contains(p.y) else { return nil }
        if registration == nil && sight == nil && behindBoards(p) { return nil }
        guard let result = project(p), RinkBoard.onSurface(result) else { return nil }
        return result
    }

    private func behindBoards(_ p: CGPoint) -> Bool {
        if let floor = edge(at:p.x) { return p.y < floor + 0.003 }
        // The recorded view can briefly lose the yellow strip. A generous
        // margin accounts for its slope when only a median is available.
        if let relative, let baseline = relative.far {
            return p.y < baseline + relative.shift.y - 0.045
        }
        return false
    }

    /// A named area alone supplies neither an origin nor a scale. Check that
    /// the two anchors are on the correct sides and the goal is on the ice.
    var anchored: Bool {
        if sight != nil { return true }
        guard let goal, let blue, (0...1).contains(goal.x), (0.12...0.88).contains(goal.y),
              projectOnIce(goal) != nil else { return false }
        let span = (blue.x(at:goal.y) - goal.x) * (zone == .right ? -1 : 1)
        return (0.15...1.0).contains(span)
    }

    /// A change of coordinate system is a cut even when the area label
    /// stays the same. In particular, a missing goal switches to a default
    /// depth and a missing blue line changes the length scale.
    fileprivate func continuous(with next: IceMap) -> Bool {
        if sight != nil || next.sight != nil {
            guard let a = sight, let b = next.sight else { return false }
            return a.rig == b.rig && a.pose.near(b.pose)
        }
        if relative != nil || next.relative != nil {
            guard zone == next.zone, let a = relative, let b = next.relative else { return false }
            return abs(a.shift.x-b.shift.x) <= 0.16 && abs(a.shift.y-b.shift.y) <= 0.10
        }
        guard zone == next.zone, (goal == nil) == (next.goal == nil),
              (blue == nil) == (next.blue == nil) else { return false }
        if let a = goal, let b = next.goal,
           hypot(a.x - b.x, a.y - b.y) >= 0.18 || abs(a.y - b.y) > 0.08 { return false }
        if let a = blue, let b = next.blue {
            guard abs(a.x(at:0.7) - b.x(at:0.7)) < 0.18,
                  abs(a.slope - b.slope) < 0.25 else { return false }
            if let p = goal, let q = next.goal {
                let old = abs(a.x(at:p.y) - p.x), new = abs(b.x(at:q.y) - q.x)
                if max(old,new) > 1.25 * min(old,new) { return false }
            }
        }
        // The vertical projection uses the centre of the distant boards.
        // A missing or spurious stripe can move the entire team at once.
        return abs(farEdge - next.farEdge) < 0.08
    }

    func image(_ p: CGPoint) -> CGPoint? {
        if let registration { return registration.imagePoint(for:p) }
        if let sight {
            guard let out = sight.image(p), ShiftDetector.unit.contains(out) else { return nil }
            return out
        }
        guard let y = vertical(p.y,inverse:true),
              let x = horizontal(p.x,videoY:y,iceY:p.y,inverse:true) else { return nil }
        // Never put a suggested skate route in the stands. A known landmark
        // can still be shown on the board when it is outside this camera.
        let p = CGPoint(x:x,y:y)
        return behindBoards(p) ? nil : p
    }
}

struct IceTimeline: Equatable {
    let samples: [IceZoneSample]
    let area: IceZone?
    let depth: CGRect
    let setups: [RinkRegistration]
    /// Index i describes the interval from landmark i to i+1. Compute
    /// boundaries once, independently of the sampling rate of each skater.
    private enum Interval { case cut, estimate, anchored }
    private let intervals: [Interval]
    private let relative: IceCameraTrack?
    private let anchoredView: [Bool]
    private let coverageStart: Double?
    private let coverageEnd: Double?
    let rig: RinkRig?
    private let shape: Double

    init(board: RinkBoard = RinkBoard(), depth: CGRect = ShiftDetector.unit) {
        let ordered = (board.coverage?.samples ?? []).filter { $0.time.isFinite }.sorted { $0.time < $1.time }
        samples = IceCameraTrack.bridge(ordered)
        coverageStart = board.coverage?.start
        coverageEnd = board.coverage?.end
        rig = board.coverage?.rig
        shape = board.coverage?.shape ?? 9.0/16
        area = board.area
        self.depth = depth
        setups = board.calibrations.sorted { $0.time < $1.time }
        // A single weak read can still contain a stabilized goal and line.
        // Accept it only if both independently detected neighbours agree
        // with its interpolated anchors. A projected landmark alone is insufficient.
        let frames = samples
        func supported(_ i: Int) -> Bool {
            let s = frames[i]
            if s.confidence >= 0.75 { return true }
            guard i > 0, i+1 < frames.count, let goal = s.goal, let line = s.blue else { return false }
            let a = frames[i-1], b = frames[i+1]
            guard a.zone == s.zone, b.zone == s.zone, min(a.confidence,b.confidence) >= 0.75,
                  b.time-a.time <= 1.1, let x = a.goal, let y = b.goal, let l = a.blue, let r = b.blue,
                  abs(l.slope-r.slope) < 0.12, hypot(x.x-y.x,x.y-y.y) < 0.10 else { return false }
            let f = (s.time-a.time)/(b.time-a.time)
            return hypot(goal.x - (x.x+(y.x-x.x)*f),goal.y - (x.y+(y.y-x.y)*f)) < 0.022 &&
                abs(line.x(at:0.7) - (l.x(at:0.7)*(1-f)+r.x(at:0.7)*f)) < 0.025
        }
        intervals = zip(samples, samples.dropFirst()).enumerated().map { i,pair in
            let (a,b) = pair
            let before = IceMap(sample:a,override:board.area,depth:depth)
            let after = IceMap(sample:b,override:board.area,depth:depth)
            guard b.time > a.time, b.time - a.time <= 1.1,
                  before.continuous(with:after) else { return .cut }
            return supported(i) && supported(i+1) && before.anchored && after.anchored
                ? .anchored : .estimate
        }
        // An anchored passage later in a clip must not re-enable raw area
        // switches in the unanchored passages before or after it. Extend the
        // same view through an occlusion only where a compatible map exists.
        let spans = intervals
        var fixed = frames.indices.map { i in
            (i > 0 && spans[i-1] == .anchored) || (i < spans.count && spans[i] == .anchored)
        }
        for i in spans.indices where fixed[i] && spans[i] != .cut { fixed[i+1] = true }
        for i in spans.indices.reversed() where fixed[i+1] && spans[i] != .cut { fixed[i] = true }
        anchoredView = fixed
        relative = fixed.contains(false) ? IceCameraTrack(samples:frames,area:board.area,depth:depth) : nil
    }

    private func firstAfter(_ time: Double) -> Int {
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].time <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The camera direction between two solved frames a quarter second apart.
    func sight(at time: Double) -> RinkSight? {
        guard let rig, time.isFinite, !samples.isEmpty else { return nil }
        let i = firstAfter(time + 1e-6) - 1
        func one(_ k: Int, within limit: Double) -> RinkSight? {
            guard samples.indices.contains(k), let pose = samples[k].pose, abs(samples[k].time-time) <= limit else { return nil }
            return RinkSight(rig:rig,pose:pose,shape:shape)
        }
        if samples.indices.contains(i), samples.indices.contains(i+1),
           let a = samples[i].pose, let b = samples[i+1].pose,
           samples[i+1].time - samples[i].time <= 0.62, a.near(b) {
            let f = (time-samples[i].time) / (samples[i+1].time-samples[i].time)
            return RinkSight(rig:rig,pose:a.mixed(b,min(1,max(0,f))),shape:shape)
        }
        let edge = i < 0 || i == samples.count-1
        return one(i,within:edge ? 0.3 : 0.07) ?? one(i+1,within:edge ? 0.3 : 0.07)
    }

    /// Leave out people behind the boards on the camera's side. The benches are
    /// there: a substitute leaning over the boards wears the same shirt, stands
    /// just as tall and appears lower in the picture than the ice behind him.
    /// Only the calibrated position tells him from a skater. Corrections made
    /// by hand and the followed player always stay.
    func withoutBench(_ play: RinkPlay, keeping: Set<UUID> = []) -> RinkPlay {
        guard let rig else { return play }
        var result = play
        result.tokens = play.tokens.compactMap { token in
            guard token.role != .focus, !keeping.contains(token.id) else { return token }
            let beyond = token.samples.map { s -> Double? in
                guard let p = s.point, let m = sight(at:s.time)?.metres(p) else { return nil }
                return m.y-rig.width
            }
            let known = beyond.compactMap { $0 }.sorted()
            guard !known.isEmpty else { return token }
            // Skaters at the boards have their feet more than half a metre inside.
            guard known[known.count/2] <= -0.35 else { return nil }
            guard known[known.count-1] > 0.3 else { return token }
            var kept = token
            kept.samples = zip(token.samples,beyond).filter { ($0.1 ?? 0) <= 0.3 }.map(\.0)
            return kept
        }
        return result
    }

    /// Route judgements require a continuous calibration or corroborated
    /// landmarks. A single frame, a manual area or stale extrapolation cannot
    /// establish the player's direction of travel.
    func hasReliableGeometry(at time: Double) -> Bool {
        guard time.isFinite else { return false }
        if let setup = setups.last(where: { $0.time <= time + 1e-6 }),
           setup.fixed || abs(time - setup.time) < 0.001 {
            return setup.fixed && setup.transform != nil
        }
        if sight(at:time) != nil { return true }
        let i = firstAfter(time + 1e-6) - 1
        if intervals.indices.contains(i), intervals[i] == .anchored { return true }
        // The first/last decoded image may be a frame inside the requested
        // clip. Allow that edge only, never an internal gap or a stale map.
        if i < 0, let start = coverageStart, time >= start,
           let first = samples.first, first.time-start <= 0.055 { return intervals.first == .anchored }
        if i == samples.count-1, let end = coverageEnd, time <= end,
           let last = samples.last, end-last.time <= 0.055 { return intervals.last == .anchored }
        return i > 0 && abs(time - samples[i].time) < 1e-6 && intervals[i-1] == .anchored
    }

    func map(at time: Double, continuous: Bool = false) -> IceMap {
        let last = setups.last { $0.time <= time + 1e-6 }
        let match = last.flatMap { item -> RinkRegistration? in
            guard !item.image.isEmpty, item.fixed || (!continuous && abs(time-item.time) < 0.001) else { return nil }
            return item
        }
        if match == nil, let sight = sight(at:time) {
            return IceMap(sample:IceZoneDetector.sample(samples,at:time),depth:depth,sight:sight)
        }
        let i = firstAfter(time) - 1
        if match == nil, let relative {
            let nearest: Int
            if i < 0 { nearest = 0 }
            else if i+1 < samples.count, time - samples[i].time > samples[i+1].time - time { nearest = i+1 }
            else { nearest = i }
            if !anchoredView[nearest] {
                let view = relative.view(at:time,index:i,samples:samples)
                return IceMap(sample:IceZoneDetector.sample(samples,at:time),override:relative.zone,
                              depth:depth,relative:view)
            }
        }
        if match == nil, intervals.indices.contains(i), intervals[i] == .cut {
            // Never blend two incompatible views into a fictitious camera pan.
            let a = samples[i], b = samples[i+1]
            let near = time - a.time <= b.time - time ? a : b
            return IceMap(sample:abs(near.time - time) <= 0.7 ? near : nil,override:area,depth:depth)
        }
        return IceMap(sample:IceZoneDetector.sample(samples,at:time),override:area,depth:depth,registration:match)
    }

    var visible: CGRect {
        if setups.contains(where: { $0.fixed }) { return IceZone.full.visibleIce }
        if rig != nil { return IceZone.full.visibleIce }
        if let area { return area.visibleIce }
        if let relative {
            return relative.zone == .unknown || anchoredView.contains(true) ? IceZone.full.visibleIce : relative.zone.visibleIce
        }
        let zones = samples.filter { $0.zone != .unknown }.map(\.zone)
        return zones.first.map { first in zones.reduce(first.visibleIce) { $0.union($1.visibleIce) } } ?? IceZone.unknown.visibleIce
    }

    func project(_ image: RinkPlay, frozenAt time: Double? = nil) -> RinkPlay {
        var play = image
        for i in play.tokens.indices {
            var previous: IceMap?
            for j in play.tokens[i].samples.indices {
                var s = play.tokens[i].samples[j]
                let map = map(at:time ?? s.time,continuous:time == nil)
                if let previous, previous.registration?.id != map.registration?.id ||
                    (map.registration == nil && !previous.continuous(with:map)) {
                    s.breakBefore = true
                    // A role with a long hold (e.g. a teammate) must not
                    // persist on the wrong side of a calibration/camera cut.
                    var prior = play.tokens[i].samples[j-1]
                    let until = prior.time + min(0.035,max(0,(s.time-prior.time)/2))
                    prior.through = min(prior.through ?? .infinity,until)
                    play.tokens[i].samples[j-1] = prior
                }
                if time == nil {
                    s.point = s.point.flatMap(map.projectOnIce)
                    // An observation immediately before a calibration change
                    // cannot be held into the new view, even for one frame.
                    if let boundary = setups.first(where: { $0.time > s.time + 1e-6 })?.time {
                        s.through = min(s.through ?? .infinity, boundary)
                    }
                } else {
                    // A legacy simulation stores hypothetical positions, not
                    // detections. Preserve its annotations during migration.
                    s.point = s.point.flatMap(map.project)
                }
                s.registration = map.registration?.id
                play.tokens[i].samples[j] = s
                previous = map
            }
            if time == nil, play.tokens[i].role != .puck {
                Self.rejectJumps(&play.tokens[i])
            }
        }
        for i in play.arrows.indices {
            let map = map(at:time ?? play.arrows[i].time)
            play.arrows[i].path = play.arrows[i].path.compactMap(map.project)
        }
        return play
    }

    /// A player can be continuously detected while a noisy projection changes
    /// scale or the detector briefly switches identity. Reject abrupt excursions
    /// in board space before RinkToken interpolates them into a rapid sprint.
    /// Preserve timestamps and raw detections for the movie and manual edits.
    private static func rejectJumps(_ token: inout RinkToken) {
        guard token.samples.count > 1 else { return }
        func reaches(_ a: RinkSample, _ b: RinkSample) -> Bool {
            guard let p = a.point, let q = b.point else { return false }
            let elapsed = b.time - a.time
            // Units are fractions of the rink width. Leave room for skate
            // placement noise and foreshortening at the distant boards.
            return hypot((p.x-q.x)*RinkGeometry.aspect,p.y-q.y) <= 0.065 + 0.60*elapsed
        }
        for j in 1..<token.samples.count {
            let a = token.samples[j-1], b = token.samples[j]
            guard a.detected == true, b.detected == true, a.point != nil, b.point != nil,
                  b.breakBefore != true, a.registration == b.registration, b.time > a.time,
                  b.time-a.time <= a.maxGap(for:token.role)+1e-6, !reaches(a,b) else { continue }
            token.samples[j-1].through = min(a.through ?? .infinity,a.time+0.035)
            token.samples[j].breakBefore = true
            // If the same player immediately returns, remove the outlier,
            // not the second legitimate observation. A persistent change
            // requires a fresh sighting before displaying the new position.
            if j+1 < token.samples.count {
                let c = token.samples[j+1]
                if c.detected == true, c.registration == a.registration, c.breakBefore != true,
                   c.time > b.time, c.time-b.time <= b.maxGap(for:token.role)+1e-6, reaches(a,c) {
                    token.samples[j+1].breakBefore = true
                }
            }
            token.samples[j].point = nil
        }
    }
}
