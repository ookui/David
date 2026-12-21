import Foundation
import CoreGraphics

enum JerseyColor: String, CaseIterable, Codable, Identifiable, Sendable {
    case any = "不限", red = "红色", blue = "蓝色", white = "白色", black = "黑色"
    case yellow = "黄色", green = "绿色", orange = "橙色", purple = "紫色"

    var id: String { rawValue }

    /// Classify the dominant cloth, allowing shadows and normal camera white balance.
    func matches(red r: Double, green g: Double, blue b: Double) -> Bool {
        if self == .any { return true }
        let high = max(r, g, b)
        let delta = high - min(r, g, b)
        let saturation = delta / max(0.001, high)
        // Blue hockey sweaters can look almost black in backlit arenas.
        // Require a real blue advantage to avoid neutral ice and shadows.
        if self == .blue && high < 0.50 && b > r + 0.018 && b > g + 0.022 && b > 0.092 { return true }
        if self == .white { return high >= 0.64 && saturation < 0.21 }
        if self == .black { return high < 0.30 && (high < 0.15 || saturation < 0.40) }
        guard high >= 0.15, saturation >= 0.29 else { return false }
        var hue: Double
        if high == r { hue = (g - b) / delta }
        else if high == g { hue = 2 + (b - r) / delta }
        else { hue = 4 + (r - g) / delta }
        hue *= 60
        if hue < 0 { hue += 360 }
        switch self {
        case .red: return hue < 19 || hue >= 332
        case .orange: return (19..<43).contains(hue)
        case .yellow: return (43..<71).contains(hue)
        case .green: return (71..<178).contains(hue)
        case .blue: return (178..<254).contains(hue)
        case .purple: return (254..<332).contains(hue)
        default: return false
        }
    }
}

/// Seconds in the source movie. Rectangles refer to the displayed, correctly
/// oriented image; both axes are normalized and y increases downwards.
struct PlayerBox: Codable, Sendable, Equatable {
    var time: Double
    var rect: CGRect
    var confidence: Double = 1
    var numberSeen: Bool = false
    /// Torso-only evidence cannot locate the skater's feet on a rink plane.
    var upperBodyOnly: Bool? = nil
    /// A failed search between two readings must stay empty during playback.
    var breakBefore: Bool? = nil
    var selected: Bool? = nil

    /// Old versions stored the fixed-size click search area unchanged
    /// when no human was found. It never was an upper-body observation.
    var unresolvedClick: Bool {
        selected == true && !numberSeen && upperBodyOnly == true && abs(rect.height - 0.19) < 0.000001
    }
}

struct DetectedShift: Codable, Sendable, Equatable {
    var start: Double
    var end: Double
    /// Ranking heuristic for reviewing the evidence, not a calibrated probability.
    var confidence: Double
    var boxes: [PlayerBox]
}

enum ShiftDetectionError: LocalizedError {
    case number, clip, unreadable, noFrames, rendering

    var errorDescription: String? {
        switch self {
        case .number: return "请填写 1 至 3 位数字的球衣号码。"
        case .clip: return "请选择画面内的球员，跟踪范围须包含起点以外的画面。"
        case .unreadable: return "录像没有可读取的视频轨道，或时长无效。"
        case .noFrames: return "未能读取所选时段的画面，请检查录像格式和时间范围。"
        case .rendering: return "无法生成用于识别球衣的画面。"
        }
    }
}

enum ShiftDetector {
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    static func flipY(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Strict matching rejects timestamps, scoreboards, and partial numbers.
    static func jerseyNumber(_ text: String) -> String? {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        if raw.hasPrefix("#") { raw.removeFirst() }
        raw = raw.trimmingCharacters(in: .whitespaces)
        guard (1...3).contains(raw.utf8.count),
              raw.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return raw
    }

    /// Merge overlapping padded windows only. The observations stay sparse:
    /// never imply the player was continuously visible between sightings.
    static func shifts(from sightings: [PlayerBox], duration: Double, interval: Double,
                       padding: Double) -> [DetectedShift] {
        let pad = max(0, padding)
        let observations = sightings.filter { $0.time >= 0 && $0.time < duration }
            .sorted { $0.time < $1.time }
        var result: [DetectedShift] = []
        var group: [PlayerBox] = []
        func finish() {
            guard let first = group.first, let last = group.last else { return }
            let recognized = group.filter(\.numberSeen)
            let confirmed = recognized.isEmpty ? group : recognized
            let confidence = confirmed.reduce(0) { $0 + $1.confidence } / Double(confirmed.count)
            let start = max(0, first.time - pad)
            let end = min(duration, max(last.time + pad, first.time + min(interval, 0.5)))
            result.append(.init(start: start, end: end, confidence: confidence, boxes: group))
            group = []
        }
        for box in observations {
            if let last = group.last, box.time - last.time > max(2 * pad, interval * 1.1) {
                finish()
            }
            group.append(box)
        }
        finish()
        return result
    }
}
