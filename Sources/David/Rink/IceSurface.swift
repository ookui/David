import SwiftUI

enum RinkRegion: String, CaseIterable {
    case full = "全场", left = "左区", center = "中区", right = "右区"
    var fraction: Double { self == .full ? 1 : 0.56 }
    var offset: Double {
        switch self {
        case .full, .left: 0
        case .center: 0.22
        case .right: 0.44
        }
    }
}

enum RinkRoutes: String, CaseIterable {
    case hidden = "隐藏", selected = "选中球员", all = "全部"
}

enum RinkTool: String, CaseIterable {
    case move = "移动", focus = "目标", teammate = "队友", opponent = "对手", puck = "冰球"
    case skate = "滑行", pass = "传球"
    var role: RinkRole? {
        switch self {
        case .focus: .focus
        case .teammate: .teammate
        case .opponent: .opponent
        case .puck: .puck
        default: nil
        }
    }
    var icon: String {
        switch self {
        case .move: "cursorarrow"
        case .focus: "scope"
        case .teammate: "person.fill.badge.plus"
        case .opponent: "person.fill"
        case .puck: "circle.fill"
        case .skate: "scribble.variable"
        case .pass: "arrow.up.right"
        }
    }
}

extension RinkRole {
    var tint: Color {
        switch self {
        case .focus: PlayPalette.focusDeep
        case .teammate: BoardInk.color(BoardInk.teammate)
        case .opponent: BoardInk.color(BoardInk.opponent)
        case .unknown: BoardInk.color(BoardInk.unknown)
        case .referee: BoardInk.color(BoardInk.referee)
        case .puck: Color(red: 0.08, green: 0.11, blue: 0.19)
        }
    }
}

/// The observed part of the image takes most of the board. Keep a positive
/// scale on both sides so an off-crop arrow or a tap in the video can still
/// be edited at its own position. The middle segment is affine.
private struct CameraAxis {
    let start, end, margin: CGFloat
    private let outerScale: CGFloat = 0.20

    func project(_ value: CGFloat) -> CGFloat {
        let progress = min(1, max(0, (value - start) / (end - start)))
        let position = value * outerScale + progress * (1 - outerScale)
        return margin + position * (1 - 2 * margin)
    }

    func unproject(_ position: CGFloat) -> CGFloat? {
        let u = (position - margin) / (1 - 2 * margin)
        guard u >= -1e-8, u <= 1 + 1e-8 else { return nil }
        let lo = start * outerScale, hi = end * outerScale + (1 - outerScale)
        if u <= lo { return max(0, u / outerScale) }
        if u >= hi { return min(1, 1 + (u - 1) / outerScale) }
        return start + (u - lo) / (hi - lo) * (end - start)
    }
}

/// Camera observations and calibrated data share the same ice markings.
/// Only uncalibrated overlays use the reversible camera projection.
struct IceLayout {
    let origin: CGPoint
    let width, height: CGFloat
    let frame: CGRect
    let rink: CGRect
    let contour: Path
    private let projection: (x: CameraAxis, y: CameraAxis)?

    init(_ size: CGSize, _ region: RinkRegion, viewport: CGRect? = nil) {
        // Even the four corners of the source image fit inside the curved boards.
        if let crop = viewport?.intersection(CGRect(x:0,y:0,width:1,height:1)), !crop.isEmpty {
            projection = (CameraAxis(start:crop.minX,end:crop.maxX,margin:0.06),
                          CameraAxis(start:crop.minY,end:crop.maxY,margin:0.10))
        } else {
            projection = nil
        }
        let h = max(1, min((size.width - 22)/(RinkGeometry.aspect * region.fraction), size.height - 22))
        let w = RinkGeometry.aspect * h
        let left = (size.width - w * region.fraction) / 2
        let top = (size.height - h) / 2
        width = w
        height = h
        frame = CGRect(x: left, y: top, width: w * region.fraction, height: h)
        origin = CGPoint(x: left - region.offset * w, y: top)
        rink = CGRect(origin: origin, size: CGSize(width: w, height: h))
        contour = Path(roundedRect: rink, cornerRadius: h * RinkGeometry.cornerRadius)
    }

    func rinkPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x:origin.x + p.x * width, y:origin.y + p.y * height)
    }

    func display(_ p: CGPoint) -> CGPoint {
        guard let projection else { return rinkPoint(p) }
        return rinkPoint(CGPoint(x:projection.x.project(p.x), y:projection.y.project(p.y)))
    }

    func ice(_ p: CGPoint) -> CGPoint? {
        guard frame.insetBy(dx: -4, dy: -4).contains(p) else { return nil }
        let x = max(0,min(1,(p.x-origin.x)/width)), y = max(0,min(1,(p.y-origin.y)/height))
        let value = CGPoint(x: x, y: y)
        guard RinkBoard.onSurface(value) else { return nil }
        guard let projection else { return value }
        guard let u = projection.x.unproject(x), let v = projection.y.unproject(y) else { return nil }
        return CGPoint(x:u,y:v)
    }

    static var landmarks: [CGPoint] {
        let g = RinkGeometry.self
        var all = [CGPoint(x: 0.5, y: 0.5), CGPoint(x: g.goalLine, y: 0.5), CGPoint(x: 1 - g.goalLine, y: 0.5)]
        for x in [g.blueLine, 0.50, 1 - g.blueLine] {
            for y in [0.0,1.0] { all.append(CGPoint(x: x, y: y)) }
        }
        for x in [g.endSpotX, g.neutralSpotX, 1 - g.neutralSpotX, 1 - g.endSpotX] {
            for y in [g.spotY, 1 - g.spotY] { all.append(CGPoint(x: x, y: y)) }
        }
        return all
    }

    func landmark(_ p: CGPoint) -> CGPoint {
        let v = rinkPoint(p)
        func distance(_ a: CGPoint) -> CGFloat { let b = rinkPoint(a); return hypot(v.x - b.x, v.y - b.y) }
        let near = Self.landmarks.min { distance($0) < distance($1) }!
        return distance(near) <= 8 ? near : p
    }

    func paint(_ context: inout GraphicsContext) {
        // Pale on purpose: the players use strong blue and red on top.
        let blue = BoardInk.color(BoardInk.blueLine), red = BoardInk.color(BoardInk.redLine)
        func at(_ x: Double, _ y: Double) -> CGPoint { rinkPoint(CGPoint(x:x,y:y)) }
        func circle(_ p: CGPoint, _ r: Double) -> Path {
            Path(ellipseIn: CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
        }
        context.clip(to: Path(frame.insetBy(dx: -8, dy: -8)))
        context.stroke(contour, with:.color(BoardInk.color(BoardInk.boards)),lineWidth: 5)
        context.fill(contour,with:.linearGradient(Gradient(colors:[Color(red:0.99,green:1,blue:1), Color(red:0.95,green:0.975,blue:0.99)]),startPoint:at(0,0),endPoint:at(1,1)))
        context.clip(to: contour)
        let g = RinkGeometry.self
        for x in [g.goalLine,g.blueLine,0.50,1-g.blueLine,1-g.goalLine] {
            let wide = x == g.blueLine || x == 1-g.blueLine
            var line = Path()
            line.move(to: at(x,0)); line.addLine(to: at(x,1))
            context.stroke(line,with:.color(wide ? blue : red),lineWidth:wide || x == 0.5 ? max(2,height*0.012) : 1.2)
        }
        var centerLine = Path()
        centerLine.move(to: at(0.5,0)); centerLine.addLine(to: at(0.5,1))
        context.stroke(centerLine,with:.color(.white.opacity(0.77)),style:StrokeStyle(lineWidth:1.2,dash:[3,3]))
        context.stroke(circle(at(0.5,0.5),height*g.circleRadius),with:.color(blue),lineWidth:1.4)
        context.fill(circle(at(0.5,0.5),2.6),with:.color(blue))
        for x in [g.endSpotX,g.neutralSpotX,1-g.neutralSpotX,1-g.endSpotX] {
            for y in [g.spotY,1-g.spotY] {
                let c = at(x,y)
                // Rings, not dots: a solid red dot reads as an opponent.
                context.stroke(circle(c,max(2,height*0.009)),with:.color(red),lineWidth:1.5)
                if x < 0.3 || x > 0.7 {
                    context.stroke(circle(c,height*g.circleRadius),with:.color(red),lineWidth:1.3)
                    for dx in [-0.04,0.04] {
                        for dy in [-0.055,0.055] {
                            var mark = Path()
                            mark.move(to: CGPoint(x:c.x+dx*height*0.40,y:c.y+dy*height))
                            mark.addLine(to: CGPoint(x:c.x+dx*height,y:c.y+dy*height))
                            mark.addLine(to: CGPoint(x:c.x+dx*height,y:c.y+dy*height*0.45))
                            context.stroke(mark,with:.color(red),lineWidth:1)
                        }
                    }
                }
            }
        }
        for x in [g.goalLine,1-g.goalLine] {
            let point = at(x,0.5)
            let side: CGFloat = x < 0.5 ? 1 : -1
            var crease = Path()
            crease.move(to: CGPoint(x:point.x, y:point.y-height*g.creaseRadius))
            crease.addQuadCurve(to: CGPoint(x:point.x, y:point.y+height*g.creaseRadius),
                                control:CGPoint(x:point.x+side*height*g.creaseRadius*2, y:point.y))
            crease.closeSubpath()
            context.fill(crease, with:.color(blue.opacity(0.35)))
            context.stroke(crease, with:.color(red), lineWidth:1.2)
            let net = CGRect(x:point.x-(x < 0.5 ? height*g.netDepth : 0), y:point.y-height*g.netWidth/2,
                             width:height*g.netDepth,height:height*g.netWidth)
            context.stroke(Path(roundedRect:net,cornerRadius:2),with:.color(BoardInk.color(BoardInk.boards)),lineWidth:1.6)
        }
    }
}

struct RinkPlacement: Equatable {
    var token: RinkToken
    var sample: RinkSample
}

struct IceSurface: View {
    var play: RinkPlay
    var time: Double
    var number: String
    var proposed: Bool
    var region: RinkRegion
    var routes: RinkRoutes
    var tool: RinkTool
    var selected: UUID?
    var calibration: [CGPoint]?
    var editable: Bool
    var onPause: () -> Void
    var onSelect: (UUID?) -> Void
    var onPlace: (RinkToken, CGPoint) -> Void
    var onDraw: (RinkArrow) -> Void
    var onRegister: (CGPoint) -> Void
    var viewport: CGRect? = nil
    var advice: TacticalAdvice? = nil
    var lastKnown: CGPoint? = nil
    var stage: ReviewStage? = nil
    var showTeammateLinks = false
    /// 1 for somebody seen now, less while joined over a loss of sight.
    var presence: (UUID) -> Double = { _ in 1 }
    @RinkState private var previousFormation: [UUID] = []
    @RinkState private var drag: [CGPoint] = []
    @RinkState private var moving: RinkToken?
    @RinkState private var active = false

    private var visible: [RinkPlacement] {
        play.tokens.compactMap { token in
            guard let s = token.position(at:time, proposed:proposed), presence(token.id) > 0.02 else { return nil }
            return RinkPlacement(token:token, sample:s)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = IceLayout(proxy.size,region,viewport:calibration == nil ? viewport : nil)
            let placements = visible.sorted { $0.token.role != .focus && $1.token.role == .focus }
            // This hint is deliberately absent from placements, trails and hit tests.
            let ghost = !proposed && calibration == nil && !placements.contains(where: { $0.token.role == .focus })
                ? lastKnown.map(layout.display) : nil
            let formation = showTeammateLinks && !proposed && calibration == nil
                ? TeammateLinks(placements:placements.filter { presence($0.token.id) > 0.3 } + heldFocus(placements), bounds:layout.frame, previous:previousFormation) { item in
                    let p = moving?.id == item.token.id ? drag.last : item.sample.point
                    guard let p, RinkBoard.onSurface(p) else { return nil }
                    return layout.display(p)
                } : nil
            Canvas { context, _ in
                layout.paintInLayer(&context)
                context.clip(to:Path(layout.frame.insetBy(dx:-11,dy:-11)))
                if let calibration {
                    for mark in IceLayout.landmarks {
                        context.stroke(dot(layout.rinkPoint(mark),r:5),with:.color(Color.teal.opacity(0.8)),lineWidth:1.3)
                    }
                    for (idx,p) in calibration.enumerated() {
                        let a = layout.rinkPoint(p)
                        context.fill(dot(a,r:9),with:.color(.indigo))
                        context.draw(Text("\(idx + 1)").font(.system(size:11,weight:.bold)).foregroundStyle(.white),at:a)
                    }
                } else {
                    if let formation {
                        var layer = context
                        layer.clip(to:layout.contour)
                        formation.draw(in:&layer, bounds:layout.frame, video:false)
                    }
                    if routes == .all {
                        for arrow in play.arrows where time >= arrow.time && (proposed || time - arrow.time < 4) {
                            drawArrow(arrow, layout, &context)
                        }
                    }
                    for item in placements {
                        let token = item.token
                        if stage != nil && token.role == .focus { continue }
                        if routes == .all || (routes == .selected && (selected == token.id || token.role == .focus)) {
                            let path = token.trail(at: time, proposed: proposed).map(layout.display)
                            drawTrail(path, color:token.role.tint, context:&context)
                        }
                    }
                    if let stage { StageDrawing.draw(&context,stage:stage,time:time,layout:layout) }
                    if let ghost { drawLastKnown(ghost,layout.frame.height,&context) }
                    for item in placements {
                        let token = item.token
                        if let p = moving?.id == token.id ? drag.last : item.sample.point {
                            let center = layout.display(p)
                            let label = token.role == .focus ? (number.isEmpty ? "我" : number) : ""
                            var faded = context
                            faded.opacity = moving?.id == token.id ? 1 : presence(token.id)
                            drawToken(token,center,label,layout.frame.height,&faded)
                        }
                    }
                    if let advice {
                        AdviceDrawing.draw(&context,from:layout.display(advice.origin),to:layout.display(advice.end),
                                           pass:advice.pass,label:advice.label,bounds:layout.frame,inset:16)
                    }
                    if active && (tool == .pass || tool == .skate) {
                        drawArrow(RinkArrow(time:time,path:drag,pass:tool == .pass),layout,&context)
                    }
                }
            }
            .onChange(of:formation?.order ?? [], initial:true) { _, order in previousFormation = order }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0)
                .onChanged { g in
                    guard calibration == nil else { return }
                    if !active {
                        onPause()
                        active = true
                        if tool == .move || !editable {
                            moving = hit(g.startLocation,layout,placements)
                            if editable, moving == nil, let selected, !placements.contains(where: { $0.token.id == selected }) {
                                // An empty-ice tap can place an off-screen token. A tap on
                                // the faded number must never create a new observation.
                                let onGhost = ghost.map { hypot($0.x - g.startLocation.x, $0.y - g.startLocation.y) <= 19 } ?? false
                                if !onGhost { moving = play.tokens.first(where: { $0.id == selected }) }
                            }
                            onSelect(moving?.id)
                        }
                    }
                    guard editable, let p = layout.ice(g.location) else { return }
                    if tool == .pass, drag.count > 1 { drag.removeLast() }
                    if let last = drag.last, hypot(last.x-p.x,last.y-p.y) < 0.004 { return }
                    drag.append(p)
                }
                .onEnded { g in
                    defer { active = false; moving = nil; drag = [] }
                    guard let p = layout.ice(g.location) else { return }
                    if calibration != nil { onRegister(layout.landmark(p)); return }
                    guard editable else { return }
                    if let role = tool.role {
                        onPlace(RinkToken(role:role),p)
                    } else if tool == .move {
                        if let moving, hypot(g.translation.width,g.translation.height) > 2 || !placements.contains(where: { $0.token.id == moving.id }) {
                            onPlace(moving,p)
                        }
                    } else if drag.count > 1 {
                        onDraw(RinkArrow(time:time,path:drag,pass:tool == .pass))
                    }
                })
        }
    }

    /// Our player's last place, while hidden for a moment, keeps the formation up.
    private func heldFocus(_ placements: [RinkPlacement]) -> [RinkPlacement] {
        guard let lastKnown, !placements.contains(where: { $0.token.role == .focus }) else { return [] }
        return [RinkPlacement(token:RinkToken(role:.focus),sample:RinkSample(time:time,point:lastKnown))]
    }

    private func hit(_ p: CGPoint,_ layout: IceLayout,_ placements: [RinkPlacement]) -> RinkToken? {
        var best: CGFloat = 19
        var token: RinkToken?
        for item in placements {
            guard let pt = item.sample.point else { continue }
            let q = layout.display(pt), d = hypot(q.x-p.x,q.y-p.y)
            if d <= best { token = item.token; best = d }
        }
        return token
    }

    private func dot(_ p: CGPoint,r: CGFloat) -> Path {
        Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
    }

    private func drawTrail(_ points: [CGPoint], color: Color, context: inout GraphicsContext) {
        guard points.count > 1 else { return }
        // A Catmull-Rom curve through the samples: the skater's path is
        // drawn as a glide, not as a polyline of quarter-second chords.
        for i in 1..<points.count {
            let p0 = points[max(0,i-2)], p1 = points[i-1], p2 = points[i], p3 = points[min(points.count-1,i+1)]
            var trail = Path()
            trail.move(to: p1)
            trail.addCurve(to: p2,
                           control1: CGPoint(x: p1.x + (p2.x-p0.x)/6, y: p1.y + (p2.y-p0.y)/6),
                           control2: CGPoint(x: p2.x - (p3.x-p1.x)/6, y: p2.y - (p3.y-p1.y)/6))
            context.stroke(trail,with:.color(color.opacity(0.28 + 0.58 * Double(i) / Double(points.count-1))),
                           style:StrokeStyle(lineWidth:3,lineCap:.round))
        }
    }

    private func drawArrow(_ arrow: RinkArrow,_ layout: IceLayout,_ context: inout GraphicsContext) {
        let points = arrow.path.map(layout.display)
        guard points.count >= 2, let b = points.last else { return }
        let a = points[points.count-2]
        let angle = atan2(b.y-a.y,b.x-a.x)
        var line = Path()
        line.addLines(points)
        let color: Color = arrow.pass ? .indigo : .teal
        context.stroke(line,with:.color(color),style:StrokeStyle(lineWidth:2.8,lineCap:.round,lineJoin:.round,dash:arrow.pass ? [6,5] : []))
        var head = Path()
        for sign in [-1.0,1.0] {
            head.move(to:b)
            head.addLine(to: CGPoint(x:b.x - 10*cos(angle+sign*0.5),y:b.y - 10*sin(angle+sign*0.5)))
        }
        context.stroke(head,with:.color(color),style:StrokeStyle(lineWidth:2.8,lineCap:.round))
    }

    private func drawLastKnown(_ center: CGPoint,_ h: CGFloat,_ context: inout GraphicsContext) {
        let radius = min(11,max(8.4,h*0.033))
        let tint = RinkRole.focus.tint
        context.stroke(dot(center,r:radius),with:.color(tint.opacity(0.60)),
                       style:StrokeStyle(lineWidth:1.8,lineCap:.round,dash:[3,4]))
        context.draw(Text(number).font(.system(size:radius*(number.count>2 ? 0.76:1.02),weight:.bold,design:.rounded))
            .foregroundStyle(tint.opacity(0.70)),at:center)
    }

    private func drawToken(_ token: RinkToken,_ center: CGPoint,_ label: String,_ h: CGFloat,_ context: inout GraphicsContext) {
        let radius = PlayerMark.radius(token.role,board:h)
        if PlayerMark.isKeeper(token) {
            let size = PlayerMark.keeperRadius(board:h)
            if selected == token.id {
                context.stroke(dot(center,r:size*1.5+3),with:.color(token.role.tint),lineWidth:2)
            }
            PlayerMark.drawKeeper(token.role,at:center,radius:size,in:&context)
            return
        }
        if selected == token.id || token.role == .focus {
            context.stroke(PlayerMark.outline(token.role,at:center,radius:radius+3.4),with:.color(token.role.tint),lineWidth:2)
        }
        PlayerMark.draw(token.role,at:center,radius:radius,in:&context)
        if !label.isEmpty {
            context.draw(Text(label).font(.system(size:radius*(label.count>2 ? 0.76:1.02),weight:.bold,design:.rounded))
                .foregroundStyle(token.role == .focus ? Color.reviewNavy : .white),at:center)
        } else if token.role == .focus {
            context.fill(dot(center,r:2.6),with:.color(.white))
        }
    }
}

private extension IceLayout {
    func paintInLayer(_ context: inout GraphicsContext) {
        context.drawLayer { layer in paint(&layer) }
    }
}
typealias RinkState<Value> = SwiftUI.State<Value>
