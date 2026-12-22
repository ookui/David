import SwiftUI

/// Colour says who; line style says what. Gold belongs to the child alone and
/// blue to teammates on every surface. That pair stays apart on white ice, over
/// dark jerseys and with red-green colour blindness. An AI suggestion is never
/// something a player did, so it never shares either colour.
enum PlayPalette {
    static let focusRGB = SIMD3<Double>(1.00, 0.76, 0.10)
    static let focus = Color(red: 1.00, green: 0.76, blue: 0.10)
    /// The same hue, dark enough for text and discs on a light surface.
    static let focusDeep = Color(red: 0.94, green: 0.60, blue: 0.02)
    static let teammate = Color(red: 0.11, green: 0.45, blue: 0.95)
    static let suggestion = Color(red: 0.68, green: 0.36, blue: 0.98)
}

/// Key for the markings drawn over the movie.
struct PlayLegend: View {
    var links = true
    var suggestion = false
    var body: some View {
        HStack(spacing: 14) {
            key("本人") { Circle().strokeBorder(PlayPalette.focusDeep, lineWidth: 3).frame(width: 11, height: 11) }
            key("滑行轨迹") { Capsule().fill(PlayPalette.focusDeep).frame(width: 16, height: 3) }
            if links {
                key("队友") { Circle().strokeBorder(PlayPalette.teammate, lineWidth: 1.2).frame(width: 9, height: 9) }
                key("队形") { Capsule().fill(PlayPalette.teammate).frame(width: 16, height: 1.2) }
            }
            if suggestion {
                key("AI 建议") {
                    HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Capsule().fill(PlayPalette.suggestion).frame(width: 5, height: 3) } }
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }
    private func key<Mark: View>(_ title: String, @ViewBuilder _ mark: () -> Mark) -> some View {
        HStack(spacing: 5) { mark(); Text(title) }
    }
}
