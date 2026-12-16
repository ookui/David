import Foundation
import AVFoundation
import Testing
@testable import David

@Suite("资料库与片段存储")
struct StorageTests {
    private let files = FileManager.default
    private func temporaryRoot() throws -> URL {
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func movingLibraryResolvesItsOwnMediaAndLeavesExternalReferences() throws {
        let root = try temporaryRoot()
        defer { try? files.removeItem(at: root) }
        let first = root.appendingPathComponent("Mac A", isDirectory: true)
        let second = root.appendingPathComponent("Mac B", isDirectory: true)
        try files.createDirectory(at: first, withIntermediateDirectories: true)
        let name = "录像 #88% 冰球.mov"
        let video = first.appendingPathComponent(name)
        try Data([1, 2, 3]).write(to: video)
        let source = MovieSource(url: video, duration: 10, label: "原片")
        let external = MovieSource(url: root.appendingPathComponent("external.mov"), duration: 10, label: "本机")
        var clip = Highlight(sourceID: source.id, start: 2, end: 5)
        clip.technique.externalPath = video.path
        clip.technique.referenceID = "local:" + video.path
        let game = Match(number: "88", movies: [source, external], clips: [clip])
        let file = first.appendingPathComponent("matches.json")
        try Archive(matches: [game]).write(file)
        let bytes = try Data(contentsOf: file)
        let onDisk = try JSONDecoder().decode(Archive.self, from: bytes)
        #expect(onDisk.matches.first?.movies.first?.url.scheme == "david-media")
        try files.moveItem(at: first, to: second)
        let loaded = try #require(Archive.read(second.appendingPathComponent("matches.json")).matches.first)
        let moved = second.appendingPathComponent(name)
        #expect(loaded.movies.first?.url == moved)
        #expect(loaded.movies.last?.url == external.url)
        #expect(loaded.clips.first?.technique.externalPath == moved.path)
        #expect(loaded.clips.first?.technique.referenceID == "local:" + moved.path)
    }

    @MainActor @Test func customSubdirectoryTravelsWithTheLibrary() throws {
        let root = try temporaryRoot()
        defer { try? files.removeItem(at:root) }
        let first = root.appendingPathComponent("A",isDirectory:true)
        let second = root.appendingPathComponent("B",isDirectory:true)
        let inside = first.appendingPathComponent("88 号/训练片段",isDirectory:true)
        try files.createDirectory(at:inside,withIntermediateDirectories:true)
        let local = LibraryStore(fileURL:first.appendingPathComponent("matches.json"))
        local.selectOutput(inside)
        #expect(local.preferences.output == nil)
        #expect(local.outputFolder.path == inside.path)
        try files.moveItem(at:first,to:second)
        let remote = LibraryStore(fileURL:second.appendingPathComponent("matches.json"))
        #expect(remote.outputFolder.path == second.appendingPathComponent("88 号/训练片段").path)
        remote.selectOutput(root)
        #expect(remote.outputFolder == root)
        remote.resetOutput()
        #expect(remote.outputFolder.path == second.appendingPathComponent("88 号/训练片段").path)
        remote.resetOutput()
        #expect(remote.outputFolder.lastPathComponent == "Clips")
    }

    @Test func invalidRelativeMediaCannotEscapeLibrary() throws {
        let root = try temporaryRoot()
        defer { try? files.removeItem(at: root) }
        let url = try #require(URL(string: "david-media:/%2e%2e/unsafe.mov"))
        #expect(throws: LocalError.self) { try LibraryMedia.resolve(url, root: root) }
    }

    @Test func duplicateLeavesOriginalsAndCopiesOnlyExamples() async throws {
        let root = try temporaryRoot()
        defer { try? files.removeItem(at: root) }
        let cloud = root.appendingPathComponent("Cloud", isDirectory: true)
        let url = root.appendingPathComponent("origin.mov")
        let contents = Data([1,2,3])
        try contents.write(to: url)
        let source = MovieSource(url: url, duration: 10, label: "原片")
        var clip = Highlight(sourceID: source.id, start: 2, end: 5)
        clip.technique.externalPath = url.path
        clip.technique.referenceID = "local:" + url.path
        let examples = root.appendingPathComponent("Examples",isDirectory:true)
        try files.createDirectory(at:examples, withIntermediateDirectories:true)
        let training = examples.appendingPathComponent("示范.mov")
        try Data([7,8,9]).write(to:training)
        try Data([9,9,9]).write(to:examples.appendingPathComponent("额外.MP4"))
        try Data([1]).write(to:examples.appendingPathComponent("note.txt"))
        var choice = Highlight(sourceID: source.id, start: 6, end: 9)
        choice.technique.externalPath = training.path
        choice.technique.referenceID = "local:" + training.path
        let original = Archive(matches: [Match(movies: [source], clips: [clip, choice])])
        try await LibraryMedia.duplicate(original, from:root, to: cloud) { _ in }
        let file = cloud.appendingPathComponent("matches.json")
        let loaded = try #require(Archive.read(file).matches.first)
        #expect(loaded.movies.first?.url == url)
        #expect(try Data(contentsOf: url) == contents)
        #expect(loaded.clips.first?.technique.externalPath == url.path)
        #expect(!files.fileExists(atPath:cloud.appendingPathComponent("Originals").path))
        #expect(!files.fileExists(atPath:cloud.appendingPathComponent("Clips").path))
        let moved = cloud.appendingPathComponent("Examples/示范.mov")
        #expect(try Data(contentsOf:moved) == Data([7,8,9]))
        #expect(loaded.clips.last?.technique.referenceID == "local:" + moved.path)
        #expect(try files.contentsOfDirectory(atPath:cloud.appendingPathComponent("Examples").path).count == 2)
        let saved = try Data(contentsOf: file)
        do {
            try await LibraryMedia.duplicate(Archive(), to: cloud) { _ in }
            Issue.record("不应覆盖已有资料库")
        } catch is LocalError {}
        #expect(try Data(contentsOf: file) == saved)
    }

    @MainActor @Test func oldPreferenceCannotCopyOriginalsOnImport() throws {
        let root = try temporaryRoot()
        defer { try? files.removeItem(at:root) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(DavidPreferences())) as? [String:Any])
        json["copyOriginals"] = true
        json["padding"] = 8
        defaults.set(try JSONSerialization.data(withJSONObject:json),forKey:DavidPreferences.defaultsKey)
        let folder = root.appendingPathComponent("Cloud",isDirectory:true)
        let file = folder.appendingPathComponent("matches.json")
        let store = LibraryStore(fileURL:file,defaults:defaults)
        let source = MovieSource(url:root.appendingPathComponent("game.mov"),duration:8,label:"比赛")
        try Data([1,2,3]).write(to:source.url)
        let game = Match(number:"88")
        store.add(MatchDraft(value:game,urls:[source.url]),movies:[source])
        #expect(store.preferences.padding == 8)
        #expect(try Archive.read(file).matches.first?.movies.first?.url == source.url)
        #expect(try files.contentsOfDirectory(atPath:folder.path) == ["matches.json"])
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func confirmedClipTravelsWithoutOriginalAndKeepsOriginalClock() async throws {
        let root = try temporaryRoot()
        defer { try? files.removeItem(at:root) }
        let original = root.appendingPathComponent("source.mov")
        try await ExportTests().makeMovie(original,portrait:true,sound:true)
        let movie = try await MovieSource.load(original,label:"原片")
        let point = PlayerBox(time:0.51,rect:CGRect(x:0.22,y:0.34,width:0.15,height:0.4),numberSeen:true)
        let clip = Highlight(sourceID:movie.id,start:0.3,end:0.8,boxes:[point])
        let game = Match(name:"测试",number:"88",movies:[movie],clips:[clip])
        let library = root.appendingPathComponent("A",isDirectory:true)
        let store = LibraryStore(fileURL:library.appendingPathComponent("matches.json"))
        store.archive.matches = [game]
        store.choose(game)
        store.edit(game.id,clip.id) { $0.status = .kept }
        await store.job?.value
        #expect(store.message == nil)
        let saved = try #require(store.clip?.analysis)
        #expect(saved.url.deletingLastPathComponent().lastPathComponent == "Clips")
        let compressed = try await MovieSource.load(saved.url,label:"短片")
        #expect(abs(compressed.duration - 0.5) < 0.06)
        store.saveConfirmed()
        await store.job?.value
        #expect(try files.contentsOfDirectory(atPath:store.analysisFolder.path).count == 1)
        let cloud = root.appendingPathComponent("B",isDirectory:true)
        try await LibraryMedia.duplicate(store.archive,from:library,to:cloud) { _ in }
        try files.moveItem(at:original,to:root.appendingPathComponent("unmounted.mov"))
        let remote = LibraryStore(fileURL:cloud.appendingPathComponent("matches.json"))
        let remoteGame = try #require(remote.current)
        let remoteClip = try #require(remote.clip)
        let playback = try #require(remoteGame.playbackSource(remoteClip))
        #expect(playback.url.path.hasPrefix(cloud.path))
        #expect(remote.source?.url == original)
        let frames = await DecisionFrames.extract(url:playback.url,from:0.3,to:0.51)
        #expect(frames.count == 1)
        #expect((frames.first?.0 ?? 0) >= 0.3)
        let comparison = try #require(remoteGame.comparisonClips().first)
        let lane = try await TechniqueLane(clip:comparison,offset:0,manual:nil)
        #expect(lane.start == 0.3)
        #expect(lane.aspect < 1)
        let reel = try #require(remoteGame.reel([remoteClip]).first)
        #expect(reel.start == 0 && abs(reel.end - 0.5) < 0.001)
        #expect(abs((reel.boxes.first?.time ?? -1) - 0.21) < 0.001)
        let deck = ReviewPlayback()
        defer { deck.close() }
        deck.open(ReviewMedia(url:playback.url,start:0.3,end:0.8),at:0.51,marker:PlayerMarker(boxes:remoteClip.boxes,number:"88"))
        for _ in 0..<125 where deck.problem == nil && (!deck.available || abs(deck.player.currentTime().seconds-0.51) > 0.04) {
            try await Task.sleep(nanoseconds:20_000_000)
        }
        #expect(deck.problem == nil)
        #expect(deck.available)
        #expect(abs(deck.player.currentTime().seconds - 0.51) < 0.04)
    }

    @MainActor @Test func preferencesStayLocalAndUnavailableCloudDoesNotOverwrite() throws {
        let root = try temporaryRoot()
        defer { try? files.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let local = root.appendingPathComponent("local.json")
        let cloud = root.appendingPathComponent("网盘", isDirectory: true)
        let file = cloud.appendingPathComponent("matches.json")
        let store = LibraryStore(fileURL: local, defaults: defaults)
        #expect(!store.preferences.autoExport)
        store.archive.matches = [Match(number: "88")]
        try Archive(matches: [Match(number: "66")]).write(file)
        try store.openLibrary(cloud)
        #expect(try Archive.read(local).matches.first?.number == "88")
        #expect(store.current?.number == "66")
        #expect(store.outputFolder == cloud.appendingPathComponent("Clips", isDirectory: true))
        store.preferences.output = root
        store.preferences.autoExport = true
        let reopened = LibraryStore(defaults: defaults)
        #expect(reopened.current?.number == "66")
        #expect(reopened.outputFolder == root)
        #expect(reopened.preferences.autoExport)
        reopened.archive.matches[0].number = "77"
        reopened.save()
        #expect(try Archive.read(file).matches.first?.number == "77")
        store.archive.matches[0].number = "22"
        store.save()
        #expect(store.message != nil)
        #expect(try Archive.read(file).matches.first?.number == "77")
        try files.removeItem(at: file)
        let offline = LibraryStore(defaults: defaults)
        #expect(offline.readFailure != nil)
        offline.save()
        #expect(!files.fileExists(atPath: file.path))
    }

    @MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func automaticExportsUseChosenFolderAndProtectEarlierFiles() async throws {
        let root = try temporaryRoot()
        defer { try? files.removeItem(at: root) }
        let original = root.appendingPathComponent("recording.mov")
        try await ExportTests().makeMovie(original, portrait: false)
        let source = try await MovieSource.load(original, label: "原片")
        let game = Match(name: "冰球/第一场", number: "88", movies: [source])
        let library = root.appendingPathComponent("Library",isDirectory:true)
        let store = LibraryStore(fileURL: library.appendingPathComponent("matches.json"))
        store.archive.matches = [game]
        store.choose(game)
        let output = root.appendingPathComponent("我的片段", isDirectory: true)
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        store.selectOutput(output)
        store.preferences.autoExport = true
        _ = store.capture(game, source, at: 0.3, bounds: 0.1...0.6)
        await store.job?.value
        #expect(try files.contentsOfDirectory(atPath:output.path).isEmpty)
        #expect(!files.fileExists(atPath:store.analysisFolder.path))
        var tracked = game
        let mark = PlayerBox(time:0.3,rect:CGRect(x:0.22,y:0.34,width:0.15,height:0.4),numberSeen:true)
        tracked.clips = [Highlight(sourceID:source.id,start:0,end:0.7,boxes:[mark])]
        store.archive.matches = [tracked]
        store.choose(tracked)
        let clip = store.capture(tracked, source, at: 0.3, bounds: 0.1...0.6)
        await store.job?.value
        #expect(store.message == nil)
        let item = try #require(SavedCut(game: game, clip: clip))
        let url = output.appendingPathComponent(item.name + ".mp4")
        let first = try Data(contentsOf: url)
        let exported = try await MovieSource.load(url, label: "导出")
        #expect(abs(exported.duration - 0.5) < 0.08)
        try await SavedCut.write([item], to: output, create: false, marked: false, blur: false) { _ in }
        #expect(try Data(contentsOf: url) == first)
        #expect(files.fileExists(atPath: output.appendingPathComponent(item.name + "-2.mp4").path))
    }
}
