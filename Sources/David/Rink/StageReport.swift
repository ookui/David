import Foundation
import CryptoKit

struct ReviewSettings: Codable, Equatable {
    var direction: AttackDirection = .unknown
    var possessions: [Int:RinkPossession] = [:]
    var boundaries: [Double] = []
    var response: StageResponse?

    /// States as they apply to each stage: an unmarked stage continues the
    /// previous one, and a transition becomes attack or defense afterwards.
    func effective(count: Int = 32) -> [Int: RinkPossession] {
        var result: [Int: RinkPossession] = [:]
        var carry = RinkPossession.unknown
        for id in 1...max(1, count) {
            if let set = possessions[id] { carry = set }
            else { carry = carry.after }
            if carry != .unknown { result[id] = carry }
        }
        return result
    }
    func inherited(_ id: Int) -> Bool { possessions[id] == nil && effective()[id] != nil }

    func resolved(for stages: [ReviewStage]) -> ReviewSettings {
        let times = stages.flatMap { [$0.start,$0.end] }
        guard times != boundaries else { return self }
        var next = self
        next.boundaries = times
        next.possessions = [:]
        next.response = nil
        return next
    }
}

struct StageResponse: Codable, Equatable {
    let key: String
    let model: String
    let decisions: [StageVerdict]
}

struct StageReport: Equatable {
    var stages: [ReviewStage] = []
    var settings = ReviewSettings()
    var prompt = ""
    var key = ""

    func current(at t: Double) -> ReviewStage? {
        stages.last { $0.start <= t+0.00001 && $0.end+0.00001 >= t }
    }

    func decision(_ stage: ReviewStage) -> StageVerdict? {
        settings.response?.decisions.first { $0.id == stage.id && stage.options.indices.contains($0.choice) }
    }

    static func prepare(play: RinkPlay, start: Double, end: Double, number: String, timeline: IceTimeline,
                        settings saved: ReviewSettings?, demo: Bool) -> StageReport {
        var prefs = saved ?? ReviewSettings()
        let bounds = demo ? IceZone.full.visibleIce : timeline.visible
        func analyze() -> [ReviewStage] {
            StageReview.analyze(play:play,start:start,end:end,direction:prefs.direction,
                                visible:bounds,possessions:prefs.effective(),
                                canDisplay:{ time,point in demo || timeline.map(at:time,continuous:true).image(point) != nil })
        }
        var stages = analyze()
        let effective = prefs.resolved(for:stages)
        if effective.possessions != prefs.possessions {
            prefs = effective
            stages = analyze()
        } else { prefs = effective }
        guard !stages.isEmpty else { return StageReport(settings:prefs) }
        let zones = stages.map { "第\($0.id)段 " + timeline.map(at:$0.start,continuous:true).title }
        let description = demo ? "这是虚构的演示回合。" : zones.joined(separator:"，") + "。估算投影受镜头平移和透视影响。"
        let prompt = StageCoach.prompt(stages:stages,play:play,number:number,possession:.unknown,
                                       direction:prefs.direction,context:description,possessions:prefs.effective())
        // Never reapply answers to different tracks, changed roles or new geometry.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var digest = SHA256()
        digest.update(data:Data(prompt.utf8))
        if let bytes = try? encoder.encode(stages) { digest.update(data:bytes) }
        let key = Data(digest.finalize()).base64EncodedString()
        if prefs.response?.key != key { prefs.response = nil }
        if let response = prefs.response {
            stages = stages.map { stage in
                guard let answer = response.decisions.first(where: { $0.id == stage.id }) else { return stage }
                return stage.select(answer.choice)
            }
        }
        return StageReport(stages:stages,settings:prefs,prompt:prompt,key:key)
    }
}

extension RinkBoard {
    /// Camera tracks, archived image annotations and rink edits are merged
    /// once. The surface, AI and simulation all consume this same play.
    func onIce(boxes: [PlayerBox], start: Double, end: Double, color: JerseyColor,
               timeline: IceTimeline, demo: Bool) -> RinkPlay {
        guard !demo else { return actual }
        let source = synchronizedPlay(boxes:boxes,start:start,end:end,color:color,imageSpace:true)
        let normalized = timeline.project(source)
        var merged = combined(normalized.tokens,with:actual)
        merged.arrows += normalized.arrows
        return merged
    }
}
