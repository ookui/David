import SwiftUI

/// Points are stored relative to the displayed image, without letterboxing.
/// The same marks remain aligned when the window or sidebar changes size.
struct VideoStroke: Codable, Equatable, Identifiable {
    enum Style: String, Codable { case pen, arrow }
    enum Tint: String, CaseIterable, Codable, Identifiable {
        case gold = "金黄", blue = "冰蓝", rose = "玫红", white = "白色"
        var id: Self { self }
        var color: Color {
            switch self {
            case .gold: return Color(red: 1, green: 0.82, blue: 0.18)
            case .blue: return .reviewCyan
            case .rose: return Color(red: 1, green: 0.31, blue: 0.48)
            case .white: return .white
            }
        }
    }

    var id = UUID()
    var time: Double
    var points: [CGPoint]
    var style: Style = .pen
    var tint: Tint = .gold

    func visible(at instant: Double) -> Bool { abs(instant - time) <= 0.5 }
}

extension Color {
    static let reviewCyan = Color(red: 88 / 255, green: 231 / 255, blue: 239 / 255)
    static let reviewNavy = Color(red: 10 / 255, green: 27 / 255, blue: 37 / 255)
}

enum ReviewGeometry {
    static func fitted(_ size: CGSize, in available: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, available.width > 0, available.height > 0 else { return .zero }
        let scale = min(available.width / size.width, available.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    static func unit(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: max(0, min(1, point.x / max(size.width, 1))),
                y: max(0, min(1, point.y / max(size.height, 1))))
    }

    static func selection(from start: CGPoint, to end: CGPoint, in size: CGSize) -> CGRect {
        let w = abs(end.x - start.x)
        let h = abs(end.y - start.y)
        if isTap(from: start, to: end, in: size) {
            // Keep the exact mouse position, including at the edge. This
            // one-point marker carries no estimate of the player's size.
            let width = 1 / max(1, size.width), height = 1 / max(1, size.height)
            return CGRect(x: end.x - width / 2, y: end.y - height / 2, width: width, height: height)
        }
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: w, height: h)
    }

    static func isTap(from start: CGPoint, to end: CGPoint, in size: CGSize) -> Bool {
        abs(end.x - start.x) * size.width < 5 || abs(end.y - start.y) * size.height < 5
    }
}

struct ReviewOverlay: View {
    let trail: [CGPoint]
    let strokes: [VideoStroke]
    let selection: CGRect?

    var body: some View {
        Canvas { context, size in
            let scale = CGAffineTransform(scaleX: size.width, y: size.height)
            if trail.count >= 2 {
                var path = Path()
                path.addLines(trail.map { $0.applying(scale) })
                outlined(path, in: &context, color: .reviewCyan, width: 2.8)
            }
            for stroke in strokes {
                draw(stroke, in: &context, transform: scale)
            }
            if let selection {
                let frame = selection.applying(scale)
                if frame.width < 2 && frame.height < 2 {
                    let ring = CGRect(x: frame.midX - 5, y: frame.midY - 5, width: 10, height: 10)
                    outlined(Path(ellipseIn: ring), in: &context, color: .reviewCyan, width: 1.5)
                } else {
                    let border = Path(roundedRect: frame, cornerRadius: 4)
                    context.fill(border, with: .color(.reviewCyan.opacity(0.15)))
                    context.stroke(border, with: .color(.reviewNavy.opacity(0.65)), lineWidth: 4)
                    context.stroke(border, with: .color(.reviewCyan), lineWidth: 2)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func outlined(_ path: Path, in context: inout GraphicsContext, color: Color, width: CGFloat) {
        context.stroke(path, with: .color(.reviewNavy.opacity(0.75)),
                       style: StrokeStyle(lineWidth: width + 2.4, lineCap: .round, lineJoin: .round))
        context.stroke(path, with: .color(color),
                       style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private func draw(_ stroke: VideoStroke, in context: inout GraphicsContext, transform: CGAffineTransform) {
        guard let first = stroke.points.first?.applying(transform),
              let last = stroke.points.last?.applying(transform) else { return }
        let length = hypot(last.x - first.x, last.y - first.y)
        var path = Path()
        if stroke.points.count == 1 || (stroke.style == .arrow && length < 4) {
            path.addEllipse(in: CGRect(x: first.x - 7, y: first.y - 7, width: 14, height: 14))
        } else if stroke.style == .arrow {
            let theta = atan2(last.y - first.y, last.x - first.x)
            let head = min(14, length * 0.45)
            path.move(to: first)
            path.addLine(to: last)
            for direction in [theta + 0.5, theta - 0.5] {
                path.move(to: last)
                path.addLine(to: CGPoint(x: last.x - head * cos(direction), y: last.y - head * sin(direction)))
            }
        } else {
            path.addLines(stroke.points.map { $0.applying(transform) })
        }
        outlined(path, in: &context, color: stroke.tint.color, width: 3)
    }
}
