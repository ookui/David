import Foundation
import AVFoundation

struct TechniqueExample: Identifiable, Sendable {
    let name: String
    let title: String
    let path: String

    static let list = [
        TechniqueExample(name: "Connor McDavid", title: "高速带球、加速过人", path: "dal-edm-mcdavid-scores-goal-against-jake-oettinger-6369802479112"),
        TechniqueExample(name: "Nathan MacKinnon", title: "冲刺加速、追球", path: "njd-col-mackinnon-scores-goal-against-jake-allen-6407571181112"),
        TechniqueExample(name: "Cale Makar", title: "横向移动、变向", path: "topic/top-plays/nhl-edge-makar-lateral-movement-6350418189112"),
        TechniqueExample(name: "Sidney Crosby", title: "接球、反手射门", path: "pit-car-crosby-scores-goal-against-frederik-andersen-6391150772112")
    ]

    var id: String { String(path.split(separator:"-").last ?? "") }
    var filename: String { "\(name) - \(id).mp4" }
    var page: URL { URL(string: "https://www.nhl.com/video/" + path)! }

    static func label(for file: URL) -> String {
        guard let example = list.first(where: { $0.filename == file.lastPathComponent }) else {
            return file.deletingPathExtension().lastPathComponent
        }
        return "\(example.name) · \(example.title)"
    }
}

/// Only player-supplied, unencrypted progressive files. Resolve the current
/// public player configuration on a cache miss. Never store expiring URLs.
enum NHLExampleSource {
    static let account = "6415718365001"

    static func rendition(_ data: Data, id: String) throws -> (url: URL, size: Int) {
        let unavailable = LocalError("NHL 暂未提供可直接播放的 MP4。可查看原页面，或导入已有示范。")
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String:Any],
              json["account_id"] as? String == account, json["id"] as? String == id,
              let sources = json["sources"] as? [[String:Any]] else { throw unavailable }
        for source in sources {
            guard source["container"] as? String == "MP4",
                  source["key_systems"] == nil, source["drm"] == nil,
                  let size = source["size"] as? Int, (1...100_000_000).contains(size),
                  let address = source["src"] as? String, let url = URL(string: address),
                  url.scheme == "https", url.host?.hasSuffix(".brightcovecdn.com") == true,
                  url.user == nil, url.password == nil, url.port == nil,
                  url.pathExtension.lowercased() == "mp4" else { continue }
            return (url,size)
        }
        throw unavailable
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https" else {
            throw LocalError("未能从 NHL 取得示范，请检查网络或查看原页面。")
        }
    }

    static func fetch(_ example: TechniqueExample, into staging: URL) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 180
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let config = URL(string:"https://players.brightcove.net/\(account)/default_default/config.json")!
        let (settings, response) = try await session.data(from: config)
        try check(response)
        guard let player = try JSONSerialization.jsonObject(with:settings) as? [String:Any],
              player["account_id"] as? String == account,
              let cloud = player["video_cloud"] as? [String:Any],
              let policy = cloud["policy_key"] as? String, !policy.isEmpty,
              policy.rangeOfCharacter(from:.newlines) == nil else {
            throw LocalError("NHL 播放器配置不可用，请查看原页面或稍后重试。")
        }
        let endpoint = URL(string:"https://edge.api.brightcove.com/playback/v1/accounts/\(account)/videos/\(example.id)")!
        var request = URLRequest(url: endpoint)
        request.setValue("application/json;pk=" + policy, forHTTPHeaderField:"Accept")
        let (data, metadata) = try await session.data(for: request)
        try check(metadata)
        let source = try rendition(data, id:example.id)
        let (temporary, video) = try await session.download(from: source.url)
        defer { try? FileManager.default.removeItem(at:temporary) }
        try check(video)
        guard try temporary.resourceValues(forKeys:[.fileSizeKey]).fileSize == source.size else {
            throw LocalError("示范视频未完整下载，请重新选择。")
        }
        try Task.checkCancellation()
        try FileManager.default.copyItem(at:temporary, to:staging)
    }
}

struct ExampleLibrary: Sendable {
    let root: URL
    static let formats = ["mp4", "mov", "m4v"]
    var folder: URL { root.appendingPathComponent("Examples", isDirectory:true) }

    func directory(create: Bool) throws -> URL {
        let files = FileManager.default
        let resolved = root.resolvingSymlinksInPath().appendingPathComponent("Examples",isDirectory:true)
        guard folder.resolvingSymlinksInPath().path == resolved.path,
              (try? files.destinationOfSymbolicLink(atPath:folder.path)) == nil else {
            throw LocalError("示范目录必须位于当前资料库内。")
        }
        if create { try files.createDirectory(at:folder, withIntermediateDirectories:true) }
        return folder
    }

    func entries() throws -> [URL] {
        let folder = try directory(create:false)
        let files = FileManager.default
        guard files.fileExists(atPath:folder.path) else { return [] }
        return try files.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],
                                              options:.skipsHiddenFiles).filter {
            let info = try? $0.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            return info?.isRegularFile == true && info?.isSymbolicLink == false &&
                Self.formats.contains($0.pathExtension.lowercased())
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func validate(_ url: URL) async throws {
        guard url.isFileURL, (try? url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false
        else { throw LocalError("请使用示范视频文件，不能使用链接。") }
        let asset = AVURLAsset(url:url)
        let (playable, duration, protected) = try await asset.load(.isPlayable, .duration, .hasProtectedContent)
        guard playable, !protected, duration.seconds.isFinite, duration.seconds > 0,
              try await !asset.loadTracks(withMediaType:.video).isEmpty else {
            throw LocalError("示范文件无法播放。请在访达中检查文件，再重试。")
        }
    }

    func cached(_ item: TechniqueExample,
                fetch: (TechniqueExample, URL) async throws -> Void = NHLExampleSource.fetch) async throws -> URL {
        let folder = try directory(create:true)
        let destination = folder.appendingPathComponent(item.filename)
        let files = FileManager.default
        if !files.fileExists(atPath:destination.path) {
            let staging = folder.appendingPathComponent(".sample-\(UUID()).mp4")
            defer { try? files.removeItem(at:staging) }
            try await fetch(item,staging)
            try await Self.validate(staging)
            try Task.checkCancellation()
            do {
                try files.moveItem(at:staging,to:destination)
                return destination
            } catch where files.fileExists(atPath:destination.path) {
                // Another window or cloud sync published this clip first.
            }
        }
        try await Self.validate(destination)
        return destination
    }

    /// This action explicitly adds a demonstration. Ordinary comparison
    /// videos and match originals continue to use external references.
    func importExample(_ source: URL) async throws -> URL {
        guard Self.formats.contains(source.pathExtension.lowercased()) else {
            throw LocalError("请选择 MP4、MOV 或 M4V 示范。")
        }
        try await Self.validate(source)
        let folder = try directory(create:true)
        let files = FileManager.default
        var destination = folder.appendingPathComponent(source.lastPathComponent)
        let reserved = TechniqueExample.list.contains { $0.filename.caseInsensitiveCompare(source.lastPathComponent) == .orderedSame }
        var index = 1
        while files.fileExists(atPath:destination.path) || (reserved && index == 1) {
            if files.fileExists(atPath:destination.path),
               (try? destination.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false,
               files.contentsEqual(atPath:source.path,andPath:destination.path) { return destination }
            try Task.checkCancellation()
            index += 1
            destination = folder.appendingPathComponent(source.deletingPathExtension().lastPathComponent + " (\(index))")
                .appendingPathExtension(source.pathExtension)
        }
        let staging = folder.appendingPathComponent(".sample-\(UUID()).\(source.pathExtension)")
        defer { try? files.removeItem(at:staging) }
        try files.copyItem(at:source,to:staging)
        try Task.checkCancellation()
        try files.moveItem(at:staging,to:destination)
        return destination
    }
}
