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
        for item in placements where item.token.role == .teammate {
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

    func draw(in context: inout GraphicsContext, bounds: CGRect, video: Bool) {
        let side = min(bounds.width, bounds.height)
        let scale = min(1.6, max(0.8, side / 440))
        var lines = Path()
        var rings = Path()
        let radius = 11 * scale
        func height(_ point: CGPoint) -> CGFloat {
            radius * (0.22 + 0.32 * (point.y-bounds.minY) / bounds.height)
        }
        if video {
            for end in targets {
                let h = height(end)
                rings.addEllipse(in: CGRect(x:end.x-radius, y:end.y-h, width:radius*2, height:h*2))
            }
        }
        for edge in edges {
            let a = edge.from, b = edge.to
            let dx = b.x - a.x, dy = b.y - a.y
            func inset(_ p: CGPoint) -> CGFloat {
                guard video else { return 0 }
                if p == origin { return side * 0.034 / hypot(dx,dy/0.52) }
                return 1 / hypot(dx/radius,dy/height(p))
            }
            let start = inset(a), end = inset(b)
            guard start + end < 1 else { continue }
            lines.move(to: CGPoint(x:a.x+dx*start, y:a.y+dy*start))
            lines.addLine(to: CGPoint(x:b.x-dx*end, y:b.y-dy*end))
        }
        let aqua = Color(red: 0.04, green: 0.76, blue: 0.98)
        context.stroke(lines, with: .color(Color.reviewNavy.opacity(0.55)), lineWidth: 3 * scale)
        context.stroke(lines, with: .color(aqua.opacity(0.94)), lineWidth: 1.65 * scale)
        if video {
            context.stroke(rings, with: .color(Color.reviewNavy.opacity(0.82)), lineWidth: 3 * scale)
            context.stroke(rings, with: .color(aqua), lineWidth: 1.65 * scale)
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
