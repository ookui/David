import Foundation
import Testing
@testable import David

struct ArchiveTests {
    @Test func persistsAndMergesByMovie() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        let a = MovieSource(url:URL(fileURLWithPath:"/tmp/not-real.mov"),duration:60,label:"第一节")
        let b = MovieSource(url:URL(fileURLWithPath:"/tmp/not-real-2.mov"),duration:60,label:"第二节")
        var g = Match(name:"测试",number:"88",movies:[a,b])
        g.clips = [Highlight(sourceID:b.id,start:2,end:9,status:.kept),Highlight(sourceID:a.id,start:5,end:12,status:.kept),
                   Highlight(sourceID:a.id,start:10,end:17,status:.kept),Highlight(sourceID:a.id,start:18,end:21)]
        g.clips[0].moments = [Moment(time:4,coachReply:"看传球线")]
        g.clips[0].board.actual.arrows = [RinkArrow(time:3,path:[.zero,CGPoint(x:0.2,y:0.6)],pass:true)]
        try Archive(matches:[g]).write(file)
        let copy = try #require(Archive.read(file).matches.first)
        #expect(copy.clips.first?.moments.first?.coachReply == "看传球线")
        #expect(copy.clips[0].board == g.clips[0].board)
        let cuts = copy.reel(copy.kept)
        #expect(cuts.count == 2)
        #expect(cuts[0].url == a.url && cuts[0].start == 5 && cuts[0].end == 17)
        #expect(cuts[1].url == b.url)
        #expect(!copy.samePlayer(as:Match(number:"11")))
    }
    @Test func migratesOnceWithoutMovingSourceVideos() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let old = root.appendingPathComponent("old/matches.json")
        let current = root.appendingPathComponent("David/matches.json")
        let demo = old.deletingLastPathComponent().appendingPathComponent("Demo-\(UUID()).mp4")
        let original = MovieSource(url: root.appendingPathComponent("match.mov"), duration: 16, label: "原片")
        var clip = Highlight(sourceID: original.id, start: 1, end: 5, status: .kept)
        clip.technique.externalPath = demo.path
        clip.technique.referenceID = "local:" + demo.path
        let match = Match(number: "88", movies: [original], clips: [clip])
        let sample = Match(demo: true, movies: [MovieSource(url: demo, duration: 16, label: "演示")])
        try Archive(matches: [match, sample]).write(old)
        let originalData = try Data(contentsOf: old)
        let video = Data([2, 3, 5])
        try video.write(to: demo)
        let migrated = try Archive.read(current, migratingFrom: old)
        let moved = try #require(migrated.matches.last?.movies.first?.url)
        #expect(moved.path == current.deletingLastPathComponent().appendingPathComponent(demo.lastPathComponent).path)
        #expect(try Data(contentsOf: moved) == video)
        #expect(try Data(contentsOf: old) == originalData)
        #expect(try Data(contentsOf: demo) == video)
        let saved = try #require(Archive.read(current).matches.first)
        #expect(saved.movies.first?.url == original.url)
        #expect(saved.clips.first?.id == clip.id)
        #expect(saved.clips.first?.technique.referenceID == "local:" + moved.path)
        #expect(saved.clips.first?.technique.externalPath == moved.path)
        try Archive().write(current)
        #expect(try Archive.read(current, migratingFrom: old).matches.isEmpty)
    }

    @Test func migrationProtectsBothArchivesOnFailure() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let old = root.appendingPathComponent("old/matches.json")
        let current = root.appendingPathComponent("David/matches.json")
        try Archive(version: 99).write(old)
        #expect(throws: LocalError.self) { try Archive.read(current, migratingFrom: old) }
        #expect(!files.fileExists(atPath: current.path))
        try Archive(matches: [Match(number: "88")]).write(old)
        try Archive(version: 99).write(current)
        let bytes = try Data(contentsOf: current)
        #expect(throws: LocalError.self) { try Archive.read(current, migratingFrom: old) }
        #expect(try Data(contentsOf: current) == bytes)
        #expect(try Archive.read(old).matches.first?.number == "88")
    }

    @Test @MainActor func bookmarkBoundariesAndSafeRead() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:file) }
        let movie = MovieSource(url:URL(fileURLWithPath:"/tmp/example.mov"),duration:12,label:"整场")
        let g = Match(name:"演示",number:"88",movies:[movie])
        let store = LibraryStore(fileURL:file)
        store.archive.matches = [g]
        store.choose(g)
        let clip = store.capture(g,movie,at:2)
        #expect(clip.start == 0 && clip.end == 7)
        store.ask(g,clip,time:2)
        #expect(store.prompt?.movie == movie.url)
        #expect(store.prompt?.text.contains("88") == true)
        store.save()
        let reloaded = LibraryStore(fileURL:file)
        #expect(reloaded.clip?.id == clip.id)
        let invalid = Data([0,1,2,3])
        try invalid.write(to:file)
        let broken = LibraryStore(fileURL:file)
        broken.archive.matches.append(g)
        broken.save()
        #expect(broken.readFailure != nil)
        let original = try Data(contentsOf:file)
        #expect(original == invalid)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func fullDemo() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:temp) }
        let game = try await DemoMovie.generate(in:temp) { _ in }
        let movie = try #require(game.movies.first)
        #expect(abs(movie.duration - 16) < 0.1)
        #expect(game.clips.count == 2)
        let images = await DecisionFrames.extract(url:movie.url,from:0,to:3.004)
        #expect(images.count == 3)
        #expect(images.allSatisfy { $0.0 <= 3.004 && !$0.1.isEmpty })
        try await TechniqueTests.checkPlayback(movie:movie.url)
        let output = temp.appendingPathComponent("review.mp4")
        try await VideoExporter.export(game.reel(game.kept), to:output, marked:true)
        let saved = try await MovieSource.load(output,label:"导出")
        #expect(abs(saved.duration-8) < 0.1)
    }
}
