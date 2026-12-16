import Foundation

/// Landmark observations use the upright image, measured from its top left.
/// Version separately from the player cache so an existing clip gains landmarks.
struct IceCoverage: Codable, Equatable {
    var version = 1
    let start: Double
    let end: Double
    let samples: [IceZoneSample]

    func covers(_ first: Double, _ last: Double) -> Bool {
        version == 1 && start <= first && end >= last && !samples.isEmpty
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

    init(sample: IceZoneSample?, override: IceZone? = nil,
         depth: CGRect = ShiftDetector.unit, registration: RinkRegistration? = nil) {
        let kind = override ?? sample?.zone ?? .unknown
        zone = kind
        let compatible = kind == sample?.zone && (kind == .left || kind == .right)
        goal = compatible ? sample?.goal : nil
        blue = compatible ? sample?.blue : nil
        boards = sample?.boards
        self.depth = depth
        self.registration = registration
    }

    var title: String {
        if let registration { return registration.fixed ? "已校准 · 固定机位" : "已校准 · 当前帧" }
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

    private func vertical(_ value: CGFloat, inverse: Bool) -> CGFloat? {
        let middle = max(0.12,min(0.88,goal?.y ?? depth.midY))
        let span = min(1,max(0.26,depth.height))
        let far = min(middle-0.045, edge(at:0.5) ?? (middle-span*0.52))
        let input: [CGFloat] = [0,max(middle*0.12,far),middle,
                                min(1-(1-middle)*0.12,middle+span*0.59),1]
        // The foot of the far boards is the far edge of the ice. Above it are
        // the stands, which have no ice position.
        let ice: [CGFloat] = [0.005,0.025,0.5,0.83,0.95]
        return inverse ? transfer(value,from:ice,to:input) : transfer(value,from:input,to:ice)
    }

    private func horizontal(_ p: CGFloat, videoY: CGFloat, iceY: CGFloat, inverse: Bool) -> CGFloat? {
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
        guard let y = vertical(p.y,inverse:false),
              let x = horizontal(p.x,videoY:p.y,iceY:y,inverse:false) else { return nil }
        return CGPoint(x:x,y:y)
    }

    func image(_ p: CGPoint) -> CGPoint? {
        if let registration { return registration.imagePoint(for:p) }
        guard let y = vertical(p.y,inverse:true),
              let x = horizontal(p.x,videoY:y,iceY:p.y,inverse:true) else { return nil }
        // Never put a suggested skate route in the stands. A known landmark
        // can still be shown on the board when it is outside this camera.
        if let floor = edge(at:x), y < floor + 0.003 { return nil }
        return CGPoint(x:x,y:y)
    }
}

struct IceTimeline: Equatable {
    let samples: [IceZoneSample]
    let area: IceZone?
    let depth: CGRect
    let setups: [RinkRegistration]

    init(board: RinkBoard = RinkBoard(), depth: CGRect = ShiftDetector.unit) {
        samples = board.coverage?.samples ?? []
        area = board.area
        self.depth = depth
        setups = board.calibrations.sorted { $0.time < $1.time }
    }

    func map(at time: Double, continuous: Bool = false) -> IceMap {
        let last = setups.last { $0.time <= time + 1e-6 }
        let match = last.flatMap { item -> RinkRegistration? in
            guard !item.image.isEmpty, item.fixed || (!continuous && abs(time-item.time) < 0.001) else { return nil }
            return item
        }
        return IceMap(sample:IceZoneDetector.sample(samples,at:time),override:area,depth:depth,registration:match)
    }

    var visible: CGRect {
        if setups.contains(where: { $0.fixed }) { return IceZone.full.visibleIce }
        if let area { return area.visibleIce }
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
                if let previous, (previous.zone != map.zone && map.registration == nil) ||
                    previous.registration?.id != map.registration?.id { s.breakBefore = true }
                s.point = s.point.flatMap(map.project)
                s.registration = map.registration?.id
                play.tokens[i].samples[j] = s
                previous = map
            }
        }
        for i in play.arrows.indices {
            let map = map(at:time ?? play.arrows[i].time)
            play.arrows[i].path = play.arrows[i].path.compactMap(map.project)
        }
        return play
    }
}
