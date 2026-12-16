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
    private var exportQueue: [(UUID, UUID)] = []
    @Published var archive = Archive() {
        didSet {
            revision &+= 1
            if !loadingLibrary { scheduleSave() }
        }
    }
    @Published var matchID: UUID?
    @Published var movieID: UUID?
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
    struct TrackUndo {
        let boxes: [PlayerBox]
        let modified: Bool
        let decision: Double?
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
        undoBoxes = [:]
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
    private func saveChanges() throws {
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
        case .rink, .simulate, .coach: return current != nil && current?.kind != .practice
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
        var changed = false
        update(id) { game in
            guard let i = game.clips.firstIndex(where: { $0.id == clipID }) else { return }
            let old = game.clips[i]
            block(&game.clips[i])
            let clip = game.clips[i]
            changed = preferences.saveOnConfirm && clip.status == .kept && (old.status != clip.status ||
                old.start != clip.start || old.end != clip.end || (old.boxes != clip.boxes && clip.analysis == nil))
        }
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
                if let i = g.movies.firstIndex(where: { $0.id == movie.id }) { g.movies[i].url = url }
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
                if Task.isCancelled { self.exportQueue = [] }
                else { self.beginQueuedExport() }
            }
            do { try await work(callback) }
            catch { if !Task.isCancelled { self.message = error.localizedDescription } }
            if Task.isCancelled { self.notice = "已取消\(label)" }
        }
    }
    func scan(_ game: Match, movies: [MovieSource], interval: Double?, pad: Double) {
        run("识别 \(game.number) 号 · \(movies.count) 段录像") { progress in
            var count = 0, refreshed = 0
            for (index,movie) in movies.enumerated() {
                var alternatives = [[PlayerBox]]()
                let results = try await ShiftDetector.scan(url: movie.url, number: game.number, color: game.color, interval: interval ?? movie.preferredInterval, padding: pad, seed:nil, candidatesFound:{ alternatives = $0 }) { fraction in
                    progress((Double(index) + fraction) / Double(movies.count))
                }
                try Task.checkCancellation()
                var created = [UUID]()
                self.update(game.id) { g in
                    if let i = g.movies.firstIndex(where: { $0.id == movie.id }) { g.movies[i].scanned = true; g.movies[i].candidateFrames = alternatives }
                    let changes = g.applyDetections(results, for: movie.id)
                    count += changes.added
                    refreshed += changes.refreshed
                    created = g.clips.suffix(changes.added).map(\.id)
                }
                self.enqueueExport(game.id, clips: created)
            }
            if count + refreshed > 0, game.id == self.matchID, let g = self.current,
               let pending = g.timeline.first(where: { c in c.status == .pending && movies.contains { $0.id == c.sourceID } }) {
                self.open(g, pending)
            }
            self.notice = count + refreshed > 0
                ? "已更新 \(refreshed) 段轨迹，新增 \(count) 个待核验片段。已保留人工修正和笔记。"
                : "没有可更新的自动片段。可查看同色候选，或暂停后在原片中框选球员。"
        }
    }
    /// The clip that already covers a moment in the source, preferring the open one.
    func covering(_ game: Match, _ movie: MovieSource, at time: Double) -> Highlight? {
        let candidates = game.clips.filter {
            $0.sourceID == movie.id && $0.status != .excluded && ($0.start...$0.end).contains(time)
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
        if let existing = clip.moment(near: time, within: 0.3) {
            open(game, clip, section.isClipPage ? section : (game.kind == .practice ? .review : .coach), moment: existing)
            return existing
        }
        let defaultTopic = topic ?? (game.goal.topic != .none ? game.goal.topic : clip.topics.last ?? .none)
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
    func track(_ game: Match, movie: MovieSource, clip: Highlight?, seed: PlayerBox) {
        guard busy == nil else { return }
        let c = clip ?? Highlight(sourceID: movie.id, start: max(0, seed.time-12),
                                  end: min(movie.duration, seed.time+12))
        run("向前后追踪球员") { progress in
            let drawn = seed
            let seed = await ShiftDetector.snap(drawn, url: movie.url)
            let snapped = seed.rect != drawn.rect
            let result = try await ShiftDetector.retrack(url: movie.url, seed: seed,
                clip: c, color: game.color, progress: progress)
            try Task.checkCancellation()
            let target = clip ?? self.capture(game,movie,at:seed.time,margin:12)
            self.undoBoxes[target.id] = TrackUndo(boxes: target.boxes, modified: target.modified, decision: target.decision)
            self.edit(game.id,target.id) {
                $0.boxes = result
                $0.modified = true
                if $0.decision == nil { $0.decision = seed.time }
            }
            if clip == nil { self.enqueueExport(game.id, clips: [target.id]) }
            self.notice = result.count > 1
                ? (snapped ? "框选已贴合到画面中的球员，" : "未在框内识别出完整球员，按原框追踪，") + "已更新 \(result.count) 个定位点。交叉或遮挡时，无法定位的画面会暂时隐藏标记。"
                : "只定位到当前帧，请在背号更清楚的位置重新框选。"
        }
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

    private func beginQueuedExport() {
        guard busy == nil, !exportQueue.isEmpty else { return }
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
        if (chosen.flatMap { id in clip.moments.first { $0.id == id } }) == nil, clip.moment(near: time) == nil,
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
        let isTech = images != nil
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
        let moment = chosen.flatMap { id in clip.moments.first { $0.id == id } } ?? clip.moment(near: time)
        let fallback = (moment?.coachQuestion.isEmpty ?? true) ? (moment?.topic ?? .none).question : moment?.coachQuestion ?? ""
        var text = """
        你是青少年冰球教练。用简短中文回答，区分画面证据和推测。\(match.demo ? "本次为虚构战术演示。" : "")
        球员为\(match.color.rawValue)队服，\(match.number) 号。位置及教练分工为\(role.isEmpty ? "未知" : role)。
        \(task)
        \(context.isEmpty ? fallback : context)
        """
        if !isTech, let choice = moment?.childChoice, !choice.isEmpty { text += "\n孩子最初的选择是" + choice }
        if !match.goal.isEmpty { text += "\n本场练习目标是" + match.goal.label + "。" }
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
