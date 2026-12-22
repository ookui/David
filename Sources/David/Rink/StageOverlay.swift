import SwiftUI

/// Both surfaces use the original sample timestamps. Interpolate on the ice
/// before projecting to the current camera, including during a paused seek.
struct StageTrace {
    let whole: Path
    let elapsed: Path
    let current: CGPoint?
    let tip: (from: CGPoint, to: CGPoint)?

    init?(points: [CGPoint], times: [Double], at time: Double, breaks: [Double] = [],
          project: (CGPoint) -> CGPoint?) {
        guard points.count >= 2, points.count == times.count,
              let start = times.first, let end = times.last,
              time >= start - 0.00001, time <= end + 0.00001 else { return nil }
        let t = min(end, max(start, time))
        var all = Path(), past = Path()
        var previous: CGPoint?
        var cursor: CGPoint?
        var tail: [CGPoint] = []
        let cuts = Set(breaks)
        for i in points.indices {
            let p = points[i]
            guard p.x.isFinite, p.y.isFinite, times[i].isFinite else { return nil }
            let cut = cuts.contains(times[i])
            if cut {
                previous = nil
                tail.removeAll(keepingCapacity:true)
            }
            if i > 0 {
                let delta = times[i] - times[i-1]
                guard delta > 0 else { return nil }
                if !cut && times[i-1] < t && t < times[i] {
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

/// Use only positions up to this frame. The current endpoint always uses
/// the same original feet as the marker. With no rink anchors, translate a
/// short history into this frame only while background matches are continuous.
enum VideoSkateTrail {
    static func points(at time: Double, focus: RinkToken, image: RinkToken?,
                       camera: CameraMotion, stage: ReviewStage?,
                       project: (CGPoint) -> CGPoint?) -> [CGPoint] {
        guard let current = focus.position(at:time,proposed:false), let point = current.point,
              let index = focus.lastSampleIndex(at:time) else { return [] }
        let detected = current.detected == true
        let foot = detected ? image?.position(at:time,proposed:false)?.point : project(point)
        guard let foot else { return [] }
        let anchored = stage?.reliableIce == true || current.registration != nil
        let cut = stage?.breaks.last { $0 <= time + 0.000001 }
        let start = max(cut ?? stage?.start ?? 0, time - (anchored ? 5.5 : 1.6))
        var history = [foot]
        var lastTime = time
        for s in focus.samples[...index].reversed() {
            guard let ice = s.point, s.time >= start, s.registration == current.registration,
                  s.detected == current.detected, lastTime - s.time <= s.maxGap(for:.focus),
                  time < (s.through ?? .infinity) else { break }
            if s.time < time - 0.00001 {
                let coordinate: CGPoint?
                if anchored {
                    coordinate = project(ice)
                } else if detected, let shift = camera.shift(from:s.time,to:time),
                          let raw = image?.position(at:s.time,proposed:false)?.point {
                    coordinate = CGPoint(x:raw.x+shift.x,y:raw.y+shift.y)
                } else { break }
                guard let p = coordinate, TacticalSpace.image.contains(p) else { break }
                if p != history.last { history.append(p) }
            }
            if s.breakBefore == true { break }
            lastTime = s.time
        }
        return history.reversed()
    }
}

/// A suggested path belongs to a particular decision frame. It must not
/// follow the current skater when they choose a different direction.
enum FilmRoute {
    static func visible(anchor: Double, at time: Double, breaks: [Double]) -> Bool {
        let low = min(time, anchor), high = max(time, anchor)
        return (-1.0...3.5).contains(time-anchor) &&
            !breaks.contains { $0 > low+0.000001 && $0 <= high+0.000001 }
    }

    static func video(_ path: [CGPoint], ice: [CGPoint], anchor: Double, at time: Double,
                      breaks: [Double], camera: CameraMotion, calibrated: Bool,
                      project: (CGPoint) -> CGPoint?) -> [CGPoint] {
        guard visible(anchor:anchor,at:time,breaks:breaks),
              path.count >= 2, path.allSatisfy(TacticalSpace.image.contains) else { return [] }
        // A paused seek can land a fraction of a frame away. The original
        // video coordinates are authoritative here, even without landmarks.
        if abs(time-anchor) <= 0.04 { return path }
        if calibrated, ice.count == path.count, ice.allSatisfy(RinkBoard.onSurface) {
            let mapped = ice.compactMap(project)
            return mapped.count == path.count && mapped.allSatisfy(TacticalSpace.image.contains) ? mapped : []
        }
        guard let offset = camera.shift(from:anchor,to:time) else { return [] }
        let translated = path.map { CGPoint(x:$0.x+offset.x, y:$0.y+offset.y) }
        return translated.allSatisfy(TacticalSpace.image.contains) ? translated : []
    }
}

struct StageVideoOverlay: View {
    let stage: ReviewStage?
    let time: Double
    let map: IceMap
    let focus: RinkToken
    let image: RinkToken?
    let camera: CameraMotion
    @AppStorage("David.showPlayerMarkers") private var markers = true

    var body: some View {
        Canvas { context, size in
            let inverse = map.registration.flatMap { RinkTransform($0.ice, $0.image) }
            func project(_ p: CGPoint) -> CGPoint? {
                map.registration == nil ? map.image(p) : inverse?.project(p)
            }
            func screen(_ p: CGPoint) -> CGPoint { CGPoint(x:p.x * size.width, y:p.y * size.height) }
            let points = VideoSkateTrail.points(at:time,focus:focus,image:image,camera:camera,
                                                stage:stage,project:project).map(screen)
            var forecast: [CGPoint] = []
            if let stage, stage.isFilm, let action = stage.action(at:time) {
                forecast = FilmRoute.video(action.video, ice:action.ice, anchor:action.time, at:time,
                    breaks:stage.breaks, camera:camera,
                    calibrated:stage.reliableIce || map.registration?.fixed == true, project:project)
                if abs(time-action.time) > 0.04, forecast.contains(where:{ map.projectOnIce($0) == nil }) {
                    forecast = []
                }
            }
            guard !points.isEmpty || !forecast.isEmpty else { return }
            var path = Path()
            if points.count > 1 { path.addLines(points) }
            StageDrawing.render(&context, stage:stage, time:time, bounds:CGRect(origin:.zero,size:size),
                                actual:path, current:points.last, protectSkates:markers,
                                forecast:forecast.map(screen)) { project($0).map(screen) }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum StageDrawing {
    static let actualColor = PlayPalette.focus
    static let suggestedColor = PlayPalette.suggestion
    private static let ink = Color(red:0.05, green:0.14, blue:0.21)

    static func draw(_ context: inout GraphicsContext, stage: ReviewStage, time: Double, layout: IceLayout) {
        let trace = stage.reliableIce ? StageTrace(points:stage.actual, times:stage.times, at:time,
                                                   breaks:stage.breaks, project:layout.display) : nil
        var forecast: [CGPoint] = []
        if stage.isFilm, let action = stage.action(at:time),
           FilmRoute.visible(anchor:action.time,at:time,breaks:stage.breaks),
           action.ice.count >= 2, action.ice.allSatisfy(RinkBoard.onSurface) {
            forecast = action.ice.map(layout.display)
        }
        guard trace != nil || !forecast.isEmpty else { return }
        render(&context,stage:stage,time:time,bounds:layout.frame,actual:trace?.elapsed ?? Path(),
               current:trace?.current,protectSkates:false,forecast:forecast,project:layout.display)
    }

    fileprivate static func render(_ context: inout GraphicsContext, stage: ReviewStage?, time: Double,
                                   bounds: CGRect, actual: Path, current: CGPoint?,
                                   protectSkates: Bool, forecast: [CGPoint], project: (CGPoint) -> CGPoint?) {
        let proposed = stage.flatMap { stage -> StageTrace? in
            guard !stage.isFilm else { return nil }
            return StageTrace(points:stage.suggested, times:stage.times, at:time, project:project)
        }
        let scale = max(0.8,min(1.3,min(bounds.width,bounds.height)/340))
        // A local context preserves the surrounding board's hit targets, ticks
        // and player labels. The film already has a marker under the skates.
        var layer = context
        var clip = Path(bounds)
        if protectSkates, let p = current {
            let r = min(bounds.width,bounds.height) * 0.034
            clip.addEllipse(in:CGRect(x:p.x-r, y:p.y-0.55*r, width:2*r, height:1.1*r))
        }
        layer.clip(to:clip,style:FillStyle(eoFill:true))

        func stroke(_ path: Path, color: Color, dash: [CGFloat], alpha: Double, width: CGFloat = 2.6) {
            var style = StrokeStyle(lineWidth:(width+1.6)*scale,lineCap:.round,lineJoin:.round,dash:dash)
            layer.stroke(path,with:.color(ink.opacity(0.68*alpha)),style:style)
            style.lineWidth = width*scale
            layer.stroke(path,with:.color(color.opacity(alpha)),style:style)
        }

        let dash: [CGFloat] = [7*scale,5*scale]
        stroke(actual,color:actualColor,dash:[],alpha:0.9,width:1.7)
        var tip = proposed?.tip
        if let b = forecast.last, let a = forecast.dropLast().reversed().first(where: {
            hypot(b.x-$0.x,b.y-$0.y) >= 3
        }) {
            // Protecting the marker must not erase a short AI arrow. Only the
            // actual trail is clipped around the skates in film mode.
            layer = context
            layer.clip(to:Path(bounds))
            var path = Path()
            path.addLines(forecast)
            stroke(path,color:suggestedColor,dash:dash,alpha:1)
            tip = (a,b)
        } else if let proposed {
            stroke(proposed.whole,color:suggestedColor,dash:dash,alpha:0.76)
        }
        if let (a,b) = tip {
            let angle = atan2(b.y-a.y,b.x-a.x)
            let length = min(11*scale,max(4,hypot(b.x-a.x,b.y-a.y)*0.48))
            var head = Path()
            for offset in [-0.54,0.54] {
                head.move(to:b)
                head.addLine(to:CGPoint(x:b.x-length*cos(angle+offset), y:b.y-length*sin(angle+offset)))
            }
            stroke(head,color:suggestedColor,dash:[],alpha:1)
        }
        if !protectSkates, let p = current {
            let r = 3.8*scale
            let dot = Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
            layer.fill(dot,with:.color(actualColor))
            layer.stroke(dot,with:.color(.white),lineWidth:1.4)
        }
    }
}
