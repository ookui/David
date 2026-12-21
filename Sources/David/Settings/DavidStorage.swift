import Foundation

/// Device preferences stay out of the shared match archive. Zero means adapt
/// to each source's duration. A nil output follows the current library.
struct DavidPreferences: Codable, Equatable {
    static let defaultsKey = "David.preferences.v1"
    static let libraryKey = "David.activeLibrary"
    var scanInterval: Double = 0
    var padding = 5
    var autoScan = true
    var marked = true
    var blurFaces = false
    var autoExport = false
    var output: URL?
    /// Optional so that preferences saved by older versions still decode.
    var exportOnConfirm: Bool? = nil
    var saveOnConfirm: Bool {
        get { exportOnConfirm ?? true }
        set { exportOnConfirm = newValue }
    }

    static func read(_ defaults: UserDefaults?) -> Self {
        guard let data = defaults?.data(forKey: defaultsKey),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return value
    }
}

enum LibraryMedia {
    private static let scheme = "david-media"

    /// Only use relative paths for media inside this library. Imported
    /// references outside it always remain references.
    static func portable(_ url: URL, root: URL) -> URL {
        guard url.isFileURL else { return url }
        let base = root.standardizedFileURL.pathComponents
        let full = url.standardizedFileURL.pathComponents
        guard full.count > base.count, full.starts(with: base),
              url.resolvingSymlinksInPath().pathComponents.starts(with: root.resolvingSymlinksInPath().pathComponents)
        else { return url }
        var parts = URLComponents()
        parts.scheme = scheme
        parts.path = "/" + full.dropFirst(base.count).joined(separator: "/")
        return parts.url ?? url
    }

    static func resolve(_ url: URL, root: URL) throws -> URL {
        if url.isFileURL { return url }
        guard url.scheme == scheme, url.host == nil, url.query == nil, url.fragment == nil,
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path,
              path.hasPrefix("/"), !path.utf8.contains(0) else { throw LocalError("资料库中的录像地址无效。") }
        let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard segments.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else {
            throw LocalError("资料库中的相对录像路径无效。")
        }
        let file = root.appendingPathComponent(String(path.dropFirst()), isDirectory: false)
        guard file.resolvingSymlinksInPath().pathComponents.starts(with: root.resolvingSymlinksInPath().pathComponents)
        else { throw LocalError("录像路径超出资料库，请检查文件夹链接。") }
        return file
    }

    /// Update original video and local comparison clip references together.
    static func mapping(_ source: Archive, transform: (URL) throws -> URL) throws -> Archive {
        var archive = source
        for i in archive.matches.indices {
            for j in archive.matches[i].movies.indices {
                let old = archive.matches[i].movies[j].url
                archive.matches[i].movies[j].url = try transform(old)
            }
            for j in archive.matches[i].clips.indices {
                if var media = archive.matches[i].clips[j].analysis {
                    media.url = try transform(media.url)
                    archive.matches[i].clips[j].analysis = media
                }
                var record = archive.matches[i].clips[j].technique
                guard let path = record.externalPath else { continue }
                let old: URL
                if path.hasPrefix(scheme + ":") {
                    guard let ref = URL(string: path) else { throw LocalError("对照录像地址无效。") }
                    old = ref
                } else { old = URL(fileURLWithPath: path) }
                let file = try transform(old)
                let updated = file.isFileURL ? file.path : file.absoluteString
                record.externalPath = updated
                if record.referenceID == "local:" + path { record.referenceID = "local:" + updated }
                archive.matches[i].clips[j].technique = record
            }
        }
        return archive
    }

    /// Publish the index last. Original match recordings and externally
    /// linked comparison movies are references only, even for old settings.
    static func duplicate(_ source: Archive, from previous: URL? = nil, to root: URL,
                          blurFaces: Bool = false,
                          progress: @escaping @Sendable (Double) -> Void) async throws {
        let files = FileManager.default
        let target = root.appendingPathComponent("matches.json")
        guard !files.fileExists(atPath: target.path) else { throw LocalError("此处已有资料库，请直接打开或选择其他文件夹。") }
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let excerpts = AnalysisMedia.folder(for: source, root: root)
        guard !portable(excerpts, root:root).isFileURL else { throw LocalError("片段目录应位于资料库内。") }
        let examples: [URL]
        if let previous {
            let folder = previous.appendingPathComponent("Examples", isDirectory:true)
            if files.fileExists(atPath:folder.path) && !portable(folder,root:previous).isFileURL {
                examples = try files.contentsOfDirectory(at:folder, includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey], options:[.skipsHiddenFiles])
                    .filter {
                        guard ["mp4","m4v","mov"].contains($0.pathExtension.lowercased()) else { return false }
                        let info = try $0.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                        return info.isRegularFile == true && info.isSymbolicLink != true
                    }
            } else { examples = [] }
        } else { examples = [] }
        let total = max(1, source.matches.reduce(examples.count) { $0 + $1.clips.count })
        var created = [URL]()
        var completed = 0
        let staging = root.appendingPathComponent(".david-\(UUID().uuidString).json")
        defer { try? files.removeItem(at: staging) }
        do {
            var destination = source
            var examplesByPath = [String: URL]()
            for example in examples {
                try Task.checkCancellation()
                let folder = root.appendingPathComponent("Examples",isDirectory:true)
                guard !portable(folder,root:root).isFileURL else { throw LocalError("示范视频目录超出资料库。") }
                try files.createDirectory(at:folder,withIntermediateDirectories:true)
                let file = folder.appendingPathComponent(example.lastPathComponent)
                if files.fileExists(atPath:file.path) {
                    guard files.contentsEqual(atPath:file.path,andPath:example.path) else {
                        throw LocalError("目标文件夹中已有同名示范，请选择新的资料库文件夹。")
                    }
                } else {
                    try files.copyItem(at:example,to:file)
                    created.append(file)
                }
                examplesByPath[example.standardizedFileURL.path] = file
                completed += 1
                progress(Double(completed) / Double(total))
            }
            for (i,game) in source.matches.enumerated() {
                for (j,clip) in game.clips.enumerated() {
                    try Task.checkCancellation()
                    var copy = clip
                    copy.analysis = nil
                    if let path = copy.technique.externalPath,
                       let file = examplesByPath[URL(fileURLWithPath:path).standardizedFileURL.path] {
                        copy.technique.externalPath = file.path
                        if copy.technique.referenceID == "local:" + path { copy.technique.referenceID = "local:" + file.path }
                    }
                    // Previously saved cuts may be the only copies left after
                    // moving the original to Trash, even without player boxes.
                    let preserve = !game.demo && clip.status != .excluded && clip.analysis != nil
                    if preserve || (clip.status == .kept && AnalysisMedia.eligible(game,clip)) {
                        let n = completed
                        let media = try await AnalysisMedia.ensure(game:game,clip:clip,folder:excerpts,
                                                                  blurFaces:blurFaces, preservingSource:preserve) {
                            progress((Double(n) + $0) / Double(total))
                        }
                        if media.url != clip.analysis?.url { created.append(media.url) }
                        copy.analysis = media
                    }
                    destination.matches[i].clips[j] = copy
                    completed += 1
                    progress(Double(completed) / Double(total))
                }
            }
            try Task.checkCancellation()
            try destination.write(staging)
            try files.moveItem(at: staging, to: target)
            progress(1)
        } catch {
            for file in created { try? files.removeItem(at: file) }
            throw error
        }
    }

}

extension Archive {
    func encoded(at file: URL) throws -> Data {
        let value = try LibraryMedia.mapping(self) {
            LibraryMedia.portable($0, root: file.deletingLastPathComponent())
        }
        return try JSONEncoder().encode(value)
    }

    static func decoded(_ data: Data, at file: URL) throws -> Archive {
        var archive = try JSONDecoder().decode(Archive.self, from: data)
        guard (1...Archive.currentVersion).contains(archive.version) else { throw LocalError("请使用新版 David 读取比赛记录。") }
        // Older records are upgraded in memory and written in the new format on the next save.
        archive.version = Archive.currentVersion
        archive.linkPlayers()
        return try LibraryMedia.mapping(archive) {
            try LibraryMedia.resolve($0, root: file.deletingLastPathComponent())
        }
    }

    /// A cloud sync can install a newer archive between opening and saving.
    /// Compare the exact revision read and refuse to silently overwrite it.
    func save(at file: URL, replacing expected: Data?) throws -> Data {
        let files = FileManager.default
        if expected == nil {
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let data = try encoded(at: file)
        if let expected {
            func replace(_ url: URL) throws {
                guard try Data(contentsOf: url) == expected else {
                    throw LocalError("资料库已在其他位置更新。已暂停写入，请将当前内容复制到新目录，再打开更新后的资料库。")
                }
                try data.write(to: url, options: .atomic)
            }
            if try file.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem == true {
                var coordinationError: NSError?
                var writeError: Error?
                NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { url in
                    do { try replace(url) } catch { writeError = error }
                }
                if let coordinationError { throw coordinationError }
                if let writeError { throw writeError }
            } else {
                try replace(file)
            }
        } else {
            let staging = file.deletingLastPathComponent().appendingPathComponent(".david-\(UUID()).json")
            defer { try? files.removeItem(at: staging) }
            try data.write(to: staging, options: .withoutOverwriting)
            try files.moveItem(at: staging, to: file)
        }
        return data
    }
}

struct SavedCut: Sendable {
    let cut: VideoCut
    let name: String

    init?(game: Match, clip: Highlight) {
        guard clip.start >= 0, clip.end > clip.start, let single = game.reel([clip]).first else { return nil }
        cut = single
        let base = String(game.name.prefix(35)) + "-" + game.number + "-" + clock(clip.start)
        name = Self.safeName(base) + "-" + clip.id.uuidString.prefix(8)
    }

    static func safeName(_ value: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/:").union(.controlCharacters)
        let clean = value.components(separatedBy: disallowed).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return clean.isEmpty ? "David" : clean
    }

    static func write(_ items: [SavedCut], to folder: URL, create: Bool, marked: Bool, blur: Bool,
                      progress: @escaping @Sendable (Double) -> Void) async throws {
        let files = FileManager.default
        if create { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        guard files.isWritableFile(atPath: folder.path) else {
            throw LocalError("片段目录不可用，请检查网盘同步或在设置中重新选择。\n\(folder.path)")
        }
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            // Publish by moving a unique staging file. Neither a previous
            // export nor a file synced during the render may be overwritten.
            let staging = folder.appendingPathComponent(".cut-\(UUID()).mp4")
            defer { try? files.removeItem(at: staging) }
            try await VideoExporter.export([item.cut], to: staging, marked: marked, blurFaces: blur) { fraction in
                progress((Double(index) + fraction) / Double(items.count))
            }
            try Task.checkCancellation()
            var url = folder.appendingPathComponent(item.name + ".mp4")
            var n = 2
            while files.fileExists(atPath: url.path) {
                url = folder.appendingPathComponent(item.name + "-\(n).mp4")
                n += 1
            }
            try files.moveItem(at: staging, to: url)
        }
    }
}
