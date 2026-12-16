import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

enum SectionID: String, CaseIterable, Identifiable {
    case library = "比赛资料库", source = "识别与剪辑", review = "个人回放", track = "运动轨迹"
    case rink = "同步战术白板", simulate = "战术推演", coach = "AI 战术复盘", technique = "个人技术分析", growth = "成长档案"
    var id: Self { self }
    var icon: String {
        switch self {
        case .library: return "rectangle.stack.fill"
        case .source: return "viewfinder"
        case .review: return "play.rectangle.fill"
        case .track: return "point.topleft.down.to.point.bottomright.curvepath"
        case .rink: return "sportscourt"
        case .simulate: return "arrow.triangle.branch"
        case .coach: return "sparkles"
        case .technique: return "figure.ice.hockey"
        case .growth: return "chart.xyaxis.line"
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
enum ReviewStatus: String, Codable, CaseIterable {
    case pending = "待确认", kept = "已确认", unclear = "画面不清", excluded = "已排除"
    var color: Color {
        switch self {
        case .pending: return .orange
        case .kept: return .teal
        case .unclear: return .purple
        case .excluded: return .secondary
        }
    }
}
enum Topic: String, Codable, CaseIterable {
    case none = "未分类", support = "无球接应", again = "传球后再接应", recover = "丢球后回防", turn = "接球与转身", skate = "滑行与变向", shoot = "控球与传射"
    var question: String {
        switch self {
        case .none: return "暂停在做决定的这一刻，你看到了什么？"
        case .support: return "队友刚控稳球，他和你之间有没有防守人？往哪里滑能接到球？"
        case .again: return "传球后，哪里能让队友把球再传回来？"
        case .recover: return "对手刚拿到球，按教练的分工，你先回到哪里？"
        case .turn: return "第一次碰球前，你准备往哪一边转身？"
        case .skate: return "变向前，重心和冰刀的位置发生了什么变化？"
        case .shoot: return "这一刻传球和射门分别需要什么条件？"
        }
    }
}
struct AnalysisNote: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var time: Double
    var module: String
    var model: String
    var question: String
    var reply: String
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
    var topic: Topic = .none
    var role = ""
    var childChoice = ""
    var coachQuestion = ""
    var coachReply = ""
    var opportunity = false
    var action = false
    var received = false
    var ink: [VideoStroke] = []
    var board = RinkBoard()
    var technique = TechniqueRecord()
    var notes: [AnalysisNote] = []
    var decision: Double?
    var modified = false
    var analysis: AnalysisMedia? = nil
    var length: Double { end - start }
    var range: String { "\(clock(start)) – \(clock(end))" }
    var keyTime: Double { min(end, max(start, decision ?? boxes.first(where: { $0.numberSeen })?.time ?? boxes.first?.time ?? (start+end)/2)) }
    func target(at time: Double) -> CGPoint? {
        guard let rect = ReviewTrack(boxes: boxes).rect(at: time) else { return nil }
        return CGPoint(x: rect.midX, y: rect.midY)
    }
}
struct Match: Codable, Identifiable {
    var id = UUID()
    var name = ""
    var date = Date()
    var player = ""
    var team = ""
    var number = ""
    var color: JerseyColor = .any
    var role = ""
    var focus = ""
    var demo = false
    var movies: [MovieSource] = []
    var clips: [Highlight] = []
    var identity: String { [team, color == .any ? "" : color.rawValue, "#" + number, player].filter { !$0.isEmpty }.joined(separator: " · ") }
    func source(_ id: UUID) -> MovieSource? { movies.first { $0.id == id } }
    var timeline: [Highlight] {
        let order = Dictionary(uniqueKeysWithValues: movies.enumerated().map { ($0.element.id, $0.offset) })
        return clips.sorted { (order[$0.sourceID] ?? 0, $0.start) < (order[$1.sourceID] ?? 0, $1.start) }
    }
    var kept: [Highlight] { timeline.filter { $0.status == .kept } }
    func samePlayer(as other: Match) -> Bool {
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
            return TechniqueClip(id: c.id.uuidString, title: "\(shortDate(date))  \(name) · \(m.label) \(clock(c.start))  \(c.topic.rawValue)", url: m.url, start: c.start, end: c.end, boxes: c.boxes, number: number)
        }
    }
}
struct Archive: Codable {
    var version = 1
    var matches: [Match] = []
    // Only a path relative to this library may travel to another Mac.
    var sharedClips: URL? = nil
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
