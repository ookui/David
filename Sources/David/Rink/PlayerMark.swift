import SwiftUI

/// Colours of the whiteboard. Real rinks use the same blue and red as the two
/// teams, so on the board the paint steps back to a pale print and only people
/// carry strong colour.
enum BoardInk {
    typealias RGB = SIMD3<Double>
    static let ice = RGB(0.97, 0.985, 1.00)
    static let blueLine = RGB(0.76, 0.84, 0.92)
    static let redLine = RGB(0.92, 0.79, 0.80)
    static let boards = RGB(0.62, 0.69, 0.76)
    static let teammate = RGB(0.04, 0.27, 0.78)
    static let opponent = RGB(0.72, 0.07, 0.12)
    static let unknown = RGB(0.36, 0.41, 0.49)
    static let referee = RGB(0.13, 0.13, 0.13)

    static func color(_ c: RGB) -> Color { Color(red: c.x, green: c.y, blue: c.z) }

    /// WCAG contrast ratio, 1 (same) to 21.
    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        func light(_ c: RGB) -> Double {
            func linear(_ v: Double) -> Double { v <= 0.04045 ? v/12.92 : pow((v+0.055)/1.055, 2.4) }
            return 0.2126*linear(c.x) + 0.7152*linear(c.y) + 0.0722*linear(c.z)
        }
        let x = light(a), y = light(b)
        return (max(x, y)+0.05) / (min(x, y)+0.05)
    }
}

/// One person on the whiteboard. Shape says the side as well as colour does:
/// teammates are discs, opponents diamonds with a cross, and anyone not yet
/// told apart is hollow. A goalkeeper is a small figure in full gear: wide leg
/// pads, blocker, catching glove and stick, in the colour of the side.
enum PlayerMark {
    static func isKeeper(_ token: RinkToken) -> Bool {
        token.keeper == true && (token.role == .teammate || token.role == .opponent)
    }

    /// The goalkeeper around (0, 0), about 2.5 units high.
    private struct KeeperGear {
        let body: Path, pads: Path, rolls: Path, stick: Path, outline: Path
        static let shared = KeeperGear()
        init() {
            func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double, turn: Double = 0) -> Path {
                Path(roundedRect: CGRect(x: -w/2, y: -h/2, width: w, height: h), cornerRadius: r)
                    .applying(CGAffineTransform(translationX: x, y: y).rotated(by: turn))
            }
            func arm(_ to: CGPoint, _ side: Double) -> Path {
                var line = Path()
                line.move(to: CGPoint(x: side*0.42, y: -0.36))
                line.addLine(to: to)
                return line.strokedPath(StrokeStyle(lineWidth: 0.40, lineCap: .round))
            }
            let head = Path(ellipseIn: CGRect(x: -0.37, y: -1.30, width: 0.74, height: 0.74))
            // Blocker on one hand, the round catching glove on the other.
            let parts = [head, box(0, -0.12, 1.22, 1.04, 0.32), arm(CGPoint(x: -0.98, y: -0.02), -1), arm(CGPoint(x: 0.94, y: -0.24), 1),
                         box(-1.06, 0.02, 0.46, 0.72, 0.10), Path(ellipseIn: CGRect(x: 0.72, y: -0.66, width: 0.76, height: 0.76))]
            body = parts.dropFirst().reduce(parts[0]) { $0.union($1) }
            let left = box(-0.45, 0.72, 0.68, 1.08, 0.20, turn: 0.14), right = box(0.45, 0.72, 0.68, 1.08, 0.20, turn: -0.14)
            pads = left.union(right)
            var lines = Path()
            for (x, turn) in [(-0.45, 0.14), (0.45, -0.14)] {
                var line = Path()
                line.move(to: CGPoint(x: -0.34, y: -0.06)); line.addLine(to: CGPoint(x: 0.34, y: -0.06))
                lines.addPath(line, transform: CGAffineTransform(translationX: x, y: 0.72).rotated(by: turn))
            }
            rolls = lines
            var shaft = Path()
            shaft.move(to: CGPoint(x: -1.06, y: 0.10)); shaft.addLine(to: CGPoint(x: -1.22, y: 1.16)); shaft.addLine(to: CGPoint(x: -0.86, y: 1.22))
            stick = shaft
            outline = body.union(pads).union(shaft.strokedPath(StrokeStyle(lineWidth: 0.17, lineCap: .round, lineJoin: .round)))
        }
    }

    private static func place(_ path: Path, at c: CGPoint, _ r: CGFloat) -> Path {
        path.applying(CGAffineTransform(translationX: c.x, y: c.y).scaledBy(x: r, y: r))
    }

    static func keeperOutline(at c: CGPoint, radius r: CGFloat) -> Path { place(KeeperGear.shared.outline, at: c, r) }

    static func drawKeeper(_ role: RinkRole, at c: CGPoint, radius r: CGFloat, in context: inout GraphicsContext) {
        let gear = KeeperGear.shared, tint = GraphicsContext.Shading.color(role.tint)
        let gap = max(1.2, min(2.2, r*0.2)), thin = max(1, r*0.13)
        var lifted = context
        lifted.addFilter(.shadow(color: .black.opacity(0.35), radius: gap, x: 0, y: gap*0.4))
        lifted.stroke(keeperOutline(at: c, radius: r), with: .color(.white), style: StrokeStyle(lineWidth: gap*2, lineJoin: .round))
        context.stroke(place(gear.stick, at: c, r), with: tint, style: StrokeStyle(lineWidth: max(1.2, r*0.17), lineCap: .round, lineJoin: .round))
        context.fill(place(gear.body, at: c, r), with: tint)
        let pads = place(gear.pads, at: c, r)
        context.fill(pads, with: .color(.white))
        context.stroke(pads, with: tint, lineWidth: thin*1.15)
        context.stroke(place(gear.rolls, at: c, r), with: tint, lineWidth: thin)
        if role == .opponent { drawCross(at: CGPoint(x: c.x, y: c.y-r*0.20), arm: r*0.21, width: max(1.1, r*0.14), in: &context) }
    }

    private static func drawCross(at c: CGPoint, arm k: CGFloat, width: CGFloat, in context: inout GraphicsContext) {
        var cross = Path()
        cross.move(to: CGPoint(x: c.x-k, y: c.y-k)); cross.addLine(to: CGPoint(x: c.x+k, y: c.y+k))
        cross.move(to: CGPoint(x: c.x-k, y: c.y+k)); cross.addLine(to: CGPoint(x: c.x+k, y: c.y-k))
        context.stroke(cross, with: .color(.white), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }

    static func radius(_ role: RinkRole, board height: CGFloat) -> CGFloat {
        // Small enough that a scramble in front of the net stays readable.
        switch role {
        case .puck: 4
        case .focus: min(12, max(9, height*0.035))
        case .teammate: min(8.4, max(5.5, height*0.022))
        case .opponent: min(9.8, max(6.4, height*0.026))
        case .unknown, .referee: min(7.2, max(4.8, height*0.019))
        }
    }

    /// The same for both sides; the whole figure is about 2.5 times as high.
    static func keeperRadius(board height: CGFloat) -> CGFloat { radius(.teammate, board: height)*1.25 }

    static func outline(_ role: RinkRole, at c: CGPoint, radius r: CGFloat) -> Path {
        guard role == .opponent else {
            return Path(ellipseIn: CGRect(x: c.x-r, y: c.y-r, width: 2*r, height: 2*r))
        }
        // A square standing on its corner, corners slightly rounded.
        let side = r * 1.52
        let square = Path(roundedRect: CGRect(x: -side/2, y: -side/2, width: side, height: side), cornerRadius: side*0.16)
        return square.applying(CGAffineTransform(translationX: c.x, y: c.y).rotated(by: .pi/4))
    }

    static func draw(_ role: RinkRole, at c: CGPoint, radius r: CGFloat, in context: inout GraphicsContext) {
        let shape = outline(role, at: c, radius: r)
        // A white gap, then a soft edge: marks stay whole on lines and on each other.
        let gap = max(1.2, min(2.2, r*0.2))
        var lifted = context
        lifted.addFilter(.shadow(color: .black.opacity(0.35), radius: gap, x: 0, y: gap*0.4))
        lifted.stroke(shape, with: .color(.white), lineWidth: gap*2)
        if role == .unknown {
            context.fill(shape, with: .color(.white))
            let inner = outline(role, at: c, radius: r - r*0.13)
            context.stroke(inner, with: .color(role.tint), lineWidth: max(1.4, r*0.28))
            return
        }
        context.fill(shape, with: .color(role.tint))
        if role == .opponent {
            drawCross(at: c, arm: r*0.30, width: max(1.2, r*0.19), in: &context)
        }
    }
}

/// The same mark, small, for the key under the board.
struct PlayerKey: View {
    let role: RinkRole
    var keeper = false
    var body: some View {
        Canvas { context, size in
            let r = min(size.width, size.height)/2 - 2
            if keeper {
                PlayerMark.drawKeeper(role, at: CGPoint(x: size.width/2, y: size.height/2), radius: r*0.84, in: &context)
                return
            }
            PlayerMark.draw(role, at: CGPoint(x: size.width/2, y: size.height/2),
                            radius: role == .opponent ? r+1 : r-0.4, in: &context)
        }
        .frame(width: keeper ? 19 : 15, height: keeper ? 19 : 15)
        .accessibilityHidden(true)
    }
}
