import AVFoundation
import Foundation
import Testing
@testable import David

@Suite("移除原片前保留分析视频")
struct SourceRemovalTests {
    private let files = FileManager.default

    private func directory() throws -> URL {
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func rejectMissingSharedSourcesAndReferencesToTheSameFile() throws {
        let root = try directory()
        defer { try? files.removeItem(at: root) }
        let movie = MovieSource(url: root.appendingPathComponent("video.mp4"), duration: 100, label: "整场")
        let clip = Highlight(sourceID: movie.id, start: 2, end: 4, status: .kept)
        var game = Match(movies: [movie], clips: [clip])
        func request(_ games: [Match]) throws -> SourceRemoval {
            try SourceRemoval(Archive(matches: games), gameID: game.id, movieID: movie.id)
        }
        #expect(throws: LocalError.self) { try request([game]) }
        try Data([1,2,3]).write(to: movie.url)
        let other = MovieSource(url: root.appendingPathComponent("alias.mp4"), duration: 100, label: "共享录像")
        try files.linkItem(at: movie.url, to: other.url)
        #expect(throws: LocalError.self) { try request([game, Match(movies: [other])]) }
        let plan = try request([game])
        #expect(plan.clips == [clip])
        game.clips[0].technique.externalPath = movie.url.path
        #expect(throws: LocalError.self) { try request([game]) }
        game.clips[0].technique.externalPath = nil
        game.clips[0].analysis = AnalysisMedia(url: other.url, sourceID: movie.id, start: 2, end: 4, blurred: false)
        #expect(throws: LocalError.self) { try request([game]) }
        game.clips[0].analysis = nil
        game.clips[0].status = .excluded
        #expect(throws: LocalError.self) { try request([game]) }
        game.clips = []
        #expect(throws: LocalError.self) { try request([game]) }
    }

    @MainActor @Test func changedSelectionOrFileCannotReuseEarlierConfirmation() async throws {
        let root = try directory()
        defer { try? files.removeItem(at: root) }
        let movie = MovieSource(url: root.appendingPathComponent("original.mp4"), duration: 100, label: "整场")
        try Data([1,2,3]).write(to: movie.url)
        let clip = Highlight(sourceID: movie.id, start: 2, end: 4, status: .kept)
        let game = Match(movies: [movie], clips: [clip])
        let store = LibraryStore(fileURL: root.appendingPathComponent("matches.json"))
        store.archive.matches = [game]
        let plan = try SourceRemoval(store.archive, gameID: game.id, movieID: movie.id)
        for changeFile in [false, true] {
            store.archive.matches[0].clips[0].end = changeFile ? 4 : 6
            if changeFile { try Data([4,5,6,7]).write(to: movie.url, options: .atomic) }
            do {
                try await store.preserveClips(plan, progress: { _ in }) { _ in Issue.record("不应移动已变化的原片") }
                Issue.record("变更后应当停止")
            } catch is LocalError {}
            #expect(files.fileExists(atPath: movie.url.path))
        }
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func checkedCopiesSurviveReopeningWithoutOriginal() async throws {
        let root = try directory()
        defer { try? files.removeItem(at: root) }
        let url = root.appendingPathComponent("original.mov")
        try await ExportTests().makeMovie(url, portrait: false)
        let movie = try await MovieSource.load(url, label: "整场")
        let store = LibraryStore(fileURL: root.appendingPathComponent("library/matches.json"))
        try files.createDirectory(at: store.analysisFolder, withIntermediateDirectories: true)
        let bad = store.analysisFolder.appendingPathComponent("incomplete.mp4")
        try Data([1,2,3]).write(to: bad)
        let prior = AnalysisMedia(url: bad, sourceID: movie.id, start: 0, end: 0.5, blurred: false)
        let box = PlayerBox(time: 0.2, rect: CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.2), selected: true)
        let kept = Highlight(sourceID: movie.id, start: 0, end: 0.5, boxes: [box], status: .kept, analysis: prior)
        let cut = Highlight(sourceID: movie.id, start: 0.3, end: 0.8, independentCut: true)
        let rejected = Highlight(sourceID: movie.id, start: 0.8, end: 0.95, status: .excluded)
        let game = Match(number: "12", movies: [movie], clips: [kept, cut, rejected])
        store.archive.matches = [game]
        store.choose(game, clip: kept)
        let plan = try SourceRemoval(store.archive, gameID: game.id, movieID: movie.id)
        #expect(plan.clips.count == 2 && plan.excluded == 1)
        try await store.preserveClips(plan, progress: { _ in }) { source in
            let disk = try #require(Archive.read(store.file).matches.first)
            for c in disk.clips.prefix(2) {
                let media = try #require(c.analysis)
                #expect(media.url != bad && media.covers(c))
            }
            // Keep even this generated fixture in a temporary directory.
            try files.moveItem(at: source, to: root.appendingPathComponent("simulatedTrash.mov"))
        }
        let reopened = try Archive.read(store.file)
        let saved = try #require(reopened.matches.first)
        #expect(saved.clips.first?.boxes == [box])
        #expect(saved.clips.last?.analysis == nil)
        #expect(try Data(contentsOf: bad) == Data([1,2,3]))
        #expect(saved.movies.first?.removed == true)
        // A new recording with the same name must not hijack playback.
        try Data([7,8,9]).write(to: url)
        #expect(saved.playbackSource(kept)?.url == saved.clips[0].analysis?.playbackURL)
        #expect(saved.playbackSource(rejected)?.available == false)
        #expect(saved.reel([rejected]).isEmpty)
        #expect(saved.playbackSource(saved.clips[0])?.url == saved.clips[0].analysis?.playbackURL)
        #expect(saved.reel([saved.clips[0]]).first?.url == saved.clips[0].analysis?.url)
        #expect(throws: LocalError.self) { try SourceRemoval(reopened, gameID: saved.id, movieID: movie.id) }
        let backup = root.appendingPathComponent("backup", isDirectory: true)
        try await LibraryMedia.duplicate(reopened, from: store.libraryFolder, to: backup) { _ in }
        let copied = try #require(Archive.read(backup.appendingPathComponent("matches.json")).matches.first)
        #expect(copied.clips[1].independentCut == true)
        for c in copied.clips.prefix(2) {
            let source = try #require(copied.playbackSource(c))
            let media = try #require(c.analysis)
            #expect(LibraryMedia.portable(media.url, root: backup).scheme == "david-media")
            #expect(saved.clips.allSatisfy { $0.analysis?.url != media.url })
            #expect(source.url != url && files.fileExists(atPath: source.url.path))
            let asset = try await AnalysisMedia.asset(source.url)
            let duration = try await asset.load(.duration).seconds
            #expect(abs(duration - c.end) < 0.08)
        }
    }
}
