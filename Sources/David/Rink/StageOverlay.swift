import SwiftUI

/// Both surfaces use the original sample timestamps. Interpolate on the ice
/// before projecting to the current camera, including during a paused seek.
struct StageTrace {
    let whole: Path
    let elapsed: Path
    let current: CGPoint?
    let tip: (from: CGPoint, to: CGPoint)?

    init?(points: [CGPoint], times: [Double], at time: Double,
          project: (CGPoint) -> CGPoint?) {
        guard points.count >= 2, points.count == times.count,
              let start = times.first, let end = times.last,
              time >= start - 0.00001, time <= end + 0.00001 else { return nil }
        let t = min(end, max(start, time))
        var all = Path(), past = Path()
        var previous: CGPoint?
        var cursor: CGPoint?
        var tail: [CGPoint] = []
        for i in points.indices {
            let p = points[i]
            guard p.x.isFinite, p.y.isFinite, times[i].isFinite else { return nil }
            if i > 0 {
                let delta = times[i] - times[i-1]
                guard delta > 0 else { return nil }
                if times[i-1] < t && t < times[i] {
                    let a = points[i-1], f = CGFloat((t - times[i-1]) / delta)
                    cursor = project(CGPoint(x:a.x + (p.x-a.x)*f, y:a.y + (p.y-a.y)*f))
                    if previous != nil, let cursor { past.addLine(to:cursor) }
                }
            }
            let screen = project(p)
            if times[i] == t { cursor = screen }
            // Never bridge parts of a route outside the visible camera crop.
            guard let q = screen else {
                previous = nil
                tail.removeAll(keepingCapacity:true)
                continue
            }
            if previous == nil {
                all.move(to:q)
                if times[i] <= t { past.move(to:q) }
            } else {
                all.addLine(to:q)
                if times[i] <= t { past.addLine(to:q) }
            }
            previous = q
            tail.append(q)
        }
        whole = all
        elapsed = past
        current = cursor
        if let b = tail.last, let a = tail.dropLast().reversed().first(where: { hypot(b.x-$0.x,b.y-$0.y) >= 4 }) {
            tip = (a,b)
        } else {
            tip = nil
        }
    }
}

struct StageVideoOverlay: View {
    let stage: ReviewStage
    let time: Double
    let map: IceMap
    @AppStorage("David.showPlayerMarkers") private var markers = true

    var body: some View {
        Canvas { context, size in
            // A fixed setup's inverse does not change between route points.
            let inverse = map.registration.flatMap { RinkTransform($0.ice, $0.image) }
            StageDrawing.render(&context, stage:stage, time:time, bounds:CGRect(origin:.zero, size:size),
                                protectSkates:markers) { p in
                let image = map.registration == nil ? map.image(p) : inverse?.project(p)
                guard let image else { return nil }
                return CGPoint(x:image.x * size.width, y:image.y * size.height)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum StageDrawing {
    static let actualColor = Color(red:0.02, green:0.55, blue:0.49)
    static let suggestedColor = Color(red:1, green:0.74, blue:0.06)
    private static let ink = Color(red:0.05, green:0.14, blue:0.21)

    static func draw(_ context: inout GraphicsContext, stage: ReviewStage, time: Double, layout: IceLayout) {
        render(&context, stage:stage, time:time, bounds:layout.frame, protectSkates:false,
               project:layout.rinkPoint)
    }

    fileprivate static func render(_ context: inout GraphicsContext, stage: ReviewStage, time: Double,
                                   bounds: CGRect, protectSkates: Bool, project: (CGPoint) -> CGPoint?) {
        guard let actual = StageTrace(points:stage.actual, times:stage.times, at:time, project:project)
        else { return }
        let proposed = StageTrace(points:stage.suggested, times:stage.times, at:time, project:project)
        let scale = max(0.8,min(1.3,min(bounds.width,bounds.height)/340))
        // A local context preserves the surrounding board's hit targets, ticks
        // and player labels. The film already has a marker under the skates.
        var layer = context
        var clip = Path(bounds)
        if protectSkates, let p = actual.current {
            let r = min(bounds.width,bounds.height) * 0.034
            clip.addEllipse(in:CGRect(x:p.x-r, y:p.y-0.55*r, width:2*r, height:1.1*r))
        }
        layer.clip(to:clip,style:FillStyle(eoFill:true))

        func stroke(_ path: Path, color: Color, dash: [CGFloat], alpha: Double) {
            var style = StrokeStyle(lineWidth:4.6*scale,lineCap:.round,lineJoin:.round,dash:dash)
            layer.stroke(path,with:.color(ink.opacity(0.68*alpha)),style:style)
            style.lineWidth = 2.6*scale
            layer.stroke(path,with:.color(color.opacity(alpha)),style:style)
        }

        let dash: [CGFloat] = [5.5*scale,6*scale]
        stroke(actual.whole,color:actualColor,dash:[],alpha:0.54)
        stroke(actual.elapsed,color:actualColor,dash:[],alpha:1)
        if let proposed {
            stroke(proposed.whole,color:suggestedColor,dash:dash,alpha:0.76)
            stroke(proposed.elapsed,color:suggestedColor,dash:dash,alpha:1)
            if let (a,b) = proposed.tip {
                let angle = atan2(b.y-a.y,b.x-a.x)
                let length = 8*scale
                var head = Path()
                for offset in [-0.54,0.54] {
                    head.move(to:b)
                    head.addLine(to:CGPoint(x:b.x-length*cos(angle+offset), y:b.y-length*sin(angle+offset)))
                }
                stroke(head,color:suggestedColor,dash:[],alpha:1)
            }
        }
        if !protectSkates, let p = actual.current {
            let r = 3.8*scale
            let dot = Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
            layer.fill(dot,with:.color(actualColor))
            layer.stroke(dot,with:.color(.white),lineWidth:1.4)
        }
        // Mark where the suggestion ends so its explanation has a place on the board.
        if !protectSkates, proposed != nil, let last = stage.suggested.last, let q = project(last) {
            let r = 9*scale
            layer.stroke(Path(ellipseIn:CGRect(x:q.x-r,y:q.y-r,width:2*r,height:2*r)),
                         with:.color(suggestedColor),style:StrokeStyle(lineWidth:2*scale,dash:[3*scale,2.5*scale]))
            let label = layer.resolve(Text("目标").font(.system(size:10.5*scale,weight:.bold)).foregroundColor(ink))
            let size = label.measure(in:CGSize(width:200,height:40))
            let box = CGRect(x:q.x-size.width/2-4*scale,y:q.y-r-size.height-5*scale,
                             width:size.width+8*scale,height:size.height+3*scale)
            layer.fill(Path(roundedRect:box,cornerRadius:4*scale),with:.color(suggestedColor))
            layer.draw(label,at:CGPoint(x:box.midX,y:box.midY))
        }
        if let p = proposed?.current {
            let r = 5.2*scale
            var diamond = Path()
            diamond.move(to:CGPoint(x:p.x,y:p.y-r))
            diamond.addLine(to:CGPoint(x:p.x+r,y:p.y))
            diamond.addLine(to:CGPoint(x:p.x,y:p.y+r))
            diamond.addLine(to:CGPoint(x:p.x-r,y:p.y))
            diamond.closeSubpath()
            layer.fill(diamond,with:.color(suggestedColor))
            layer.stroke(diamond,with:.color(ink),lineWidth:1.4)
        }
    }
}
