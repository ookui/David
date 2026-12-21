import AVFoundation
import SwiftUI

/// Bind the user's approval to a particular file and set of cuts. A path
/// alone can refer to a different recording by the time an export finishes.
struct SourceRemoval: Equatable {
    struct FileStamp: Equatable {
        let device, inode, size: UInt64
        let modified: Date

        init(_ url: URL) throws {
            guard url.isFileURL, url.fragment == nil, url.query == nil,
                  let info = try? FileManager.default.attributesOfItem(atPath: url.path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  let volume = info[.systemNumber] as? NSNumber,
                  let file = info[.systemFileNumber] as? NSNumber,
                  let bytes = info[.size] as? NSNumber, bytes.uint64Value > 0,
                  let date = info[.modificationDate] as? Date else {
                throw LocalError("录像不存在、为空或是链接。请检查文件。\n\(url.path)")
            }
            device = volume.uint64Value
            inode = file.uint64Value
            size = bytes.uint64Value
            modified = date
        }
    }

    let gameID: UUID
    let movieID: UUID
    let url: URL
    let duration: Double
    let source: FileStamp
    var clips: [Highlight]
    let excluded: Int

    init(_ archive: Archive, gameID: UUID, movieID: UUID) throws {
        guard let game = archive.matches.first(where: { $0.id == gameID }), !game.demo,
              let movie = game.source(movieID), movie.removed != true, movie.duration.isFinite, movie.duration > 0 else {
            throw LocalError("找不到这段比赛原片。")
        }
        let stamp = try FileStamp(movie.url)
        func referencesSource(_ url: URL) -> Bool {
            let resolved = url.resolvingSymlinksInPath()
            if resolved.standardizedFileURL.path == movie.url.resolvingSymlinksInPath().standardizedFileURL.path { return true }
            guard let other = try? FileStamp(resolved) else { return false }
            return other.device == stamp.device && other.inode == stamp.inode
        }
        guard archive.matches.flatMap(\.movies).filter({ $0.removed != true && referencesSource($0.url) }).count == 1 else {
            throw LocalError("资料库中还有其他录像记录使用这份原片。请先检查重复导入或其他比赛的引用。")
        }
        for item in archive.matches.flatMap(\.clips) {
            if let media = item.analysis, referencesSource(media.url) {
                throw LocalError("原片也被用作分析片段，已停止移除。")
            }
            if let path = item.technique.externalPath, referencesSource(URL(fileURLWithPath: path)) {
                throw LocalError("技术对照仍在使用这份原片，请先更换对照录像。")
            }
        }
        let all = game.clips.filter { $0.sourceID == movieID }
        let wanted = all.filter { $0.status != .excluded }
        guard !wanted.isEmpty else { throw LocalError("请先选出要保留的片段。") }
        guard Set(all.map(\.id)).count == all.count, wanted.allSatisfy({
            $0.start >= 0 && $0.end > $0.start && $0.end <= movie.duration + 0.001
        }) else { throw LocalError("片段重复或超出原片范围，已停止移除。") }
        self.gameID = gameID
        self.movieID = movieID
        url = movie.url
        duration = movie.duration
        source = stamp
        clips = wanted
        excluded = all.count - wanted.count
    }

    var explanation: String {
        let pending = clips.filter { $0.status != .kept || $0.reviewedFrom != nil || $0.reviewedThrough != nil }.count
        let size = ByteCountFormatter.string(fromByteCount: Int64(source.size), countStyle: .file)
        var summary = "保留 \(clips.count) 段视频、追踪和笔记。"
        if pending > 0 { summary += "其中 \(pending) 段尚未完全核验，也会保存。" }
        if excluded > 0 { summary += "标为“非本人”的 \(excluded) 段不会补存。" }
        return "\(url.path)（\(size)）\n\n\(summary)\n\n保存和校验成功后才会将原片移到废纸篓。之后只能查看已保存的片段，重新识别和向外延长需要恢复原片。清倒废纸篓后释放空间。"
    }

    /// Verify the video stream and decode actual frames. File existence,
    /// a long audio stream or matching index metadata alone is insufficient.
    static func verify(_ url: URL, duration: Double) async throws -> FileStamp {
        let stamp = try FileStamp(url)
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard try await asset.load(.isPlayable),
              let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LocalError("无法播放视频，已保留原片。\n\(url.path)")
        }
        let (span, fps) = try await track.load(.timeRange, .nominalFrameRate)
        let tolerance = min(0.12, max(0.04, 1.5 / max(1, Double(fps))))
        guard span.duration.seconds > 0, abs(span.start.seconds) <= tolerance,
              abs(span.end.seconds - duration) <= tolerance else {
            throw LocalError("录像时长与片段记录不一致，已保留原片。\n\(url.path)")
        }
        let frames = AVAssetImageGenerator(asset: asset)
        frames.maximumSize = CGSize(width: 320, height: 320)
        let padding = min(tolerance, span.duration.seconds / 4)
        frames.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: 60_000)
        frames.requestedTimeToleranceAfter = frames.requestedTimeToleranceBefore
        for delta in [padding, span.duration.seconds / 2, span.duration.seconds - padding] {
            try Task.checkCancellation()
            let t = CMTime(seconds: span.start.seconds + delta, preferredTimescale: 60_000)
            _ = try await frames.image(at: t)
        }
        return stamp
    }
}

extension LibraryStore {
    /// Injection keeps tests on temporary files. The production action below
    /// only uses the system Trash and has no permanent-delete fallback.
    func preserveClips(_ plan: SourceRemoval, progress: @escaping Progress, trash: (URL) throws -> Void) async throws {
        let changed = LocalError("录像或资料库已更改，已保留原片。请检查后再试。")
        let root = libraryFolder, folder = analysisFolder, blur = preferences.blurFaces
        guard readFailure == nil, !LibraryMedia.portable(folder, root: root).isFileURL,
              try SourceRemoval(archive, gameID: plan.gameID, movieID: plan.movieID) == plan,
              let game = archive.matches.first(where: { $0.id == plan.gameID }) else { throw changed }
        try saveChanges()
        guard try await SourceRemoval.verify(plan.url, duration: plan.duration) == plan.source else { throw changed }
        var expected = plan
        var checked = [URL: SourceRemoval.FileStamp]()
        for (i, clip) in plan.clips.enumerated() {
            try Task.checkCancellation()
            var cut = clip
            let report: Progress = { fraction in progress((Double(i) + fraction) / Double(plan.clips.count)) }
            // A broken, incomplete or external copy is regenerated in the
            // library without overwriting the old file.
            if let media = clip.analysis, media.covers(clip), !blur || media.blurred,
               !LibraryMedia.portable(media.url, root: root).isFileURL,
               let stamp = try? await SourceRemoval.verify(media.url, duration: media.end - media.start) {
                checked[media.url] = stamp
            } else {
                try Task.checkCancellation()
                cut.analysis = nil
                let media = try await AnalysisMedia.ensure(game: game, clip: cut, folder: folder,
                    blurFaces: blur || clip.analysis?.blurred == true, preservingSource: true, progress: report)
                checked[media.url] = try await SourceRemoval.verify(media.url, duration: media.end - media.start)
                try Task.checkCancellation()
                guard libraryFolder == root, archive.matches.first(where: { $0.id == game.id })?
                    .clips.first(where: { $0.id == clip.id }) == clip else { throw changed }
                update(game.id) { live in
                    guard let j = live.clips.firstIndex(where: { $0.id == clip.id }) else { return }
                    live.clips[j].analysis = media
                }
                expected.clips[i].analysis = media
                try saveChanges()
            }
            report(1)
        }
        try Task.checkCancellation()
        try saveChanges()
        guard libraryFolder == root, readFailure == nil, preferences.blurFaces == blur,
              try SourceRemoval(archive, gameID: plan.gameID, movieID: plan.movieID) == expected,
              try SourceRemoval(Archive.read(file), gameID: plan.gameID, movieID: plan.movieID) == expected
        else { throw changed }
        for (url, stamp) in checked {
            guard try SourceRemoval.FileStamp(url) == stamp else { throw changed }
        }
        try Task.checkCancellation()
        guard !hasQueuedSelection else {
            throw LocalError("刚收到新的点选，已保留原片。请等追踪完成后重试。")
        }
        try trash(plan.url)
        update(plan.gameID) { game in
            guard let i = game.movies.firstIndex(where: { $0.id == plan.movieID }) else { return }
            game.movies[i].removed = true
        }
        // All excerpt links have already been committed before trashing.
        // Remember the deliberate removal even if another file later appears.
        save()
        for cut in plan.clips { undoBoxes[cut.id] = nil }
        if let game = current, game.id == plan.gameID, let cut = game.clips.first(where: { $0.id == plan.clips[0].id }) {
            open(game, cut, .review)
        }
        notice = "原片已移到废纸篓，已保留 \(plan.clips.count) 段视频和追踪记录。"
    }
}

struct RemoveSourceButton: View {
    @EnvironmentObject private var store: LibraryStore
    let game: Match
    let movie: MovieSource
    @UIState private var plan: SourceRemoval?

    var body: some View {
        if !game.demo {
            Button(role: .destructive) {
                do { plan = try SourceRemoval(store.archive, gameID: game.id, movieID: movie.id) }
                catch { store.message = error.localizedDescription }
            } label: { Label("移除原片…", systemImage: "trash") }
            .disabled(store.busy != nil || store.readFailure != nil)
            .help("保存并检查分析视频，再将当前原片移到废纸篓。")
            .alert("将原片移到废纸篓？", isPresented: Binding(get: { plan != nil },
                set: { if !$0 { plan = nil } }), presenting: plan) { approved in
                Button("取消", role: .cancel) {}
                Button("保存片段并移到废纸篓", role: .destructive) {
                    store.run("保存并校验片段，完成后移除原片") { progress in
                        try await store.preserveClips(approved, progress: progress) { url in
                            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                        }
                    }
                }
            } message: { approved in Text(approved.explanation) }
        }
    }
}
