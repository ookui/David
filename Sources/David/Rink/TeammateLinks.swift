import SwiftUI

/// One perimeter for the visible skaters. Keep player identity separate
/// from the instantaneous, possibly panning, screen coordinates.
struct TeammateLinks {
    struct Edge {
        let from, to: CGPoint
    }
    private struct Vertex {
        let id: UUID
        let ice, screen: CGPoint
    }
    let origin: CGPoint
    let targets: [CGPoint]
    let order: [UUID]
    let edges: [Edge]

    init?(placements: [RinkPlacement], bounds: CGRect, previous: [UUID] = [],
          project: (RinkPlacement) -> CGPoint?) {
        func vertex(_ item: RinkPlacement) -> Vertex? {
            guard let ice = item.sample.point, RinkBoard.onSurface(ice),
                  let p = project(item), bounds.contains(p) else { return nil }
            return Vertex(id:item.token.id, ice:ice, screen:p)
        }
        guard !bounds.isEmpty,
              let focus = placements.first(where: { $0.token.role == .focus }),
              let start = vertex(focus) else { return nil }
        let side = min(bounds.width,bounds.height)
        let minimum = max(2, side * 0.016)
        var team = [start]
        // The goalkeeper holds a fixed post and would stretch every formation.
        for item in placements where item.token.role == .teammate && item.token.keeper != true {
            guard let next = vertex(item), !team.contains(where: {
                $0.id == next.id || hypot($0.screen.x-next.screen.x, $0.screen.y-next.screen.y) <= minimum
            }) else { continue }
            team.append(next)
        }
        guard team.count >= 2 else { return nil }
        origin = start.screen
        targets = team.dropFirst().map(\.screen)
        let path = Self.perimeter(team, previous:previous, tolerance:max(1,side * 0.005))
        order = path.map { team[$0].id }
        edges = zip(path, path.dropFirst()).map { Edge(from:team[$0].screen, to:team[$1].screen) }
    }

    /// Return a closed tour including interior players. A convex hull alone
    /// would drop the child when they move into the middle of the formation.
    private static func perimeter(_ team: [Vertex], previous: [UUID], tolerance: CGFloat) -> [Int] {
        let count = team.count
        guard count > 2 else { return [0,1] }
        let p = team.map(\.screen)
        func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
            (b.x-a.x)*(c.y-a.y) - (b.y-a.y)*(c.x-a.x)
        }
        func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(b.x-a.x,b.y-a.y) }
        // At a straight line, closing the polygon would draw over every
        // skater a second time. Connect consecutive feet just once.
        let first = p.indices.max { distance(p[0],p[$0]) < distance(p[0],p[$1]) }!
        let last = p.indices.max { distance(p[first],p[$0]) < distance(p[first],p[$1]) }!
        let a = p[first], b = p[last]
        if p.allSatisfy({ abs(cross(a,b,$0)) <= tolerance * distance(a,b) }) {
            return p.indices.sorted { distance(a,p[$0]) < distance(a,p[$1]) }
        }
        func simple(_ route: [Int]) -> Bool {
            for i in 0..<(count-2) {
                let a = p[route[i]], b = p[route[i+1]]
                for j in (i+2)..<count where i != 0 || j != count-1 {
                    let c = p[route[j]], d = p[route[j+1]]
                    if cross(a,b,c)*cross(a,b,d) <= 0 && cross(c,d,a)*cross(c,d,b) <= 0,
                       max(min(a.x,b.x),min(c.x,d.x)) <= min(max(a.x,b.x),max(c.x,d.x)),
                       max(min(a.y,b.y),min(c.y,d.y)) <= min(max(a.y,b.y),max(c.y,d.y)) {
                        return false
                    }
                }
            }
            return true
        }
        // Measure the tour in rink coordinates so the board and movie use
        // the same neighbours even when the camera compresses the far end.
        let rink = team.map { CGPoint(x:$0.ice.x*RinkGeometry.aspect,y:$0.ice.y) }
        func length(_ route: [Int]) -> CGFloat {
            zip(route,route.dropFirst()).reduce(CGFloat.zero) { $0 + distance(rink[$1.0],rink[$1.1]) }
        }
        var best: [Int] = []
        var score = CGFloat.infinity
        if count <= 6 {
            // With six players at most 60 distinct cycles, avoiding greedy
            // links that leave a player out or close across another edge.
            var route = Array(p.indices)
            func visit(_ i: Int) {
                if i == count {
                    guard route[1] < route[count-1] else { return }
                    let loop = route + [0]
                    let cost = length(loop)
                    if cost < score, simple(loop) { best = loop; score = cost }
                    return
                }
                for j in i..<count {
                    route.swapAt(i,j)
                    visit(i+1)
                    route.swapAt(i,j)
                }
            }
            visit(1)
        }
        if best.isEmpty {
            // Larger manual groups and line changes use a polar sweep
            // from an extreme vertex. Reverse the last ray to avoid overlap.
            let pivot = p.indices.min { p[$0].y == p[$1].y ? p[$0].x < p[$1].x : p[$0].y < p[$1].y }!
            let base = p[pivot]
            var rest = p.indices.filter { $0 != pivot }.sorted {
                let side = cross(base,p[$0],p[$1])
                return side == 0 ? distance(base,p[$0]) < distance(base,p[$1]) : side > 0
            }
            let end = p[rest.last!]
            let k = rest.firstIndex { cross(base,p[$0],end) == 0 }!
            rest[k...].reverse()
            best = [pivot] + rest + [pivot]
            score = length(best)
        }
        // Hysteresis affects only who neighbours whom. Positions always
        // come from this frame, never a previous or hidden observation.
        if previous.count == count+1, previous.first == previous.last,
           Set(previous).count == count {
            let old = previous.compactMap { id in team.firstIndex { $0.id == id } }
            if old.count == previous.count, simple(old), length(old) <= score * 1.06 { return old }
        }
        return best
    }

    /// Use corrected roles and visibility, but interpolate detected skates
    /// in the original video. Check the live boards even for cached positions.
    static func video(play: RinkPlay, image: RinkPlay, time: Double, map: IceMap,
                      size: CGSize, previous: [UUID] = []) -> Self? {
        let visible = play.tokens.compactMap { token -> RinkPlacement? in
            guard token.role == .focus || token.role == .teammate,
                  let sample = token.position(at: time, proposed: false) else { return nil }
            return RinkPlacement(token: token, sample: sample)
        }
        return Self(placements: visible, bounds: CGRect(origin: .zero, size: size), previous:previous) { item in
            let point: CGPoint?
            if item.sample.detected == true {
                guard item.sample.registration == map.registration?.id else { return nil }
                point = image.tokens.first { $0.id == item.token.id }?
                    .position(at: time, proposed: false)?.point
            } else {
                point = item.sample.point.flatMap(map.image)
            }
            guard let point, map.projectOnIce(point) != nil else { return nil }
            return CGPoint(x:point.x * size.width, y:point.y * size.height)
        }
    }

    /// Convex outline of the group, counter-clockwise. The tour above decides
    /// neighbours; the drawing shows the group as one calm shape.
    static func hull(_ points: [CGPoint]) -> [CGPoint] {
        let p = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard p.count > 2 else { return p }
        func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x-o.x)*(b.y-o.y) - (a.y-o.y)*(b.x-o.x)
        }
        var lower: [CGPoint] = [], upper: [CGPoint] = []
        for q in p {
            while lower.count >= 2 && cross(lower[lower.count-2], lower[lower.count-1], q) <= 0 { lower.removeLast() }
            lower.append(q)
        }
        for q in p.reversed() {
            while upper.count >= 2 && cross(upper[upper.count-2], upper[upper.count-1], q) <= 0 { upper.removeLast() }
            upper.append(q)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }

    /// A closed outline with rounded corners. Short sides keep a smaller radius.
    private static func rounded(_ corners: [CGPoint], radius: CGFloat) -> Path {
        var path = Path()
        let n = corners.count
        guard n >= 3 else { return path }
        func towards(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat) -> CGPoint {
            let length = max(0.001, hypot(b.x-a.x, b.y-a.y))
            let t = min(0.5, d / length)
            return CGPoint(x: a.x + (b.x-a.x)*t, y: a.y + (b.y-a.y)*t)
        }
        for i in 0..<n {
            let prev = corners[(i+n-1) % n], corner = corners[i], next = corners[(i+1) % n]
            let entry = towards(corner, prev, radius), exit = towards(corner, next, radius)
            if i == 0 { path.move(to: entry) } else { path.addLine(to: entry) }
            path.addQuadCurve(to: exit, control: corner)
        }
        path.closeSubpath()
        return path
    }

    func draw(in context: inout GraphicsContext, bounds: CGRect, video: Bool) {
        let side = min(bounds.width, bounds.height)
        // Context, not content: hairlines that never outweigh the child's ring.
        let scale = min(1.25, max(0.85, side / 520))
        let radius = 9 * scale
        let points = [origin] + targets
        // Perspective of the ice in the movie: rings flatten towards the far boards.
        func height(_ point: CGPoint) -> CGFloat {
            guard video else { return radius }
            return radius * (0.30 + 0.30 * (point.y-bounds.minY) / max(1, bounds.height))
        }
        func ring(_ p: CGPoint, grow: CGFloat = 0) -> CGRect {
            let w = radius + grow, h = height(p) + grow * height(p) / radius
            return CGRect(x: p.x-w, y: p.y-h, width: w*2, height: h*2)
        }
        /// The child's own ring grows as they approach the camera.
        func clearance(_ p: CGPoint) -> CGFloat {
            guard p == origin else { return (video ? 2 : 5) * scale }
            guard video else { return 9 * scale }
            let depth = (p.y-bounds.minY) / max(1, bounds.height)
            return side * (0.015 + 0.10 * max(0, depth - 0.45))
        }
        let blue = video ? PlayPalette.teammate : BoardInk.color(BoardInk.teammate)

        // A barely tinted zone for three or more skaters.
        let outline = Self.hull(points)
        let shape = outline.count >= 3 ? Self.rounded(outline, radius: 14 * scale) : nil
        if let shape { context.fill(shape, with: .color(blue.opacity(0.045))) }

        // Lines stop at each skater instead of crossing the markers.
        var lines = context
        for p in points {
            var mask = Path(bounds.insetBy(dx: -40, dy: -40))
            mask.addEllipse(in: ring(p, grow: clearance(p)))
            lines.clip(to: mask, style: FillStyle(eoFill: true))
        }
        // Neighbours inside the zone, typically the child among teammates,
        // are linked by a dashed line. Two players or a line get one link.
        func key(_ a: CGPoint, _ b: CGPoint) -> [CGFloat] {
            (a.x, a.y) < (b.x, b.y) ? [a.x, a.y, b.x, b.y] : [b.x, b.y, a.x, a.y]
        }
        let border = Set(outline.indices.map { key(outline[$0], outline[($0+1) % outline.count]) })
        var solid = shape ?? Path(), inner = Path()
        for edge in edges {
            if shape == nil { solid.move(to: edge.from); solid.addLine(to: edge.to) }
            else if !border.contains(key(edge.from, edge.to)) { inner.move(to: edge.from); inner.addLine(to: edge.to) }
        }
        // A faint light edge keeps the hairline legible over dark jerseys.
        lines.stroke(solid, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 2.0*scale, lineCap: .round, lineJoin: .round))
        lines.stroke(solid, with: .color(blue.opacity(0.70)), style: StrokeStyle(lineWidth: 0.9*scale, lineCap: .round, lineJoin: .round))
        lines.stroke(inner, with: .color(blue.opacity(0.55)),
                     style: StrokeStyle(lineWidth: 0.8*scale, lineCap: .round, dash: [3*scale, 4*scale]))

        // Teammates in the movie get a small flat disc on the ice.
        if video {
            for end in targets {
                let disc = Path(ellipseIn: ring(end))
                context.fill(disc, with: .color(blue.opacity(0.16)))
                context.stroke(disc, with: .color(.white.opacity(0.55)), lineWidth: 2.4*scale)
                context.stroke(disc, with: .color(blue.opacity(0.95)), lineWidth: 1.2*scale)
            }
        }
    }
}

struct TeammateVideoOverlay: View {
    let play: RinkPlay
    let image: RinkPlay
    let time: Double
    let map: IceMap
    @RinkState private var previous: [UUID] = []

    var body: some View {
        GeometryReader { proxy in
            let links = TeammateLinks.video(play:play, image:image, time:time, map:map,
                                            size:proxy.size, previous:previous)
            Canvas { context, size in
                links?.draw(in:&context, bounds:CGRect(origin:.zero,size:size), video:true)
            }
            .onChange(of:links?.order ?? [], initial:true) { _, order in previous = order }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
