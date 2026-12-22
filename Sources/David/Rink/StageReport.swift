import Foundation
import CryptoKit

struct ReviewSettings: Codable, Equatable {
    var direction: AttackDirection = .unknown
    var possessions: [Int:RinkPossession] = [:]
    var boundaries: [Double] = []
    var response: StageResponse?
    var film: TacticalFilm?
    var tasks: [Int:AttackTask]?
    var splits: [Double]?

    /// The observed frame immediately before the playhead remains visible
    /// when playback pauses. The new decision starts at that exact sample.
    func marking(_ state: RinkPossession, at time: Double, in stage: ReviewStage) -> ReviewSettings? {
        let i = (stage.id-1)*2
        guard state == .gained || state == .lost, boundaries.indices.contains(i), boundaries[i] == stage.start,
              let cut = stage.times.last(where:{ $0 <= time + 1e-6 }),
              (!stage.isFilm || time-cut <= 0.145),
              cut-stage.start >= StageReview.minimumStage, stage.end-cut >= StageReview.minimumStage else { return nil }
        var next = self
        next.response = nil
        next.film = nil
        next.splits = (splits ?? []) + [cut]
        next.boundaries.insert(contentsOf:[cut,cut],at:i+1)
        next.possessions = Dictionary(uniqueKeysWithValues:possessions.map { ($0.key > stage.id ? $0.key+1 : $0.key,$0.value) })
        next.possessions[stage.id+1] = state
        next.tasks = tasks.map { values in
            Dictionary(uniqueKeysWithValues:values.map { ($0.key > stage.id ? $0.key+1 : $0.key,$0.value) })
        }
        return next
    }

    /// States as they apply to each stage: an unmarked stage continues the
    /// previous one, and a transition becomes attack or defense afterwards.
    func effective(count: Int? = nil) -> [Int: RinkPossession] {
        var result: [Int: RinkPossession] = [:]
        var carry = RinkPossession.unknown
        var lastMark: Double?
        for id in 1...max(1, count ?? max(32, boundaries.count / 2)) {
            let i = 2 * (id - 1)
            if let set = possessions[id] {
                carry = set
                lastMark = boundaries.indices.contains(i) ? boundaries[i] : nil
            } else if i >= 2, boundaries.indices.contains(i),
                      abs(boundaries[i]-boundaries[i-1]) > 0.001 || boundaries[i] - (lastMark ?? -.infinity) > 6 {
                // Never propagate a turnover across a tracking/camera gap or
                // assume the same side controls the rest of a long shift.
                carry = .unknown
            } else { carry = carry.after }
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
        next.tasks = nil
        // A trim or a new camera cut can change the index. Restore only marks
        // whose decision frame is still the same, never by ordinal alone.
        for stage in stages {
            if let i = stride(from: 0, to: boundaries.count, by: 2).first(where: {
                abs(boundaries[$0] - stage.start) < 0.001
            }) {
                let old = i / 2 + 1
                next.possessions[stage.id] = possessions[old]
                if let task = tasks?[old] {
                    if next.tasks == nil { next.tasks = [:] }
                    next.tasks?[stage.id] = task
                }
            }
        }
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
    var batches: [FilmBatch] = []
    var isFilm: Bool { !batches.isEmpty }

    func state(_ stage: ReviewStage) -> RinkPossession {
        stage.phaseState ?? (isFilm ? settings.possessions[stage.id] : settings.effective()[stage.id]) ?? .unknown
    }

    func current(at t: Double) -> ReviewStage? {
        stages.last { $0.start <= t+0.00005 && $0.end+0.00005 >= t }
    }

    func decision(_ stage: ReviewStage) -> StageVerdict? {
        settings.response?.decisions.first { $0.id == stage.id && stage.accepts($0.choice) }
    }

    static func prepare(play: RinkPlay, start: Double, end: Double, number: String, timeline: IceTimeline,
                        settings saved: ReviewSettings?, demo: Bool, rawFocus: RinkToken? = nil) -> StageReport {
        if !demo {
            return filmReport(play:play,rawFocus:rawFocus,start:start,end:end,timeline:timeline,settings:saved ?? ReviewSettings())
        }
        var prefs = saved ?? ReviewSettings()
        let bounds = demo ? IceZone.full.visibleIce : timeline.visible
        func analyze() -> [ReviewStage] {
            StageReview.analyze(play:play,start:start,end:end,direction:prefs.direction,
                                visible:bounds,possessions:prefs.effective(),tasks:prefs.tasks ?? [:],splits:prefs.splits ?? [],
                                reliable:{ demo || timeline.hasReliableGeometry(at:$0) },
                                videoPoint:{ timeline.map(at:$0,continuous:true).image($1) },
                                canDisplay:{ time,point in demo || timeline.map(at:time,continuous:true).image(point) != nil })
        }
        var stages = analyze()
        let effective = prefs.resolved(for:stages)
        if effective.effective() != prefs.effective() || effective.tasks != prefs.tasks {
            prefs = effective
            stages = analyze()
        } else { prefs = effective }
        guard !stages.isEmpty else { return StageReport(settings:prefs) }
        let zones = stages.map { "第\($0.id)段 " + timeline.map(at:$0.start,continuous:true).title }
        let description = demo ? "这是虚构的演示回合。" : zones.joined(separator:"，") + "。估算投影受镜头平移和透视影响。"
        let prompt = StageCoach.prompt(stages:stages,play:play,number:number,possession:.unknown,
                                       direction:prefs.direction,context:description,possessions:prefs.effective(),tasks:prefs.tasks ?? [:])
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
    /// A stray click on the board used to store a position for our player. When
    /// the video shows them metres away a moment before and after, the
    /// video is right. The stored edit is left alone, only not used.
    private func plausible(_ edits: RinkPlay, beside seen: RinkPlay) -> RinkPlay {
        guard let focus = seen.tokens.first(where:{ $0.role == .focus }),
              let index = edits.tokens.firstIndex(where:{ $0.role == .focus }) else { return edits }
        var result = edits
        result.tokens[index].samples.removeAll { s in
            guard s.detected != true, let p = s.point else { return false }
            func away(_ other: RinkSample?) -> Bool {
                guard let other, let q = other.point else { return false }
                let gap = abs(other.time-s.time)
                return gap <= 0.7 && RinkGeometry.metres(p.x-q.x,p.y-q.y) > 1.5+9*gap
            }
            return away(focus.samples.last { $0.time <= s.time && $0.point != nil })
                && away(focus.samples.first { $0.time > s.time && $0.point != nil })
        }
        return result
    }

    /// Everybody on the ice, in picture coordinates.
    func picturePlay(boxes: [PlayerBox], start: Double, end: Double, color: JerseyColor, timeline: IceTimeline) -> RinkPlay {
        timeline.withoutBench(synchronizedPlay(boxes:boxes,start:start,end:end,color:color,imageSpace:true),
                              keeping:Set((imageEdits?.tokens ?? []).map(\.id)))
    }

    func onIce(boxes: [PlayerBox], start: Double, end: Double, color: JerseyColor,
               timeline: IceTimeline, demo: Bool) -> RinkPlay {
        guard !demo else { return actual }
        let source = picturePlay(boxes:boxes,start:start,end:end,color:color,timeline:timeline)
        let normalized = timeline.project(source)
        var merged = combined(normalized.tokens,with:plausible(actual,beside:normalized))
        merged.arrows += normalized.arrows
        return merged
    }
}
