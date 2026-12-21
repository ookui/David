import AVFoundation

/// A clean, player-specific excerpt. All annotations remain editable in the
/// match archive. They use original movie time even on a Mac without the original.
struct AnalysisMedia: Codable, Equatable, Sendable {
    var url: URL
    let sourceID: UUID
    let start: Double
    let end: Double
    let blurred: Bool

    static func folder(for archive: Archive, root: URL) -> URL {
        if let shared = archive.sharedClips, shared.scheme == "david-media",
           let local = try? LibraryMedia.resolve(shared, root: root) { return local }
        return root.appendingPathComponent("Clips", isDirectory: true)
    }

    static func eligible(_ game: Match, _ clip: Highlight) -> Bool {
        guard !game.demo, ShiftDetector.jerseyNumber(game.number) != nil,
              clip.start.isFinite, clip.end.isFinite, clip.start >= 0, clip.length > 0,
              clip.status == .kept || clip.status == .pending else { return false }
        let track = ReviewTrack(boxes: clip.boxes)
        return track.boxes.contains { box in
            box.time >= clip.start && box.time <= clip.end && track.rect(at: box.time) != nil
        }
    }

    func covers(_ clip: Highlight) -> Bool {
        sourceID == clip.sourceID && start >= 0 && end.isFinite &&
        start <= clip.start && end >= clip.end && url.isFileURL &&
        url.pathExtension.lowercased() == "mp4" && FileManager.default.fileExists(atPath: url.path)
    }

    /// Never persist a clock modifier as part of the file location. Only
    /// AVFoundation consumers see it, for the single selected analysis file.
    private static let clockPrefix = "david-start-"
    var playbackURL: URL {
        guard start > 0, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.fragment = Self.clockPrefix + String(start)
        return parts.url ?? url
    }

    static func asset(_ url: URL) async throws -> AVAsset {
        let options = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        guard let fragment = url.fragment, fragment.hasPrefix(clockPrefix),
              let seconds = Double(fragment.dropFirst(clockPrefix.count)), seconds.isFinite, seconds > 0 else {
            return AVURLAsset(url: url, options: options)
        }
        let file = AVURLAsset(url: URL(fileURLWithPath: url.path), options: options)
        let duration = try await file.load(.duration)
        let offset = CMTime(seconds: seconds, preferredTimescale: 60_000)
        let media = AVMutableComposition()
        try await media.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: file, at: offset)
        if let original = try await file.loadTracks(withMediaType: .video).first,
           let picture = try await media.loadTracks(withMediaType: .video).first {
            picture.preferredTransform = try await original.load(.preferredTransform)
        }
        return media
    }

    /// The archive is the identity of an existing excerpt. Never trust a
    /// filename alone or overwrite a previous export, even during a cloud race.
    static func ensure(game: Match, clip: Highlight, folder: URL, blurFaces: Bool,
                       preservingSource: Bool = false,
                       progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> AnalysisMedia {
        try Task.checkCancellation()
        // A deliberate removal also preserves independent and unreviewed
        // clips, even without a detected number. Normal exports stay selective.
        let preserve = preservingSource && !game.demo && clip.status != .excluded
        guard preserve || eligible(game, clip), let item = SavedCut(game: game, clip: clip),
              let source = game.source(clip.sourceID) else { throw LocalError("请先确认片段内的目标球员。") }
        let files = FileManager.default
        let prior = clip.analysis.flatMap { media -> AnalysisMedia? in
            guard media.covers(clip), media.start == clip.start && media.end == clip.end,
                  media.url.resolvingSymlinksInPath() != source.url.resolvingSymlinksInPath(),
                  !blurFaces || media.blurred else { return nil }
            return media
        }
        if let prior, prior.url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path {
            progress(1)
            return prior
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        guard !((try folder.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink ?? false) else {
            throw LocalError("请在资料库中选择真实的片段文件夹。")
        }
        let stamp = String(format: "%.0f-%.0f", clip.start * 1000, clip.end * 1000)
        let name = item.name + "-" + stamp
        let staging = folder.appendingPathComponent(".analysis-\(UUID()).mp4")
        defer { try? files.removeItem(at: staging) }
        if let prior {
            try files.copyItem(at: prior.url.resolvingSymlinksInPath(), to: staging)
        } else {
            guard source.removed != true, files.fileExists(atPath: item.cut.url.path) else {
                throw LocalError("找不到「\(source.label)」。请先在原电脑保存分析片段，或重新关联原片。")
            }
            try await VideoExporter.export([item.cut], to: staging, marked: false,
                                           blurFaces: blurFaces, progress: progress)
        }
        try Task.checkCancellation()
        var path = folder.appendingPathComponent(name + ".mp4")
        if files.fileExists(atPath: path.path) {
            path = folder.appendingPathComponent(name + "-\(UUID()).mp4")
        }
        try files.moveItem(at: staging, to: path)
        progress(1)
        return AnalysisMedia(url: path, sourceID: clip.sourceID, start: clip.start, end: clip.end,
                             blurred: prior?.blurred ?? blurFaces)
    }
}

extension Match {
    /// A view may still hold the pre-removal copy of a clip. Its original
    /// cache could have failed verification and been replaced in the archive.
    func playbackMedia(_ clip: Highlight, movie: MovieSource) -> AnalysisMedia? {
        let media = movie.removed == true ? clips.first(where: { $0.id == clip.id })?.analysis : clip.analysis
        guard let media, media.covers(clip) else { return nil }
        return media
    }

    /// Never substitute excerpts in the source editor. Full-game scanning,
    /// extending beyond a saved interval and relinking require the original.
    func playbackSource(_ clip: Highlight) -> MovieSource? {
        guard var movie = source(clip.sourceID) else { return nil }
        guard !movie.available, let media = playbackMedia(clip, movie: movie) else { return movie }
        movie.url = media.playbackURL
        movie.removed = nil
        movie.label += " · 分析片段"
        movie.duration = media.end
        return movie
    }

    var firstAvailable: Highlight? {
        timeline.first { clip in
            guard clip.status != .excluded, let movie = playbackSource(clip) else { return false }
            return movie.available
        }
    }
}
