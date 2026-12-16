import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

enum SectionID: String, CaseIterable, Identifiable {
    case library = "资料库", growth = "成长档案", source = "原片与识别"
    case review = "核验与观察", track = "轨迹修正", rink = "实况白板", simulate = "战术推演", coach = "AI 分段复盘", technique = "技术分析"
    var id: Self { self }
    /// Top-level entries. Every clip page is reached through “片段复盘”.
    static let sidebarItems: [SectionID] = [.library, .growth, .source, .review]
    static let tactics: [SectionID] = [.rink, .simulate, .coach]
    var isClipPage: Bool { ![.library, .growth, .source].contains(self) }
    var isTactics: Bool { SectionID.tactics.contains(self) }
    var sidebar: SectionID { self }
    var sidebarTitle: String { rawValue }
    var title: String { isClipPage ? "片段复盘 · " + rawValue : rawValue }
    var icon: String {
        switch self {
        case .library: return "rectangle.stack.fill"
        case .growth: return "chart.xyaxis.line"
        case .source: return "viewfinder"
        case .review: return "play.rectangle.fill"
        case .track: return "point.topleft.down.to.point.bottomright.curvepath"
        case .rink: return "sportscourt"
        case .simulate: return "arrow.triangle.branch"
        case .coach: return "sparkles"
        case .technique: return "figure.ice.hockey"
        }
    }
}
/// Page tabs inside the clip workspace.
enum ClipTab: String, CaseIterable, Identifiable {
    case verify = "核验与观察", track = "轨迹修正", tactics = "战术复盘", technique = "技术分析"
    var id: Self { self }
    init(_ section: SectionID) {
        switch section {
        case .track: self = .track
        case .rink, .simulate, .coach: self = .tactics
        case .technique: self = .technique
        default: self = .verify
        }
    }
}
func clock(_ seconds: Double) -> String {
    guard seconds.isFinite else { return "––:––" }
    let s = Int(max(seconds,0))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s/3600, s/60%60, s%60) : String(format: "%02d:%02d", s/60, s%60)
}
func shortDate(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy.MM.dd"
    return f.string(from: date)
}
struct LocalError: LocalizedError {
    var value: String
    init(_ value: String) { self.value = value }
    var errorDescription: String? { value }
}
struct MovieSource: Codable, Identifiable {
    var id = UUID()
    var url: URL
    var duration: Double
    var label: String
    var scanned = false
    var candidateFrames: [[PlayerBox]]? = nil
    var preferredInterval: Double { duration <= 60 ? 0.25 : 1.0 }
    var strokes: [VideoStroke] = []
    /// Our attack direction in this recording. Teams change ends between
    /// periods, so it belongs to the recording, and every clip in it uses it.
    var attack: AttackDirection? = nil
    static func load(_ url: URL, label: String) async throws -> Self {
        let asset = AVURLAsset(url: url)
        let length = try await asset.load(.duration).seconds
        guard length.isFinite, length > 0, try await asset.load(.isPlayable),
              try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw LocalError("无法播放「\(url.lastPathComponent)」，请选用 Mac 可解码的视频文件。")
        }
        return Self(url: url, duration: length, label: label)
    }
}
/// Identity check only: is the tracked skater really our player in this clip?
/// Whether a clip is worth reviewing is expressed by `favorite` and its moments.
enum ReviewStatus: String, Codable, CaseIterable {
    case pending = "待核验", kept = "是本人", unclear = "看不清", excluded = "非本人"
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        let legacy: [String: ReviewStatus] = ["待确认": .pending, "已确认": .kept, "画面不清": .unclear, "已排除": .excluded]
        guard let value = Self(rawValue: raw) ?? legacy[raw] else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "未知的核验状态 \(raw)"))
        }
        self = value
    }
    var color: Color {
        switch self {
        case .pending: return .orange
        case .kept: return .teal
        case .unclear: return .purple
        case .excluded: return .secondary
        }
    }
}
enum TopicKind: String, CaseIterable {
    case tactic = "战术", technique = "技术"
    var topics: [Topic] { self == .tactic ? Topic.tactics : Topic.techniques }
}
/// One taxonomy for both tactical decisions and skating technique. Technique
/// topics share their raw values with `TechniqueFocus`.
enum Topic: String, Codable, CaseIterable {
    case none = "未分类"
    case support = "无球接应", again = "传球后再接应", recover = "丢球后回防", turn = "接球与转身"
    case posture = "滑行姿态", stance = "基本站姿", stick = "持杆姿态", defense = "防守蹬冰"
    case edges = "转向技术", puck = "控球技术", shot = "传射技术"
    static let tactics: [Topic] = [.support, .again, .recover, .turn]
    static let techniques: [Topic] = [.posture, .stance, .stick, .defense, .edges, .puck, .shot]
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        let legacy: [String: Topic] = ["滑行与变向": .edges, "控球与传射": .puck, "滑行速度": .posture, "发力协调": .posture]
        self = Self(rawValue: raw) ?? legacy[raw] ?? .none
    }
    var kind: TopicKind? {
        switch self {
        case .none: return nil
        case .support, .again, .recover, .turn: return .tactic
        default: return .technique
        }
    }
    var technique: TechniqueFocus? { TechniqueFocus(rawValue: rawValue) }
    var label: String { kind.map { "\($0.rawValue) · \(rawValue)" } ?? rawValue }
    var question: String {
        switch self {
        case .none: return "暂停在做决定的这一刻，你看到了什么？"
        case .support: return "队友刚控稳球，他和你之间有没有防守人？往哪里滑能接到球？"
        case .again: return "传球后，哪里能让队友把球再传回来？"
        case .recover: return "对手刚拿到球，按教练的分工，你先回到哪里？"
        case .turn: return "第一次碰球前，你准备往哪一边转身？"
        case .posture: return "滑行时膝盖弯得够不够？每一步有没有把腿蹬直再收回来？"
        case .stance: return "准备的时候，你能马上往任何方向出发吗？"
        case .stick: return "滑行时杆在哪里？球来了能马上接住吗？"
        case .defense: return "后退滑的时候，你坐得够低吗？杆有没有对着持球的人？"
        case .edges: return "转弯时你先看哪里？重心在哪只脚上？"
        case .puck: return "带球时你的眼睛在看球，还是在看场上？"
        case .shot: return "传球或射门之前，你的重心在哪只脚上？"
        }
    }
}
enum MomentOutcome: String, Codable, CaseIterable {
    case done = "做到了", missed = "没做到"
}
/// A single decision or technique observation inside a clip. One clip may hold
/// several; the child's answer, coach feedback and the adopted conclusion live here.
struct Moment: Codable, Identifiable, Equatable {
    var id = UUID()
    var time: Double
    var topic: Topic = .none
    var childChoice = ""
    var coachQuestion = ""
    var coachReply = ""
    var conclusion = ""
    var outcome: MomentOutcome? = nil
    /// Corrections made by a person, keyed by `TechniqueCheckpoint.id`.
    /// They take precedence over the AI assessment's points.
    var checks: [String: CheckResult] = [:]
    var assessment: TechniqueAssessment? = nil
    var hasContent: Bool {
        topic != .none || outcome != nil || !checks.isEmpty || assessment != nil ||
            ![childChoice, coachQuestion, coachReply, conclusion].allSatisfy { $0.isEmpty }
    }
    var checklist: [TechniqueCheckpoint] { topic.technique?.checkpoints ?? [] }
    /// The point's result: a person's correction, otherwise the AI's judgement.
    func result(_ id: String) -> CheckResult? {
        checks[id] ?? assessment?.items.lazy.compactMap { $0.checks[id] }.first
    }
    func corrected(_ id: String) -> Bool { checks[id] != nil }
    /// Judged points of the current technique item, as “对 n / 已判断 m”.
    var checkSummary: String? {
        let judged = checklist.compactMap { result($0.id) }.filter { $0 != .unclear }
        guard !judged.isEmpty else { return nil }
        return "对 \(judged.filter { $0 == .good }.count) / \(judged.count) 项"
    }
}
enum CheckResult: String, Codable, CaseIterable {
    case good = "对", wrong = "不对", unclear = "看不清"
}
extension Moment {
    private enum Key: String, CodingKey { case id, time, topic, childChoice, coachQuestion, coachReply, conclusion, outcome, checks, assessment }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        self.init(time: try c.decode(Double.self, forKey: .time))
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        topic = try c.decodeIfPresent(Topic.self, forKey: .topic) ?? .none
        childChoice = try c.decodeIfPresent(String.self, forKey: .childChoice) ?? ""
        coachQuestion = try c.decodeIfPresent(String.self, forKey: .coachQuestion) ?? ""
        coachReply = try c.decodeIfPresent(String.self, forKey: .coachReply) ?? ""
        conclusion = try c.decodeIfPresent(String.self, forKey: .conclusion) ?? ""
        outcome = try c.decodeIfPresent(MomentOutcome.self, forKey: .outcome)
        checks = try c.decodeIfPresent([String: CheckResult].self, forKey: .checks) ?? [:]
        assessment = try c.decodeIfPresent(TechniqueAssessment.self, forKey: .assessment)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id)
        try c.encode(time, forKey: .time)
        try c.encode(topic, forKey: .topic)
        try c.encode(childChoice, forKey: .childChoice)
        try c.encode(coachQuestion, forKey: .coachQuestion)
        try c.encode(coachReply, forKey: .coachReply)
        try c.encode(conclusion, forKey: .conclusion)
        try c.encodeIfPresent(outcome, forKey: .outcome)
        try c.encode(checks, forKey: .checks)
        try c.encodeIfPresent(assessment, forKey: .assessment)
    }
}
struct Goal: Codable, Equatable {
    var topic: Topic = .none
    var criterion = ""
    var isEmpty: Bool { topic == .none && criterion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var label: String {
        let text = criterion.trimmingCharacters(in: .whitespacesAndNewlines)
        if topic == .none { return text }
        return text.isEmpty ? topic.rawValue : "\(topic.rawValue) · \(text)"
    }
}
enum SessionKind: String, Codable, CaseIterable {
    case game = "比赛", practice = "训练"
}
struct Player: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var nextGoal: Goal? = nil
}
struct AnalysisNote: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var time: Double
    var module: String
    var model: String
    var question: String
    var reply: String
    var moment: UUID? = nil
}
struct Highlight: Codable, Identifiable {
    var id = UUID()
    var sourceID: UUID
    var start: Double
    var end: Double
    var boxes: [PlayerBox] = []
    var confidence: Double?
    var status: ReviewStatus = .pending
    var favorite = false
    var role = ""
    var moments: [Moment] = []
    var ink: [VideoStroke] = []
    var board = RinkBoard()
    var technique = TechniqueRecord()
    var notes: [AnalysisNote] = []
    var decision: Double?
    var modified = false
    var analysis: AnalysisMedia? = nil
    var length: Double { end - start }
    var range: String { "\(clock(start)) – \(clock(end))" }
    var keyTime: Double { min(end, max(start, decision ?? moments.first?.time ?? boxes.first(where: { $0.numberSeen })?.time ?? boxes.first?.time ?? (start+end)/2)) }
    var topics: [Topic] {
        var seen: [Topic] = []
        for t in moments.map(\.topic) where t != .none && !seen.contains(t) { seen.append(t) }
        return seen
    }
    var topicLabel: String { topics.isEmpty ? (moments.isEmpty ? "未标记" : Topic.none.rawValue) : topics.map(\.rawValue).joined(separator: "、") }
    func moment(near time: Double, within limit: Double = 1.5) -> Moment? {
        moments.filter { abs($0.time - time) <= limit }.min { abs($0.time - time) < abs($1.time - time) }
    }
    func target(at time: Double) -> CGPoint? {
        guard let rect = ReviewTrack(boxes: boxes).rect(at: time) else { return nil }
        return CGPoint(x: rect.midX, y: rect.midY)
    }
}
extension Highlight {
    private enum Key: String, CodingKey {
        case id, sourceID, start, end, boxes, confidence, status, favorite, role, moments, ink, board, technique, notes, decision, modified, analysis
        case topic, childChoice, coachQuestion, coachReply, opportunity, action, received
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        self.init(sourceID: try c.decode(UUID.self, forKey: .sourceID),
                  start: try c.decode(Double.self, forKey: .start), end: try c.decode(Double.self, forKey: .end))
        id = try c.decode(UUID.self, forKey: .id)
        boxes = try c.decodeIfPresent([PlayerBox].self, forKey: .boxes) ?? []
        confidence = try c.decodeIfPresent(Double.self, forKey: .confidence)
        status = try c.decodeIfPresent(ReviewStatus.self, forKey: .status) ?? .pending
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        ink = try c.decodeIfPresent([VideoStroke].self, forKey: .ink) ?? []
        board = try c.decodeIfPresent(RinkBoard.self, forKey: .board) ?? RinkBoard()
        technique = try c.decodeIfPresent(TechniqueRecord.self, forKey: .technique) ?? TechniqueRecord()
        notes = try c.decodeIfPresent([AnalysisNote].self, forKey: .notes) ?? []
        decision = try c.decodeIfPresent(Double.self, forKey: .decision)
        modified = try c.decodeIfPresent(Bool.self, forKey: .modified) ?? false
        analysis = try c.decodeIfPresent(AnalysisMedia.self, forKey: .analysis)
        if let saved = try c.decodeIfPresent([Moment].self, forKey: .moments) {
            moments = saved
        } else {
            // Version 1 kept one topic and one set of notes per clip. Move them
            // into a single moment at the clip's decision time.
            var legacy = Moment(time: 0)
            legacy.topic = try c.decodeIfPresent(Topic.self, forKey: .topic) ?? .none
            legacy.childChoice = try c.decodeIfPresent(String.self, forKey: .childChoice) ?? ""
            legacy.coachQuestion = try c.decodeIfPresent(String.self, forKey: .coachQuestion) ?? ""
            legacy.coachReply = try c.decodeIfPresent(String.self, forKey: .coachReply) ?? ""
            let opportunity = try c.decodeIfPresent(Bool.self, forKey: .opportunity) ?? false
            if opportunity {
                let action = try c.decodeIfPresent(Bool.self, forKey: .action) ?? false
                let received = try c.decodeIfPresent(Bool.self, forKey: .received) ?? false
                legacy.outcome = action ? .done : .missed
                if received { legacy.conclusion = "接到球" }
            }
            if legacy.hasContent {
                legacy.time = keyTime
                moments = [legacy]
            }
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id)
        try c.encode(sourceID, forKey: .sourceID)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(boxes, forKey: .boxes)
        try c.encodeIfPresent(confidence, forKey: .confidence)
        try c.encode(status, forKey: .status)
        try c.encode(favorite, forKey: .favorite)
        try c.encode(role, forKey: .role)
        try c.encode(moments, forKey: .moments)
        try c.encode(ink, forKey: .ink)
        try c.encode(board, forKey: .board)
        try c.encode(technique, forKey: .technique)
        try c.encode(notes, forKey: .notes)
        try c.encodeIfPresent(decision, forKey: .decision)
        try c.encode(modified, forKey: .modified)
        try c.encodeIfPresent(analysis, forKey: .analysis)
    }
}
struct GoalProgress: Equatable {
    var done = 0
    var missed = 0
    var judged: Int { done + missed }
    var label: String { judged == 0 ? "尚未判断" : "做到 \(done) / \(judged)" }
}
struct Match: Codable, Identifiable {
    var id = UUID()
    var name = ""
    var date = Date()
    var kind: SessionKind = .game
    var playerID: UUID? = nil
    var player = ""
    var team = ""
    var number = ""
    var color: JerseyColor = .any
    var role = ""
    var goal = Goal()
    var demo = false
    var movies: [MovieSource] = []
    var clips: [Highlight] = []
    var identity: String { [team, color == .any ? "" : color.rawValue, number.isEmpty ? "" : "#" + number, player].filter { !$0.isEmpty }.joined(separator: " · ") }
    func source(_ id: UUID) -> MovieSource? { movies.first { $0.id == id } }
    var timeline: [Highlight] {
        let order = Dictionary(uniqueKeysWithValues: movies.enumerated().map { ($0.element.id, $0.offset) })
        return clips.sorted { (order[$0.sourceID] ?? 0, $0.start) < (order[$1.sourceID] ?? 0, $1.start) }
    }
    var kept: [Highlight] { timeline.filter { $0.status == .kept } }
    /// Moments that belong to our player: clips marked as someone else are left out.
    var moments: [(clip: Highlight, moment: Moment)] {
        timeline.filter { $0.status != .excluded }.flatMap { c in c.moments.sorted { $0.time < $1.time }.map { (c, $0) } }
    }
    func progress(on topic: Topic) -> GoalProgress {
        var result = GoalProgress()
        for item in moments where item.moment.topic == topic {
            if item.moment.outcome == .done { result.done += 1 }
            if item.moment.outcome == .missed { result.missed += 1 }
        }
        return result
    }
    var goalProgress: GoalProgress? { goal.topic == .none ? nil : progress(on: goal.topic) }
    func samePlayer(as other: Match) -> Bool {
        guard demo == other.demo else { return false }
        if let a = playerID, let b = other.playerID { return a == b }
        return legacySamePlayer(as: other)
    }
    func legacySamePlayer(as other: Match) -> Bool {
        guard demo == other.demo else { return false }
        if !player.isEmpty || !other.player.isEmpty { return player == other.player }
        return team == other.team && number == other.number
    }
    // Preserve review decisions, notes, custom cuts and manual tracks on rescan.
    mutating func applyDetections(_ results: [DetectedShift], for movie: UUID) -> (added: Int, refreshed: Int) {
        var added = 0, refreshed = 0
        let existing = clips.indices.filter { clips[$0].sourceID == movie && clips[$0].confidence != nil }
        var updates: [Int: [PlayerBox]] = [:]
        for result in results {
            let overlaps = existing.filter { i in
                let old = clips[i]
                let duration = max(0, min(old.end,result.end) - max(old.start,result.start))
                return duration >= 0.65 * min(old.length,result.end - result.start)
            }
            if overlaps.isEmpty {
                clips.append(Highlight(sourceID: movie, start: result.start, end: result.end,
                                       boxes: result.boxes, confidence: result.confidence))
                added += 1
                continue
            }
            for i in overlaps where !clips[i].modified && clips[i].status != .excluded {
                let range = clips[i].start...clips[i].end
                let points = result.boxes.filter { range.contains($0.time) }
                if !points.isEmpty { updates[i, default: []] += points }
            }
        }
        for (i, points) in updates {
            let anchors = points.filter(\.numberSeen)
            guard !anchors.isEmpty else { continue }
            clips[i].boxes = ShiftDetector.continuousRuns(points)
            clips[i].confidence = anchors.reduce(0) { $0 + $1.confidence } / Double(anchors.count)
            refreshed += 1
        }
        return (added, refreshed)
    }

    // Overlapping cuts belong once in a continuous reel, even when notes remain separate.
    func reel(_ selection: [Highlight]) -> [VideoCut] {
        var result: [VideoCut] = []
        for movie in movies {
            let selected = selection.filter { $0.sourceID == movie.id }.sorted { $0.start < $1.start }
            if !FileManager.default.fileExists(atPath: movie.url.path),
               selected.contains(where: { $0.analysis?.covers($0) == true }) {
                // The MP4 starts at zero. Keep source times in the archive and
                // translate once at this file boundary, including the markers.
                var through = -Double.infinity
                for clip in selected {
                    let first = max(through, clip.start)
                    guard first < clip.end else { continue }
                    guard let media = clip.analysis, media.covers(clip) else {
                        // Do not silently omit an unavailable interval from a reel.
                        result.append(VideoCut(url:movie.url,start:first,end:clip.end,boxes:[],number:number))
                        continue
                    }
                    let boxes = clip.boxes.map { box -> PlayerBox in
                        var value = box
                        value.time -= media.start
                        return value
                    }
                    result.append(VideoCut(url: media.url, start: first - media.start, end: clip.end - media.start,
                                           boxes: boxes, number: number))
                    through = clip.end
                }
                continue
            }
            // Do not interleave corrected positions with stale automatic
            // samples at a slightly different frame rate in the same cut.
            let tracked = selected.filter { !$0.boxes.isEmpty }
            let priority = tracked.filter { !$0.modified } + tracked.filter { $0.modified }
            var span: (Double, Double, [PlayerBox])?
            func flush() {
                if let (a,b,points) = span {
                    result.append(VideoCut(url: movie.url, start: a, end: b, boxes: points.sorted { $0.time < $1.time }, number: number))
                }
            }
            for clip in selected {
                let owners = priority.filter { $0.start <= clip.end && $0.end >= clip.start }
                let points = clip.boxes.filter { box in
                    guard (clip.start...clip.end).contains(box.time) else { return false }
                    let owner = owners.last { ($0.start...$0.end).contains(box.time) }
                    return owner == nil || owner?.id == clip.id
                }
                if let (a,b,old) = span, clip.start <= b {
                    span = (a, max(b,clip.end), old + points)
                } else {
                    flush()
                    span = (clip.start,clip.end,points)
                }
            }
            flush()
        }
        return result
    }
    func comparisonClips() -> [TechniqueClip] {
        kept.compactMap { c in
            guard let m = playbackSource(c), FileManager.default.fileExists(atPath: m.url.path) else { return nil }
            return TechniqueClip(id: c.id.uuidString, title: "\(shortDate(date))  \(name) · \(m.label) \(clock(c.start))  \(c.topicLabel)", url: m.url, start: c.start, end: c.end, boxes: c.boxes, number: number)
        }
    }
}
extension Match {
    private enum Key: String, CodingKey {
        case id, name, date, kind, playerID, player, team, number, color, role, goal, demo, movies, clips
        case focus
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        self.init()
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        kind = try c.decodeIfPresent(SessionKind.self, forKey: .kind) ?? .game
        playerID = try c.decodeIfPresent(UUID.self, forKey: .playerID)
        player = try c.decodeIfPresent(String.self, forKey: .player) ?? ""
        team = try c.decodeIfPresent(String.self, forKey: .team) ?? ""
        number = try c.decodeIfPresent(String.self, forKey: .number) ?? ""
        color = try c.decodeIfPresent(JerseyColor.self, forKey: .color) ?? .any
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        if let saved = try c.decodeIfPresent(Goal.self, forKey: .goal) {
            goal = saved
        } else {
            // Version 1 stored a free-text practice goal on the match.
            goal = Goal(topic: .none, criterion: try c.decodeIfPresent(String.self, forKey: .focus) ?? "")
        }
        demo = try c.decodeIfPresent(Bool.self, forKey: .demo) ?? false
        movies = try c.decodeIfPresent([MovieSource].self, forKey: .movies) ?? []
        clips = try c.decodeIfPresent([Highlight].self, forKey: .clips) ?? []
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(date, forKey: .date)
        try c.encode(kind, forKey: .kind)
        try c.encodeIfPresent(playerID, forKey: .playerID)
        try c.encode(player, forKey: .player)
        try c.encode(team, forKey: .team)
        try c.encode(number, forKey: .number)
        try c.encode(color, forKey: .color)
        try c.encode(role, forKey: .role)
        try c.encode(goal, forKey: .goal)
        try c.encode(demo, forKey: .demo)
        try c.encode(movies, forKey: .movies)
        try c.encode(clips, forKey: .clips)
    }
}
struct Archive: Codable {
    static let currentVersion = 2
    var version = Archive.currentVersion
    var matches: [Match] = []
    var players: [Player] = []
    // Only a path relative to this library may travel to another Mac.
    var sharedClips: URL? = nil
    private enum Key: String, CodingKey { case version, matches, players, sharedClips }
    init(version: Int = Archive.currentVersion, matches: [Match] = [], players: [Player] = [], sharedClips: URL? = nil) {
        self.version = version
        self.matches = matches
        self.players = players
        self.sharedClips = sharedClips
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        version = try c.decode(Int.self, forKey: .version)
        matches = try c.decodeIfPresent([Match].self, forKey: .matches) ?? []
        players = try c.decodeIfPresent([Player].self, forKey: .players) ?? []
        sharedClips = try c.decodeIfPresent(URL.self, forKey: .sharedClips)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(version, forKey: .version)
        try c.encode(matches, forKey: .matches)
        try c.encode(players, forKey: .players)
        try c.encodeIfPresent(sharedClips, forKey: .sharedClips)
    }
    func player(_ id: UUID?) -> Player? { players.first { $0.id == id } }
    func player(for match: Match) -> Player? { player(match.playerID) }
    func sessions(of playerID: UUID) -> [Match] {
        matches.filter { $0.playerID == playerID }.sorted { $0.date > $1.date }
    }
    /// Give every real session a player record. Version 1 matched players by
    /// name, or by team and number when no name was entered.
    mutating func linkPlayers() {
        for i in matches.indices where matches[i].playerID == nil && !matches[i].demo {
            let match = matches[i]
            if let other = matches.first(where: { $0.id != match.id && $0.playerID != nil && !$0.demo && match.legacySamePlayer(as: $0) }) {
                matches[i].playerID = other.playerID
                continue
            }
            let name = match.player.isEmpty
                ? [match.team, match.number.isEmpty ? "" : "#" + match.number].filter { !$0.isEmpty }.joined(separator: " ")
                : match.player
            if !match.player.isEmpty, let existing = players.first(where: { $0.name == name }) {
                matches[i].playerID = existing.id
            } else {
                let created = Player(name: name.isEmpty ? "未命名球员" : name)
                players.append(created)
                matches[i].playerID = created.id
            }
        }
    }
    static func read(_ url: URL, migratingFrom legacy: URL? = nil) throws -> Archive {
        // Only a missing file permits migration. A damaged or inaccessible
        // current archive must never be replaced with an older copy.
        if let current = try existing(at: url) { return current }
        guard let legacy else { return Archive() }
        do {
            guard var archive = try existing(at: legacy) else { return Archive() }
            let folder = url.deletingLastPathComponent()
            let files = FileManager.default
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try archive.copyDemos(from: legacy.deletingLastPathComponent(), to: folder)
            // Publish only after the movies are ready. moveItem refuses to
            // overwrite an archive created by another launch in the meantime.
            let temp = folder.appendingPathComponent(".migration-\(UUID()).json")
            defer { try? files.removeItem(at: temp) }
            try archive.write(temp)
            try files.moveItem(at: temp, to: url)
            return archive
        } catch {
            throw LocalError("旧资料库迁移失败，原文件已保留。\n\(legacy.path)\n\(error.localizedDescription)")
        }
    }
    private static func existing(at url: URL) throws -> Archive? {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        return try decoded(data, at: url)
    }
    private mutating func copyDemos(from old: URL, to folder: URL) throws {
        let files = FileManager.default
        var copies = [String: URL]()
        for match in matches where match.demo {
            for movie in match.movies {
                let source = movie.url
                guard source.isFileURL, source.deletingLastPathComponent().standardizedFileURL.path == old.standardizedFileURL.path,
                      source.lastPathComponent.hasPrefix("Demo-"), source.pathExtension == "mp4",
                      copies[source.path] == nil, files.fileExists(atPath: source.path) else { continue }
                var target = folder.appendingPathComponent(source.lastPathComponent)
                if files.fileExists(atPath: target.path), !files.contentsEqual(atPath: source.path, andPath: target.path) {
                    target = folder.appendingPathComponent("Demo-\(UUID()).mp4")
                }
                if !files.fileExists(atPath: target.path) { try files.copyItem(at: source, to: target) }
                copies[source.path] = target
            }
        }
        guard !copies.isEmpty else { return }
        for i in matches.indices {
            for j in matches[i].movies.indices {
                if let target = copies[matches[i].movies[j].url.path] { matches[i].movies[j].url = target }
            }
            for j in matches[i].clips.indices {
                var record = matches[i].clips[j].technique
                guard let path = record.externalPath, let target = copies[path] else { continue }
                record.externalPath = target.path
                if record.referenceID == "local:" + path { record.referenceID = "local:" + target.path }
                matches[i].clips[j].technique = record
            }
        }
    }
    func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded(at: url).write(to:url, options:.atomic)
    }
}
