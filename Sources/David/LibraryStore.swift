import Combine
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct PromptDraft: Identifiable {
    var id = UUID()
    var match: UUID
    var clip: UUID
    var time: Double
    var title: String
    var text: String
    var images: [Data] = []
    var movie: URL?
    var start: Double = 0
    var tactical: TacticalContext? = nil
    var technique = false
    var moment: UUID? = nil
}
struct MatchDraft: Identifiable {
    var id = UUID()
    var value: Match
    var urls: [URL]
    var editing: Bool = false
}
@MainActor
final class LibraryStore: ObservableObject {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("David", isDirectory:true)
    }
    private static var legacyFile: URL {
        folder.deletingLastPathComponent()
            .appendingPathComponent("MacDavid", isDirectory: true)
            .appendingPathComponent("matches.json")
    }
    @Published private(set) var file: URL
    @Published var preferences: DavidPreferences {
        didSet {
            if let data = try? JSONEncoder().encode(preferences) {
                defaults?.set(data, forKey: DavidPreferences.defaultsKey)
            }
        }
    }
    private let defaults: UserDefaults?
    private var lastSaved: Data?
    private var loadingLibrary = false
    private var revision: UInt64 = 0
    private var fusionQueue = [UUID]()
    private var checkedPairs = [UUID: ShiftPair]()
    private var exportQueue: [(UUID, UUID)] = []
    @Published var archive = Archive() {
        didSet {
            revision &+= 1
            if !loadingLibrary { scheduleSave() }
        }
    }
    @Published var matchID: UUID?
    @Published var movieID: UUID?
    @Published private(set) var fullScanSources = Set<UUID>()
    @Published var clipID: UUID?
    /// The moment selected in the clip notes. Opening a moment from the growth
    /// record also seeks the player to it.
    @Published var momentID: UUID?
    @Published var section: SectionID = .library {
        didSet { if section.isTactics { lastTactics = section } }
    }
    /// The tactics mode reopened by the “战术复盘” tab.
    private(set) var lastTactics: SectionID = .coach
    @Published var editor: MatchDraft?
    /// The session whose merge dialog is open.
    @Published var merging: Match?
    @Published var prompt: PromptDraft?
    @Published var exportOpen = false
    @Published var message: String?
    @Published var progress = 0.0
    @Published var busy: String?
    @Published var notice: String?
    private var pendingSelections = [() -> Void]()
    var hasQueuedSelection: Bool { !pendingSelections.isEmpty }
    struct TrackUndo {
        let originals: [Highlight]
        let applied: Highlight
        let references: [UUID: TechniqueRecord]
    }
    @Published var undoBoxes: [UUID: TrackUndo] = [:]
    @Published var readFailure: String?
    @Published var seek: Double?
    @Published var requestedAdvice: UUID?
    var job: Task<Void,Never>?
    private var saveTimer: AnyCancellable?
    private var dirty = false
    private var operation: UUID?
    init(fileURL: URL? = nil, defaults: UserDefaults? = nil) {
        let settings = defaults ?? (fileURL == nil ? UserDefaults.standard : nil)
        self.defaults = settings
        preferences = DavidPreferences.read(settings)
        let configured = settings?.url(forKey: DavidPreferences.libraryKey)
        file = fileURL ?? (configured ?? Self.folder).appendingPathComponent("matches.json")
        loadingLibrary = true
        defer { loadingLibrary = false }
        do {
            let legacy = fileURL == nil && configured == nil ? Self.legacyFile : nil
            let custom = fileURL == nil && configured != nil
            if !custom && !FileManager.default.fileExists(atPath: file.path) {
                _ = try Archive.read(file, migratingFrom: legacy)
            }
            if custom || FileManager.default.fileExists(atPath: file.path) {
                let data = try Data(contentsOf: file)
                archive = try Archive.decoded(data, at: file)
                lastSaved = data
            }
            if preferences.output?.standardizedFileURL.path == libraryFolder.standardizedFileURL.path {
                // Older releases could use the library root as an export folder.
                // Keep exports in Clips, also after switching to another library.
                preferences.output = nil
                if let data = try? JSONEncoder().encode(preferences) {
                    settings?.set(data, forKey: DavidPreferences.defaultsKey)
                }
            }
            if let recent = archive.matches.first { choose(recent) }
        } catch {
            readFailure = "资料库读取失败，已停止写入。请检查网盘同步，或在设置中打开其他资料库。\n\(file.path)\n\(error.localizedDescription)"
        }
    }

    var libraryFolder: URL { file.deletingLastPathComponent() }
    var analysisFolder: URL { AnalysisMedia.folder(for: archive, root: libraryFolder) }
    var outputFolder: URL {
        if let custom = preferences.output, custom.standardizedFileURL.path != libraryFolder.standardizedFileURL.path {
            return custom
        }
        return analysisFolder
    }
    func selectOutput(_ folder: URL) {
        if folder.standardizedFileURL.path == libraryFolder.standardizedFileURL.path {
            preferences.output = nil
            archive.sharedClips = nil
            save()
            return
        }
        let reference = LibraryMedia.portable(folder,root:libraryFolder)
        if reference.scheme == "david-media" {
            preferences.output = nil
            archive.sharedClips = reference
            save()
        } else {
            preferences.output = folder
        }
    }
    func resetOutput() {
        if preferences.output != nil {
            preferences.output = nil
        } else {
            archive.sharedClips = nil
            save()
        }
    }
    var canSwitchLibrary: Bool { busy == nil && prompt == nil && editor == nil && !exportOpen }

    /// Open only the selected archive. A missing cloud file must not be
    /// interpreted as a new empty library and saved over a pending download.
    func openLibrary(_ root: URL, copiedRevision: UInt64? = nil) throws {
        guard (busy == nil || copiedRevision != nil), editor == nil, prompt == nil, !exportOpen else {
            throw LocalError("请先完成当前操作，再切换资料库。")
        }
        if let copiedRevision {
            guard revision == copiedRevision else { throw LocalError("复制期间原资料库有新修改，已保留副本，当前仍使用原资料库。") }
        } else if readFailure == nil { try saveChanges() }
        let target = root.appendingPathComponent("matches.json")
        let data = try Data(contentsOf: target)
        let fresh = try Archive.decoded(data, at: target)
        saveTimer?.cancel()
        loadingLibrary = true
        defer { loadingLibrary = false }
        file = target
        lastSaved = data
        readFailure = nil
        dirty = false
        archive = fresh
        exportQueue = []
        fusionQueue = []
        checkedPairs = [:]
        fullScanSources = []
        undoBoxes = [:]
        pendingSelections = []
        section = .library
        matchID = nil
        movieID = nil
        clipID = nil
        if let recent = fresh.matches.first { choose(recent) }
        if root.standardizedFileURL.path == Self.folder.standardizedFileURL.path {
            defaults?.removeObject(forKey: DavidPreferences.libraryKey)
        } else { defaults?.set(root, forKey: DavidPreferences.libraryKey) }
        notice = "已打开资料库 · \(root.path)"
    }

    func openDefaultLibrary() throws {
        guard canSwitchLibrary else { throw LocalError("请先完成当前操作，再切换资料库。") }
        let target = Self.folder.appendingPathComponent("matches.json")
        if !FileManager.default.fileExists(atPath: target.path) {
            // A fresh install may have opened a shared library before creating
            // its first local match. Only this explicit action creates a local library.
            let local = try Archive.read(target, migratingFrom: Self.legacyFile)
            if !FileManager.default.fileExists(atPath: target.path) {
                _ = try local.save(at: target, replacing: nil)
            }
        }
        try openLibrary(Self.folder)
    }

    func copyLibrary(to root: URL) {
        guard canSwitchLibrary, readFailure == nil else { return }
        // A conflicted archive can still be rescued by copying the in-memory
        // version to a new location, without replacing the newer shared file.
        save()
        let snapshot = archive, version = revision
        let previous = libraryFolder, blur = preferences.blurFaces
        run("正在复制记录、分析片段和示范视频") { progress in
            try await LibraryMedia.duplicate(snapshot, from: previous, to: root, blurFaces:blur, progress: progress)
            try self.openLibrary(root, copiedRevision: version)
        }
    }

    private func scheduleSave() {
        dirty = true
        saveTimer?.cancel()
        saveTimer = Just(()).delay(for:.milliseconds(380),scheduler:RunLoop.main).sink { [weak self] _ in self?.save() }
    }
    func saveChanges() throws {
        guard readFailure == nil, dirty else { return }
        lastSaved = try archive.save(at: file, replacing: lastSaved)
        dirty = false
    }
    func save() {
        do { try saveChanges() }
        catch { message = "比赛记录保存失败。\(error.localizedDescription)" }
    }
    var current: Match? { archive.matches.first { $0.id == matchID } }
    func canOpen(_ section: SectionID) -> Bool {
        switch section {
        case .library: return true
        case .growth: return !archive.matches.isEmpty
        case .simulate, .coach: return current != nil && current?.kind != .practice
        default: return current != nil
        }
    }
    var clip: Highlight? { current?.clips.first { $0.id == clipID } }
    var source: MovieSource? { current?.movies.first { $0.id == movieID } }
    func binding(_ match: Match) -> Binding<Match> {
        Binding(get: { self.archive.matches.first { $0.id == match.id } ?? match },
                set: { value in self.update(match.id) { $0 = value } })
    }
    func binding(_ match: Match, _ clip: Highlight) -> Binding<Highlight> {
        Binding(get: { self.archive.matches.first { $0.id == match.id }?.clips.first { $0.id == clip.id } ?? clip },
                set: { value in self.edit(match.id, clip.id) { $0 = value } })
    }
    func update(_ id: UUID, _ block: (inout Match) -> Void) {
        if let i = archive.matches.firstIndex(where: { $0.id == id }) { block(&archive.matches[i]) }
    }
    func edit(_ id: UUID, _ clipID: UUID, _ block: (inout Highlight) -> Void) {
        var changed = false, confirmed = false
        update(id) { game in
            guard let i = game.clips.firstIndex(where: { $0.id == clipID }) else { return }
            let old = game.clips[i]
            block(&game.clips[i])
            if old.status != game.clips[i].status {
                game.clips[i].reviewedFrom = nil
                game.clips[i].reviewedThrough = nil
            }
            let clip = game.clips[i]
            confirmed = clip.status == .kept && (old.status != .kept || old.reviewedThrough != clip.reviewedThrough || old.reviewedFrom != clip.reviewedFrom)
            changed = preferences.saveOnConfirm && clip.status == .kept && (old.status != clip.status ||
                old.start != clip.start || old.end != clip.end || (old.boxes != clip.boxes && clip.analysis == nil))
        }
        if confirmed { requestFusion(id) }
        if changed { enqueueExport(id, clips:[clipID]) }
    }
    func choose(_ match: Match, clip: Highlight? = nil) {
        notice = nil
        seek = nil
        requestedAdvice = nil
        momentID = nil
        matchID = match.id
        let c = clip ?? match.firstAvailable ?? match.timeline.first(where: { $0.status != .excluded }) ?? match.timeline.first
        movieID = c?.sourceID ?? match.movies.first?.id
        clipID = c?.id
    }
    func open(_ match: Match, _ clip: Highlight? = nil, _ page: SectionID? = nil, moment: Moment? = nil) {
        choose(match, clip:clip)
        if let moment {
            momentID = moment.id
            seek = moment.time
        }
        section = page ?? (clipID == nil ? .source : .review)
    }
    func remove(_ id: UUID) {
        archive.matches.removeAll { $0.id == id }
        if matchID == id {
            matchID = nil; clipID = nil; movieID = nil
            if let first = archive.matches.first { choose(first) }
        }
        section = .library
        save()
    }
    /// Combine several sessions of the same game (one file per period, or a
    /// game filmed in parts) into the first one. Recordings keep their clips,
    /// verification, moments, tactics and technique records.
    func merge(_ ids: [UUID], name: String) {
        let parts = ids.compactMap { id in archive.matches.first { $0.id == id } }
        guard parts.count > 1, var target = parts.first else { return }
        for other in parts.dropFirst() {
            target.movies += other.movies
            target.clips += other.clips
            if target.goal.isEmpty { target.goal = other.goal }
            if target.number.isEmpty { target.number = other.number }
        }
        target.date = parts.map(\.date).min() ?? target.date
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { target.name = trimmed }
        target.movies = Self.relabel(target.movies, kind: target.kind)
        let removed = Set(parts.dropFirst().map(\.id))
        archive.matches.removeAll { removed.contains($0.id) }
        update(target.id) { $0 = target }
        if let id = matchID, removed.contains(id) || id == target.id { choose(target) }
        notice = "已合并为「\(target.name)」，共 \(target.movies.count) 段录像。"
        save()
    }

    /// Take one recording, with its clips, out into a session of its own.
    func split(_ matchID: UUID, movie movieID: UUID) {
        guard var game = archive.matches.first(where: { $0.id == matchID }), game.movies.count > 1,
              let movie = game.movies.first(where: { $0.id == movieID }) else { return }
        var single = game
        single.id = UUID()
        single.name = game.name + " · " + movie.label
        single.movies = Self.relabel([movie], kind: game.kind)
        single.clips = game.clips.filter { $0.sourceID == movieID }
        game.movies.removeAll { $0.id == movieID }
        game.movies = Self.relabel(game.movies, kind: game.kind)
        game.clips.removeAll { $0.sourceID == movieID }
        update(matchID) { $0 = game }
        if let i = archive.matches.firstIndex(where: { $0.id == matchID }) { archive.matches.insert(single, at: i + 1) }
        if self.matchID == matchID, movieID == self.movieID { choose(game) }
        notice = "已将「\(movie.label)」拆为单独的一场：\(single.name)。"
        save()
    }

    /// Add recordings to an existing session, e.g. the next period's file.
    func attach(_ urls: [URL], to match: Match) {
        choose(match)
        editor = MatchDraft(value: match, urls: urls, editing: true)
    }

    /// Default names follow the play order; names the user typed are kept.
    nonisolated static func relabel(_ movies: [MovieSource], kind: SessionKind) -> [MovieSource] {
        let periods = ["第一节", "第二节", "第三节"]
        func isDefault(_ label: String) -> Bool {
            label.isEmpty || ["整场", "整段"].contains(label) || periods.contains(label) || label.hasPrefix("录像 ")
                || label.hasPrefix("加时")
        }
        return movies.enumerated().map { i, movie in
            guard isDefault(movie.label) else { return movie }
            var copy = movie
            if movies.count == 1 { copy.label = kind == .practice ? "整段" : "整场" }
            else if kind != .practice && i < 3 { copy.label = periods[i] }
            else if kind != .practice && movies.count == 4 && i == 3 { copy.label = "加时" }
            else { copy.label = "录像 \(i + 1)" }
            return copy
        }
    }

    func newGame(_ urls: [URL] = []) {
        var match = Match()
        if let last = archive.matches.first(where: { !$0.demo }) {
            match.player = last.player; match.team = last.team; match.color = last.color
            match.number = last.number; match.role = last.role; match.playerID = last.playerID
            match.goal = archive.player(last.playerID)?.nextGoal ?? Goal()
        }
        match.name = urls.first?.deletingPathExtension().lastPathComponent ?? ""
        editor = MatchDraft(value:match, urls:urls)
    }
    func add(_ draft: MatchDraft, movies: [MovieSource]) {
        var match = draft.value
        match.movies += movies
        let typed = match.player.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.editing, let id = match.playerID, let record = archive.player(id), !typed.isEmpty, record.name != typed,
           !archive.players.contains(where: { $0.name == typed }),
           !archive.matches.contains(where: { $0.playerID == id && $0.id != match.id }) {
            // The record belongs to this session alone: correcting the name renames it.
            renamePlayer(id, to: typed)
        } else if !match.demo {
            match.playerID = resolvePlayer(named: typed, fallback: match.playerID)
        }
        if draft.editing {
            update(match.id) { existing in
                match.clips = existing.clips
                existing = match
            }
            if let first = movies.first { movieID = first.id; section = .source }
        } else {
            archive.matches.insert(match, at:0)
            open(match)
        }
        editor = nil
        save()
    }
    /// Sessions refer to a player record. A typed name that matches an existing
    /// player joins that record; a new name creates one.
    func resolvePlayer(named raw: String, fallback: UUID?) -> UUID {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = archive.players.first(where: { $0.name == name && !name.isEmpty }) { return existing.id }
        if name.isEmpty, let fallback, archive.player(fallback) != nil { return fallback }
        let created = Player(name: name.isEmpty ? "未命名球员" : name)
        archive.players.append(created)
        return created.id
    }
    func renamePlayer(_ id: UUID, to raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = archive.players.firstIndex(where: { $0.id == id }) else { return }
        if let other = archive.players.first(where: { $0.name == name && $0.id != id }) {
            message = "已有名为「\(other.name)」的球员，请换一个名称。"
            return
        }
        archive.players[i].name = name
        for j in archive.matches.indices where archive.matches[j].playerID == id { archive.matches[j].player = name }
    }
    func setNextGoal(_ goal: Goal?, for player: UUID) {
        guard let i = archive.players.firstIndex(where: { $0.id == player }) else { return }
        archive.players[i].nextGoal = goal?.isEmpty == true ? nil : goal
    }
    func pickMovies(multiple: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie,.video,.mpeg4Movie,.quickTimeMovie]
        panel.allowsMultipleSelection = multiple
        panel.prompt = "选择录像"
        return panel.runModal() == .OK ? panel.urls : []
    }
    func relink(_ match: Match, _ movie: MovieSource) {
        guard let url = pickMovies(multiple:false).first else { return }
        run("检查原片") { _ in
            let source = try await MovieSource.load(url,label:movie.label)
            guard abs(source.duration - movie.duration) < 0.25 else { throw LocalError("录像时长不符，请选择原来的录像，以免标记错位。") }
            try Task.checkCancellation()
            self.update(match.id) { g in
                if let i = g.movies.firstIndex(where: { $0.id == movie.id }) {
                    g.movies[i].url = url
                    g.movies[i].removed = nil
                }
            }
            self.notice = "已重新关联原片"
        }
    }
    typealias Progress = @Sendable (Double) -> Void
    func run(_ label: String, work: @escaping (@escaping Progress) async throws -> Void) {
        guard busy == nil else { return }
        busy = label; progress = 0; notice = nil
        let token = UUID()
        operation = token
        let callback: Progress = { [weak self] value in
            Task { @MainActor in
                if let self, self.operation == token { self.progress = max(self.progress, min(1,value)) }
            }
        }
        job = Task {
            defer {
                self.busy = nil
                self.job = nil
                self.operation = nil
                self.save()
                if Task.isCancelled { self.exportQueue = []; self.fusionQueue = []; self.pendingSelections = [] }
                else { self.beginQueuedExport() }
            }
            do { try await work(callback) }
            catch { if !Task.isCancelled { self.message = error.localizedDescription } }
            if Task.isCancelled { self.notice = "已取消\(label)" }
        }
    }
    func scan(_ game: Match, movies: [MovieSource], interval: Double?, pad: Double, mode: SourceScanMode = .resume) {
        guard busy == nil, let match = archive.matches.first(where: { $0.id == game.id }) else { return }
        let work = movies.compactMap { match.source($0.id) }.filter { $0.removed != true && mode.start(in: match, for: $0) < $0.duration }
        guard !work.isEmpty else { notice = "所选录像已核验至片尾。"; return }
        run("识别 \(match.number) 号 · \(work.count) 段录像") { progress in
            var count = 0, refreshed = 0, rejected = 0
            var updated = Set<UUID>()
            for (index,movie) in work.enumerated() {
                try Task.checkCancellation()
                guard let live = self.archive.matches.first(where: { $0.id == match.id }) else { return }
                let start = mode.start(in: live, for: movie)
                if start >= movie.duration { continue }
                self.busy = "\(movie.label) · 从 \(clock(start)) 识别 \(match.number) 号"
                var alternatives = [[PlayerBox]]()
                let results = try await ShiftDetector.scan(url: movie.url, number: match.number,
                    color: match.color, interval: interval ?? movie.preferredInterval, padding: pad,
                    from: start, continuation: live.continuation(for: movie, at: start),
                    profile: try await live.kitProfile(), candidatesFound: { alternatives = $0 }) { fraction in
                    progress((Double(index) + fraction) / Double(work.count))
                }
                try Task.checkCancellation()
                let previous = mode == .full ? [:] : live.unreviewedAnchors(for: movie.id, from: start)
                var officials = [PlayerBox]()
                if !previous.isEmpty {
                    let asset = try await AnalysisMedia.asset(movie.url)
                    officials = try await ShiftDetector.officials(in: asset, among: previous.values.flatMap { $0 })
                }
                try Task.checkCancellation()
                let references = Set(self.archive.matches.flatMap(\.clips).compactMap {
                    $0.technique.referenceID.flatMap(UUID.init(uuidString:))
                })
                guard let current = self.archive.matches.first(where: { $0.id == match.id }),
                      current.source(movie.id)?.url == movie.url, current.number == match.number,
                      current.color == match.color else {
                    throw LocalError("识别期间录像或球员信息发生了变化，已保留现有片段。")
                }
                var removed = Set<UUID>()
                var changes = Match.DetectionChanges()
                self.update(match.id) { g in
                    guard let i = g.movies.firstIndex(where: { $0.id == movie.id }) else { return }
                    // Review decisions made during a long scan also take precedence.
                    let lower = max(start, mode.start(in: g, for: movie))
                    g.movies[i].scanned = true
                    g.movies[i].candidateFrames = alternatives.filter { ($0.first?.time ?? -1) >= lower }
                    if mode == .full {
                        (changes, removed) = g.applyFullRescan(results, for: movie, preserving: references)
                    } else {
                        removed = g.discardOfficials(officials, for: movie.id, from: lower, preserving: references)
                        changes = g.applyDetections(results, for: movie.id, from: lower)
                    }
                }
                if mode == .full {
                    self.fullScanSources.insert(movie.id)
                } else {
                    self.fullScanSources.remove(movie.id)
                    rejected += removed.count
                }
                for id in removed { self.undoBoxes[id] = nil }
                if let id = self.clipID, removed.contains(id) {
                    self.clipID = nil
                    self.section = .source
                }
                count += changes.added
                refreshed += changes.refreshed
                updated.formUnion(changes.changed)
                self.reconcile(changes.absorbed)
                for id in changes.changed { self.undoBoxes[id] = nil }
                if mode == .resume { self.requestFusion(match.id) }
                self.enqueueExport(match.id, clips: changes.changed)
            }
            if match.id == self.matchID, let g = self.current,
               let pending = g.timeline.first(where: { updated.contains($0.id) && $0.status == .pending }) {
                self.open(g, pending)
            }
            if mode == .full {
                self.notice = "已从头识别整段录像，找到 \(count) 个待核验片段。已保留核验结果、手工选点和笔记。"
                return
            }
            let summary = !updated.isEmpty
                ? "已更新 \(refreshed) 段轨迹，新增 \(count) 个待核验片段。已保留人工修正和笔记。"
                : "本次没有找到新的背号。可查看同色候选，或暂停后在原片中框选球员。"
            self.notice = rejected > 0 ? "已排除 \(rejected) 个误标裁判的旧候选。" + summary : summary
        }
    }

    private func reconcile(_ joined: [UUID: UUID], starts: [UUID: Double] = [:]) {
        guard !joined.isEmpty else { return }
        if let id = clipID, let replacement = joined[id] { clipID = replacement }
        for old in joined.keys { undoBoxes[old] = nil }
        for j in archive.matches.indices {
            for k in archive.matches[j].clips.indices {
                guard let reference = archive.matches[j].clips[k].technique.referenceID,
                      let old = UUID(uuidString: reference), let new = joined[old] else { continue }
                if let oldOrigin = starts[old], let newOrigin = starts[new] {
                    archive.matches[j].clips[k].technique.rightOffset += oldOrigin - newOrigin
                }
                archive.matches[j].clips[k].technique.referenceID = new.uuidString
            }
        }
    }

    func extend(_ game: Match, clip: Highlight, earlier: Bool) {
        guard busy == nil, let current = archive.matches.first(where: { $0.id == game.id }),
              let old = current.clips.first(where: { $0.id == clip.id }),
              let movie = current.playbackSource(old) else { return }
        let lower = current.source(movie.id)?.url == movie.url ? 0 : (old.analysis?.start ?? old.start)
        let start = earlier ? max(lower, old.start - 5) : old.start
        let end = earlier ? old.end : min(movie.duration, old.end + 5)
        guard start < old.start || end > old.end else { return }
        run(earlier ? "向前延长并追踪球员" : "向后延长并追踪球员") { progress in
            let profile = try await current.kitProfile()
            let boxes = try await ShiftDetector.extend(url: movie.url, clip: old, to: start...end,
                number: current.number, color: current.color, profile: profile, progress: progress)
            let added = earlier ? start...old.start : old.end...end
            let joined = try await self.applyTrack(game: current, movie: movie, original: old, window: old,
                boxes: boxes, bounds: start...end, refreshed: added, profile: profile)
            let extra = boxes.filter { $0.time >= start && $0.time <= end && ($0.time < old.start || $0.time > old.end) }
            self.notice = extra.isEmpty ? "已延长片段，新增画面没有可靠定位。可暂停后框选球员。"
                : "已延长片段，新增画面中有 \(extra.count) 个定位点。"
            if joined > 0 { self.notice = "已延长并合并 \(joined) 个相邻片段。" }
        }
    }

    /// The clip that already covers a moment in the source, preferring the open one.
    func covering(_ game: Match, _ movie: MovieSource, at time: Double, forTracking: Bool = false) -> Highlight? {
        let candidates = game.clips.filter {
            $0.sourceID == movie.id && $0.status != .excluded && (!forTracking || $0.allowsTrackedMerge) &&
            ($0.start...$0.end).contains(time)
        }
        return candidates.first { $0.id == clipID } ?? candidates.min { $0.length < $1.length }
    }
    /// Add a moment to a clip. Marking from the source reuses a covering clip
    /// and only cuts a new one when none exists.
    @discardableResult
    func mark(_ game: Match, _ movie: MovieSource, at time: Double) -> Moment? {
        let clip = covering(game, movie, at: time) ?? capture(game, movie, at: time)
        guard let current = archive.matches.first(where: { $0.id == game.id }) else { return nil }
        return addMoment(current, clip, at: time)
    }
    @discardableResult
    func addMoment(_ game: Match, _ clip: Highlight, at time: Double, topic: Topic? = nil) -> Moment {
        let defaultTopic = topic ?? (game.goal.topic != .none ? game.goal.topic : clip.topics.last ?? .none)
        if let existing = clip.moment(near: time, within: 0.3, technique:defaultTopic.kind == .technique) {
            open(game, clip, section.isClipPage ? section : (game.kind == .practice ? .review : .coach), moment: existing)
            return existing
        }
        let moment = Moment(time: min(clip.end, max(clip.start, time)), topic: defaultTopic)
        edit(game.id, clip.id) { c in
            c.moments.append(moment)
            c.moments.sort { $0.time < $1.time }
            if c.decision == nil { c.decision = moment.time }
        }
        if let g = current, let c = g.clips.first(where: { $0.id == clip.id }) {
            open(g, c, section.isClipPage ? section : (g.kind == .practice ? .review : .coach), moment: moment)
        }
        return moment
    }
    func removeMoment(_ game: Match, _ clip: Highlight, _ id: UUID) {
        edit(game.id, clip.id) { c in
            c.moments.removeAll { $0.id == id }
            for i in c.notes.indices where c.notes[i].moment == id { c.notes[i].moment = nil }
        }
        if momentID == id { momentID = nil }
    }
    @discardableResult
    func capture(_ game: Match, _ movie: MovieSource, at time: Double, margin: Double = 5, favorite: Bool = false, bounds: ClosedRange<Double>? = nil) -> Highlight {
        let excerpt = game.source(movie.id)?.url == movie.url ? nil :
            game.clips.first(where: { $0.analysis?.playbackURL == movie.url })?.analysis
        let a = max(excerpt?.start ?? 0,bounds?.lowerBound ?? time-margin)
        let b = min(movie.duration,bounds?.upperBound ?? time+margin)
        var new = Highlight(sourceID:movie.id, start:a, end:b, favorite:favorite)
        new.decision = time
        new.independentCut = true
        new.analysis = excerpt
        new.ink = movie.strokes
        let available = game.clips.filter {
            $0.sourceID == movie.id && $0.status != .excluded && $0.end >= a && $0.start <= b
        }
        // A cut inside a clip already checked as our player keeps that identity.
        // Marking or cutting never confirms identity by itself.
        if available.contains(where: { $0.status == .kept && ($0.start...$0.end).contains(time) }) { new.status = .kept }
        // A selection made in the source player may be outside the current
        // clip. Keep the same corrected track that the user just saw there.
        let inherited = excerpt != nil ? available.first(where: { $0.id == clipID })?.boxes ?? []
                                       : game.reel(available).flatMap(\.boxes)
        new.boxes = inherited.filter { (a...b).contains($0.time) }
        if let original = available.first(where: { $0.id == clipID && ($0.start...$0.end).contains(time) }) {
            new.ink += original.ink
        }
        update(game.id) { $0.clips.append(new) }
        if let g = current { open(g,new) }
        if favorite || bounds != nil { enqueueExport(game.id, clips: [new.id], explicit:true) }
        return new
    }
    /// Clips tracked by an earlier version lost the player behind others.
    /// Fill those passages once, without touching any chosen position.
    @discardableResult
    func followCovered(_ gameID: UUID, _ clipID: UUID) async -> Highlight? {
        func live() -> Highlight? { archive.matches.first { $0.id == gameID }?.clips.first { $0.id == clipID } }
        guard readFailure == nil, let game = archive.matches.first(where: { $0.id == gameID }), !game.demo,
              let clip = live(), clip.coveredPass != ShiftDetector.coveredVersion, clip.status != .excluded,
              // A track that can still be undone is new and has had this search.
              undoBoxes[clipID] == nil, clip.boxes.count > 8,
              let movie = game.playbackSource(clip), movie.available,
              let asset = try? await AnalysisMedia.asset(movie.url),
              let profile = try? await game.kitProfile(),
              let boxes = try? await ShiftDetector.followCovered(in: asset, boxes: clip.boxes, profile: profile),
              !Task.isCancelled, undoBoxes[clipID] == nil, live()?.boxes == clip.boxes else { return live() }
        update(gameID) { game in
            guard let i = game.clips.firstIndex(where: { $0.id == clipID }) else { return }
            game.clips[i].boxes = boxes
            game.clips[i].coveredPass = ShiftDetector.coveredVersion
        }
        return live()
    }

    func checkSavedTrack(_ game: Match, movie: MovieSource, clip: Highlight) async {
        guard !game.demo, busy == nil, readFailure == nil, undoBoxes[clip.id] == nil,
              let suspect = clip.suspectedSwitch, let asset = try? await AnalysisMedia.asset(movie.url) else { return }
        let reader = ShiftDetector.kitReader(asset)
        guard let a = await ShiftDetector.kit(at: suspect.anchor, reader: reader),
              let b = await ShiftDetector.kit(at: suspect.later, reader: reader),
              a.contradicts(b), !Task.isCancelled, matchID == game.id, clipID == clip.id,
              self.clip?.boxes == clip.boxes, self.clip?.status == .kept, busy == nil else { return }
        track(game, movie: movie, clip: clip, seed: suspect.anchor, automatic: true)
    }

    func track(_ game: Match, movie: MovieSource, clip: Highlight?, seed: PlayerBox,
               confirm: Bool = false, automatic: Bool = false) {
        if busy != nil {
            guard !automatic else { return }
            // Resolve IDs again after an export or another tracking job. The
            // previous click may already have absorbed the selected clip.
            let gameID = game.id, clipID = clip?.id
            pendingSelections.append { [weak self] in
                guard let self, let live = self.archive.matches.first(where: { $0.id == gameID }) else { return }
                let owner = clipID.flatMap { id in live.clips.first { $0.id == id } }
                    ?? self.covering(live, movie, at: seed.time, forTracking: true)
                guard let source = owner.flatMap(live.playbackSource) ?? live.source(movie.id),
                      source.url == movie.url, clipID == nil || owner != nil else { return }
                self.track(live, movie: source, clip: clipID == nil ? nil : owner, seed: seed, confirm: confirm)
            }
            notice = "已记录点选位置，当前任务完成后继续追踪。"
            return
        }
        let existing = clip ?? covering(game, movie, at: seed.time, forTracking: true)
        let limits = game.trackingBounds(for: movie, clip: existing, time: seed.time)
        let expand = !automatic && existing?.independentCut != true && existing?.status != .excluded
        let window = existing ?? Highlight(sourceID: movie.id, start: max(limits.lowerBound, seed.time - 12),
                                            end: min(limits.upperBound, seed.time + 12), ink: movie.strokes)
        run(automatic ? "发现旧轨迹换人，正在按已选球员修正" : "从选定位置向前、向后追踪球员") { progress in
            let drawn = seed
            let seed = confirm || drawn.numberSeen || (drawn.selected == true && !drawn.unresolvedClick)
                ? drawn : try await ShiftDetector.snap(drawn, url: movie.url, color: game.color)
            let profile = try await game.kitProfile()
            let result = try await ShiftDetector.retrack(url: movie.url, seed: seed,
                clip: window, color: game.color, number: game.number, followOutside: expand, searchLimits: limits,
                profile: profile, progress: progress)
            try Task.checkCancellation()
            if automatic {
                var repaired = window
                repaired.boxes = result
                guard repaired.suspectedSwitch == nil,
                      window.boxes.filter({ $0.selected == true && !$0.unresolvedClick }).allSatisfy({ old in
                          result.contains { $0.time == old.time && $0.rect == old.rect && $0.selected == true }
                      }) else { return }
            }
            guard let first = result.first, let last = result.last else { throw ShiftDetector.SelectionError.noPlayer }
            // The search window is not evidence of presence. Keep the original
            // interval but add only time actually reached in the two passes.
            let start = expand ? min(existing?.start ?? first.time, first.time) : window.start
            let end = expand ? max(existing?.end ?? last.time, min(limits.upperBound, last.time + 1.0 / 12)) : window.end
            guard end > start else { throw ShiftDetectionError.noFrames }
            let joined = try await self.applyTrack(game: game, movie: movie, original: existing, window: window,
                boxes: result, bounds: start...end, refreshed: first.time...last.time, profile: profile,
                seed: seed, confirm: confirm, automatic: automatic)
            if automatic {
                self.notice = "已根据手选球员修正旧轨迹，可在“修正轨迹”中撤销。"
                return
            }
            if clip == nil, let g = self.current, g.id == game.id, let target = g.clips.first(where: { $0.id == window.id }) {
                self.open(g, target)
                self.seek = seed.time
            }
            let final = self.archive.matches.first { $0.id == game.id }?.clips.first { $0.id == window.id }
            let summary = joined > 0 ? "已合并 \(joined) 个相邻片段。" : ""
            self.notice = (final?.boxes.count ?? result.count) > 1
                ? "已从 \(clock(seed.time)) 向两端追踪。片段范围为 \(final?.range ?? window.range)。" + summary
                : "只定位到当前帧，请在球员轮廓清楚的位置重新点选。"
        }
    }

    /// Plan the whole splice on a copy so cancellation cannot delete a
    /// neighbour, move a time origin or export a half-finished clip.
    private func applyTrack(game: Match, movie: MovieSource, original: Highlight?, window: Highlight,
                            boxes: [PlayerBox], bounds: ClosedRange<Double>, refreshed: ClosedRange<Double>,
                            profile: SkaterKitProfile, seed: PlayerBox? = nil, confirm: Bool = false,
                            automatic: Bool = false) async throws -> Int {
        try Task.checkCancellation()
        let changed = LocalError("追踪期间片段已改变，保留了最新的编辑。请重新点选。")
        guard let live = archive.matches.first(where: { $0.id == game.id }),
              live.number == game.number, live.color == game.color,
              live.source(movie.id)?.url == game.source(movie.id)?.url else { throw changed }
        let current = live.clips.first { $0.id == window.id }
        guard current?.boxes == original?.boxes, current?.start == original?.start, current?.end == original?.end,
              current?.independentCut == original?.independentCut, current?.status == original?.status else { throw changed }
        var owner = current ?? window
        if original == nil {
            owner.start = bounds.lowerBound
            owner.end = bounds.upperBound
        } else {
            owner.extendTrackedRange(bounds)
        }
        owner.boxes = boxes
        owner.coveredPass = ShiftDetector.coveredVersion
        owner.modified = true
        if owner.decision == nil { owner.decision = seed?.time }
        if confirm {
            owner.status = .kept
            owner.reviewedFrom = nil
            owner.reviewedThrough = nil
        }
        var planned = live
        planned.clips.removeAll { $0.id == owner.id }
        planned.clips.append(owner)
        var joined = [UUID: UUID]()
        if !automatic && live.source(movie.id)?.url == movie.url {
            joined = try await planned.connectTrackedClips(into: owner.id, movie: movie,
                refreshed: seed == nil ? nil : refreshed, profile: profile)
            if seed != nil {
                let additions = try await planned.joinSupportedNeighbors(into: owner.id, movie: movie, profile: profile)
                joined.merge(additions) { current, _ in current }
            }
        }
        let originals = live.clips.filter { $0.id == owner.id || joined[$0.id] != nil }
        if !joined.isEmpty, let merged = planned.clips.first(where: { $0.id == owner.id }) {
            owner = merged
            var seams = [refreshed.lowerBound, refreshed.upperBound]
            for old in originals where old.id != owner.id {
                seams += [old.start, old.end]
                if let first = old.boxes.first, let last = old.boxes.last { seams += [first.time, last.time] }
            }
            owner.boxes = try await ShiftDetector.repairJoins(url: movie.url, positions: owner.boxes, seams: seams,
                color: live.color, number: live.number, profile: profile)
        }
        try Task.checkCancellation()
        guard let latest = archive.matches.first(where: { $0.id == game.id }),
              latest.clips.filter({ $0.id == owner.id || joined[$0.id] != nil }) == originals,
              latest.number == game.number, latest.color == game.color else { throw changed }
        let starts = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0.start) })
        var references = [UUID: TechniqueRecord]()
        update(game.id) { game in
            game.clips.removeAll { joined[$0.id] != nil }
            if let i = game.clips.firstIndex(where: { $0.id == owner.id }) { game.clips[i] = owner }
            else { game.clips.append(owner) }
        }
        if let id = clipID, joined[id] != nil { clipID = owner.id }
        for old in joined.keys { undoBoxes[old] = nil }
        exportQueue.removeAll { joined[$0.1] != nil }
        for j in archive.matches.indices {
            for k in archive.matches[j].clips.indices {
                let clip = archive.matches[j].clips[k]
                guard let value = clip.technique.referenceID, let id = UUID(uuidString: value),
                      let start = starts[id], id != owner.id || start != owner.start else { continue }
                references[clip.id] = clip.technique
                archive.matches[j].clips[k].technique.referenceID = owner.id.uuidString
                archive.matches[j].clips[k].technique.rightOffset += start - owner.start
            }
        }
        if !originals.isEmpty {
            undoBoxes[owner.id] = TrackUndo(originals: originals, applied: owner, references: references)
        }
        if !automatic { requestFusion(game.id) }
        let needsMedia = originals.contains { $0.analysis != nil } && owner.analysis?.covers(owner) != true
        if live.source(movie.id)?.url == movie.url {
            enqueueExport(game.id, clips: [owner.id], explicit: needsMedia)
        }
        return joined.count
    }

    func undoTrack(gameID: UUID, clipID: UUID) {
        guard busy == nil, let undo = undoBoxes[clipID],
              var live = archive.matches.first(where: { $0.id == gameID })?.clips.first(where: { $0.id == clipID })
        else { return }
        // Saving the analysis movie can finish between tracking and undo.
        live.analysis = undo.applied.analysis
        guard live == undo.applied else {
            message = "这段视频在追踪后有新的编辑，无法直接撤销合并。"
            return
        }
        let starts = Dictionary(uniqueKeysWithValues: undo.originals.map { ($0.id, $0.start) })
        for clip in archive.matches.flatMap(\.clips) where clip.technique.referenceID == clipID.uuidString {
            if let old = undo.references[clip.id], let reference = old.referenceID.flatMap(UUID.init(uuidString:)),
               let origin = starts[reference] {
                if abs(old.rightOffset + (origin - live.start) - clip.technique.rightOffset) < 0.00001 { continue }
            } else if starts[clipID] == live.start {
                continue
            }
            message = "追踪后已设置新的技术对照，撤销会改变对照位置。"
            return
        }
        update(gameID) { game in
            game.clips.removeAll { $0.id == clipID }
            game.clips.append(contentsOf: undo.originals)
        }
        for j in archive.matches.indices {
            for k in archive.matches[j].clips.indices {
                let current = archive.matches[j].clips[k]
                guard let old = undo.references[current.id], current.technique.referenceID == clipID.uuidString else { continue }
                archive.matches[j].clips[k].technique.referenceID = old.referenceID
                archive.matches[j].clips[k].technique.rightOffset = old.rightOffset
            }
        }
        undoBoxes[clipID] = nil
        if self.clipID == clipID && !undo.originals.contains(where: { $0.id == clipID }) {
            self.clipID = undo.originals.first?.id
        }
        save()
        notice = "已恢复原片段范围和追踪位置。"
    }

    func saveAnalysis(_ game: Match, _ clip: Highlight) {
        enqueueExport(game.id, clips:[clip.id], explicit:true)
    }

    func saveConfirmed() {
        guard busy == nil, readFailure == nil else { return }
        for game in archive.matches where !game.demo {
            for clip in game.kept where AnalysisMedia.eligible(game,clip) {
                exportQueue.append((game.id,clip.id))
            }
        }
        if exportQueue.isEmpty { notice = "暂无带球员定位、已核验为本人的片段。" }
        beginQueuedExport()
    }

    private func enqueueExport(_ game: UUID, clips: [UUID], explicit: Bool = false) {
        guard readFailure == nil, !clips.isEmpty,
              let match = archive.matches.first(where: { $0.id == game }), !match.demo else { return }
        for id in clips {
            guard let clip = match.clips.first(where: { $0.id == id }),
                  explicit || (clip.status == .kept && preferences.saveOnConfirm) || preferences.autoExport,
                  !exportQueue.contains(where: { $0.0 == game && $0.1 == id }) else { continue }
            if AnalysisMedia.eligible(match, clip) {
                exportQueue.append((game,id))
            }
        }
        beginQueuedExport()
    }

    // Entering an existing match and making a fresh confirmation share
    // this queue. Finish linking shifts before exporting their excerpts.
    func requestFusion(_ gameID: UUID) {
        guard readFailure == nil, !fusionQueue.contains(gameID),
              let match = archive.matches.first(where: { $0.id == gameID }), !match.demo,
              match.movies.contains(where: { !match.fusionPairs(for: $0.id).isEmpty }) else { return }
        fusionQueue.append(gameID)
        beginQueuedExport()
    }

    private func beginFusion(_ gameID: UUID) -> Bool {
        guard let snapshot = archive.matches.first(where: { $0.id == gameID }),
              !snapshot.demo, readFailure == nil else { return false }
        let work = snapshot.movies.compactMap { movie -> (MovieSource, [(Highlight, Highlight)])? in
            guard movie.available else { return nil }
            let pairs = snapshot.fusionPairs(for: movie.id).filter {
                let stamp = ShiftPair(movie, $0.0, $0.1, snapshot)
                return checkedPairs[$0.1.id] != stamp
            }
            return pairs.isEmpty ? nil : (movie,pairs)
        }
        guard !work.isEmpty else { return false }
        let total = work.reduce(0) { $0 + $1.1.count }
        run("核对相邻片段并补追球员") { progress in
            let inspect = work.contains { $0.1.contains { $0.1.start > $0.0.end + 0.145 } }
            let profile = inspect ? try await snapshot.kitProfile() : SkaterKitProfile([])
            var completed = 0, merged = 0
            for (movie,pairs) in work {
                var paths = [UUID: [PlayerBox]]()
                var checked = [UUID: ShiftPair]()
                for (left,right) in pairs {
                    try Task.checkCancellation()
                    let base = completed
                    let from = min(left.end, right.start), to = max(left.end, right.start)
                    self.busy = "核对 \(snapshot.number) 号 · \(clock(from)) 至 \(clock(to)) · \(base+1)/\(total)"
                    if right.start > left.end + 0.145 {
                        paths[right.id] = try await ShiftDetector.bridge(movie: movie, left: left, right: right,
                            number: snapshot.number, color: snapshot.color, profile: profile) {
                            progress((Double(base) + $0) / Double(total))
                        }
                    }
                    checked[right.id] = ShiftPair(movie, left, right, snapshot)
                    completed += 1
                    progress(Double(completed) / Double(total))
                }
                try Task.checkCancellation()
                guard let live = self.archive.matches.first(where: { $0.id == gameID }),
                      let original = live.source(movie.id), original.url == movie.url,
                      original.available else { continue }
                // If the user corrected a position while decoding, do not
                // apply an old path to the new selection or to new neighbours.
                let valid = live.fusionPairs(for: movie.id).filter {
                    checked[$0.1.id] == ShiftPair(original, $0.0, $0.1, live)
                }
                for (_,right) in valid { self.checkedPairs[right.id] = checked[right.id] }
                let validIDs = Set(valid.map { $0.1.id })
                guard valid.contains(where: { $0.1.start <= $0.0.end + 0.145 || paths[$0.1.id] != nil }) else { continue }
                var changes = Match.DetectionChanges()
                self.update(gameID) { match in
                    changes = match.fuseShifts(for: movie.id, bridges: paths.filter { validIDs.contains($0.key) },
                                              eligible: validIDs)
                }
                merged += changes.absorbed.count
                let starts = Dictionary(uniqueKeysWithValues: live.clips.map { ($0.id, $0.start) })
                self.reconcile(changes.absorbed, starts: starts)
                self.exportQueue.removeAll { $0.0 == gameID && changes.absorbed[$0.1] != nil }
                for id in changes.changed {
                    self.undoBoxes[id] = nil
                    let hadMedia = live.clips.contains { ($0.id == id || changes.absorbed[$0.id] == id) && $0.analysis != nil }
                    self.enqueueExport(gameID, clips: [id], explicit: hadMedia)
                }
            }
            if merged > 0, let game = self.archive.matches.first(where: { $0.id == gameID }) {
                self.notice = "已合并 \(merged) 处连续片段，现有 \(game.kept.count) 个已确认回合。"
            } else {
                self.notice = "相邻片段之间的定位证据不足，已保留原分段。"
            }
        }
        return true
    }

    private func beginQueuedExport() {
        guard busy == nil else { return }
        while !pendingSelections.isEmpty {
            pendingSelections.removeFirst()()
            if busy != nil { return }
        }
        while !fusionQueue.isEmpty {
            if beginFusion(fusionQueue.removeFirst()) { return }
        }
        guard !exportQueue.isEmpty else { return }
        let requests = exportQueue
        exportQueue = []
        let folder = analysisFolder, root = libraryFolder, blur = preferences.blurFaces
        let options = preferences
        let external = options.output.flatMap { url -> URL? in
            guard options.autoExport, url.standardizedFileURL.path != root.standardizedFileURL.path,
                  LibraryMedia.portable(url,root:root).isFileURL else { return nil }
            return url
        }
        run("正在保存球员分析片段") { progress in
            guard !LibraryMedia.portable(folder,root:root).isFileURL else {
                throw LocalError("片段目录必须位于资料库中，请检查文件夹链接。")
            }
            var stored = 0
            for (index, request) in requests.enumerated() {
                try Task.checkCancellation()
                let (gameID, clipID) = request
                guard let game = self.archive.matches.first(where: { $0.id == gameID }),
                      let clip = game.clips.first(where: { $0.id == clipID }),
                      AnalysisMedia.eligible(game,clip) else { continue }
                let report: Progress = { fraction in
                    progress((Double(index) + fraction) / Double(requests.count))
                }
                let media = try await AnalysisMedia.ensure(game:game,clip:clip,folder:folder,blurFaces:blur,progress:report)
                if clip.analysis == media { continue }
                self.update(gameID) { value in
                    guard let i = value.clips.firstIndex(where: { $0.id == clipID }),
                          value.clips[i].start == media.start, value.clips[i].end == media.end else { return }
                    value.clips[i].analysis = media
                }
                try self.saveChanges()
                stored += 1
                if let external, let item = SavedCut(game:game, clip:clip) {
                    try await SavedCut.write([item],to:external,create:false,marked:options.marked,blur:blur,progress:report)
                }
            }
            self.notice = stored > 0 ? "已保存 \(stored) 段球员分析视频 · \(folder.path)" : "已检查片段，已有的分析视频会继续使用。"
        }
    }

    func exportFiles(_ items: [SavedCut], marked: Bool, blur: Bool) {
        guard !items.isEmpty else { return }
        let folder = outputFolder
        let create = folder.standardizedFileURL.path == analysisFolder.standardizedFileURL.path
        run("正在保存 \(items.count) 段 MP4") { progress in
            try await SavedCut.write(items, to: folder, create: create, marked: marked, blur: blur, progress: progress)
            self.notice = "已保存 \(items.count) 段 MP4 · \(folder.path)"
        }
    }

    func demo() {
        if let sample = archive.matches.first(where: { $0.demo }), let url = sample.movies.first?.url, FileManager.default.fileExists(atPath:url.path) {
            open(sample); return
        }
        run("生成本地演示录像") { progress in
            let sample = try await DemoMovie.generate(in: Self.folder, progress:progress)
            try Task.checkCancellation()
            self.archive.matches.insert(sample,at:0)
            self.open(sample)
        }
    }
    func ask(_ match: Match, _ clip: Highlight, time: Double, context: String = "",
             title: String = "AI 战术复盘", images: [Data]? = nil, tactical: TacticalContext? = nil,
             moment chosen: UUID? = nil) {
        // Every question belongs to a moment. Without one near this time, add it
        // so the answer shows up with the conclusion and in the growth record.
        var clip = clip
        let isTech = images != nil
        let chosenMoment = chosen.flatMap { id in
            clip.moments.first { $0.id == id && ($0.topic.kind == .technique) == isTech }
        }
        if chosenMoment == nil, clip.moment(near: time, technique:isTech) == nil,
           clip.start <= time, time <= clip.end {
            let topic: Topic = images != nil ? (Topic(rawValue: clip.technique.focus) ?? .none)
                                             : (match.goal.topic.kind == .tactic ? match.goal.topic : .none)
            let added = Moment(time: time, topic: topic)
            edit(match.id, clip.id) { c in
                c.moments.append(added)
                c.moments.sort { $0.time < $1.time }
            }
            clip.moments.append(added)
        }
        let role = clip.role.isEmpty ? match.role : clip.role
        var focus = tactical
        if !isTech && context.isEmpty && focus == nil {
            // Never use a later sighting to infer the decision-time position.
            let past = clip.boxes.filter { $0.time <= time + 1e-6 && $0.time >= clip.start }
            if ReviewTrack(boxes:clip.boxes).foot(at:time) != nil,
               let feet = ReviewTrack(boxes:past).foot(at:time) {
                focus = TacticalContext(space: .image, origin: feet)
            }
        }
        let task = isTech ? "根据提供的画面和测量值，比较同一动作阶段，指出一个可改善的动作、练习方式和判断改进的依据。避免推测肌肉发力、伤病或把成年运动员的角度当作儿童标准。" :
            "只根据决策时刻及之前的站位和分工分析。先判断球员能看到什么、能否接应，以及对手是否能封住路线。关键信息不足时，先问孩子一两个具体问题。信息足够时，给出一个首选动作、理由及风险。区分实际站位和假设路线。"
        let moment = chosenMoment ?? clip.moment(near: time, technique:isTech)
        let fallback = (moment?.coachQuestion.isEmpty ?? true) ? (moment?.topic ?? .none).question : moment?.coachQuestion ?? ""
        var text = """
        你是青少年冰球教练。用简短中文回答，区分画面证据和推测。\(match.demo ? "本次为虚构战术演示。" : "")
        球员为\(match.color.rawValue)队服，\(match.number) 号。位置及教练分工为\(role.isEmpty ? "未知" : role)。
        \(task)
        \(context.isEmpty ? fallback : context)
        """
        if !isTech, let choice = moment?.childChoice, !choice.isEmpty { text += "\n孩子最初的选择是" + choice }
        if !match.goal.isEmpty, (match.goal.topic.kind == .technique) == isTech {
            text += "\n本场练习目标是" + match.goal.label + "。"
        }
        prompt = PromptDraft(match: match.id, clip: clip.id, time: time, title: title, text: text,
                             images: images ?? [], movie: isTech ? nil : match.playbackSource(clip)?.url,
                             start: clip.start, tactical: focus, technique: isTech, moment: moment?.id)
    }

    /// A route and its explanation share an identifier. Neither replaces the
    /// recorded play nor a simulation drawn by the reviewer.
    func recordCoachTurn(_ turn: CoachTurn, draft: PromptDraft, model: String) throws {
        guard readFailure == nil, let match = archive.matches.first(where: { $0.id == draft.match }),
              let original = match.clips.first(where: { $0.id == draft.clip }),
              original.start <= draft.time, draft.time <= original.end else {
            throw LocalError("当前片段已更改，无法把回答写入此处。")
        }
        let note = AnalysisNote(id: turn.id, time: draft.time, module: draft.title, model: model,
                                question: turn.question, reply: turn.reply, moment: draft.moment)
        edit(draft.match, draft.clip) { clip in
            clip.notes.insert(note, at: 0)
            if let advice = turn.advice {
                clip.board.advice = [advice] + (clip.board.advice ?? [])
            }
        }
        try saveChanges()
    }
}
