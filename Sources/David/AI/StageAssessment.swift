import Foundation

/// Team possession alone does not identify the puck carrier. This is a
/// per-decision annotation, never a guess based on proximity or shirt colour.
enum AttackTask: String, CaseIterable, Codable {
    case unknown = "尚未确认"
    case support = "无球接应"
    case carry = "本人持球"
}

struct StageAssessment: Codable, Equatable {
    enum Judgment: String, Codable {
        case keep = "跑位合理"
        case adjust = "建议调整"
        case check = "需核对"
    }

    let judgment: Judgment
    let basis: String
    let cue: String

    init(_ judgment: Judgment, _ basis: String, _ cue: String) {
        self.judgment = judgment
        self.basis = basis
        self.cue = cue
    }
}
