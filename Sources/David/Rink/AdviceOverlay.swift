import SwiftUI

extension LibraryStore {
    func showAdvice(match: UUID, clip: UUID, id: UUID) {
        guard let game = archive.matches.first(where: { $0.id == match }),
              let item = game.clips.first(where: { $0.id == clip }),
              let route = item.board.advice?.first(where: { $0.id == id }) else { return }
        choose(game, clip:item)
        seek = route.time
        requestedAdvice = id
        section = .coach
    }
}

struct VideoAdvice: Identifiable, Equatable {
    let id: UUID
    let time: Double
    let origin: CGPoint
    let end: CGPoint
    let pass: Bool
    let label: String
}

extension TacticalAdvice {
    // The arrow belongs to the paused decision, not to the player after a pan.
    func active(at position: Double) -> Bool { abs(position - time) < 0.08 }

    func onIce(_ map: IceMap) -> TacticalAdvice? {
        guard space == .image else { return self }
        guard let a = map.project(origin), let b = map.project(end) else { return nil }
        return TacticalAdvice(id:id,time:time,space:.rink,registrationID:map.registration?.id,
                              origin:a,end:b,pass:pass,label:label,reply:reply)
    }

    func video(on board: RinkBoard) -> VideoAdvice? {
        var a = origin, b = end
        if space == .estimated {
            guard let projection, let first = projection.image(a), let last = projection.image(b) else { return nil }
            a = first
            b = last
        } else if space == .rink {
            guard let registrationID, let setup = board.registration(at:time), setup.id == registrationID,
                  let first = setup.imagePoint(for:a), let last = setup.imagePoint(for:b) else { return nil }
            a = first
            b = last
        }
        guard TacticalSpace.image.contains(a), TacticalSpace.image.contains(b) else { return nil }
        return VideoAdvice(id:id,time:time,origin:a,end:b,pass:pass,label:label)
    }
}

extension RinkBoard {
    var videoAdvice: [VideoAdvice] { (advice ?? []).compactMap { $0.video(on:self) } }
}

struct VideoAdviceOverlay: View {
    var advice: [VideoAdvice]
    var time: Double
    var body: some View {
        Canvas { context, size in
            guard let item = advice.first(where: { abs(time - $0.time) < 0.08 }) else { return }
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x:p.x * size.width, y:p.y * size.height) }
            AdviceDrawing.draw(&context, from:point(item.origin), to:point(item.end),
                               pass:item.pass,label:item.label,bounds:CGRect(origin:.zero,size:size))
        }
        .allowsHitTesting(false)
    }
}

enum AdviceDrawing {
    static func draw(_ context: inout GraphicsContext, from a: CGPoint, to b: CGPoint,
                     pass: Bool, label: String, bounds: CGRect, inset: CGFloat = 0) {
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length > 0.5, bounds.width > 30, bounds.height > 30 else { return }
        let angle = atan2(b.y - a.y, b.x - a.x)
        let head = min(13, max(5, length * 0.30))
        let ink = Color(red:0.08,green:0.13,blue:0.22)
        let gold = Color(red:1,green:0.78,blue:0.10)
        var line = Path(), tip = Path()
        let offset = min(inset,length * 0.5)
        line.move(to:CGPoint(x:a.x+offset*cos(angle),y:a.y+offset*sin(angle)))
        line.addLine(to:b)
        for offset in [-0.50,0.50] {
            tip.move(to:b)
            tip.addLine(to:CGPoint(x:b.x - head * cos(angle + offset), y:b.y - head * sin(angle + offset)))
        }
        for (color,w) in [(ink,CGFloat(5.8)), (gold,CGFloat(3.0))] {
            context.stroke(line,with:.color(color),style:StrokeStyle(lineWidth:w,lineCap:.round,dash:pass ? [7,7] : []))
            context.stroke(tip,with:.color(color),style:StrokeStyle(lineWidth:w,lineCap:.round))
        }
        let title = Text("AI · " + String(label.prefix(12))).font(.system(size:11,weight:.semibold)).foregroundStyle(gold)
        let resolved = context.resolve(title)
        let size = resolved.measure(in:CGSize(width:bounds.width - 22,height:22))
        let half = (size.width + 14)/2
        let x = min(bounds.maxX-half-2,max(bounds.minX+half+2,b.x))
        let y = b.y < bounds.minY+38 ? b.y+22 : b.y-22
        let rect = CGRect(x:x-half,y:y-11,width:half*2,height:22)
        context.fill(Path(roundedRect:rect,cornerRadius:6),with:.color(ink.opacity(0.94)))
        context.draw(resolved,at:CGPoint(x:x,y:y))
    }
}
