import Foundation
import Testing
@testable import David

@Suite("个人训练示范")
struct ExampleLibraryTests {
    private func temporary() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        return dir
    }

    @Test func onlyProgressivePublicMP4ForRequestedExample() throws {
        let item = try #require(TechniqueExample.list.first)
        let source = "https://video.brightcovecdn.com/content/main.mp4?session=example"
        let records: [[String:Any]] = [
            ["src":"http://video.brightcovecdn.com/file.mp4","container":"MP4","size":20],
            ["src":"https://video.brightcovecdn.com.example.org/file.mp4","container":"MP4","size":20],
            ["src":"https://video.brightcovecdn.com/protected.mp4","container":"MP4","size":20,"key_systems":["fairplay":true]],
            ["src":source,"container":"MP4","size":1024]
        ]
        let data = try JSONSerialization.data(withJSONObject:["account_id":NHLExampleSource.account,
                                                               "id":item.id,"sources":records])
        let choice = try NHLExampleSource.rendition(data,id:item.id)
        #expect(choice.url.absoluteString == source)
        #expect(choice.size == 1024)
        #expect(throws: LocalError.self) { _ = try NHLExampleSource.rendition(data,id:"wrong") }
        #expect(Set(TechniqueExample.list.map(\.filename)).count == 4)
    }

    @Test func neverWriteOutsideLibraryOrListStagingFiles() throws {
        let files = FileManager.default
        let dir = try temporary()
        defer { try? files.removeItem(at:dir) }
        let library = ExampleLibrary(root:dir.appendingPathComponent("David"))
        let folder = try library.directory(create:true)
        for name in ["example.MOV",".unfinished.mp4","notes.txt"] {
            try Data([1]).write(to:folder.appendingPathComponent(name))
        }
        try files.createSymbolicLink(at:folder.appendingPathComponent("link.mov"),withDestinationURL:dir.appendingPathComponent("outside.mov"))
        #expect(try library.entries().map(\.lastPathComponent) == ["example.MOV"])
        let escaped = ExampleLibrary(root:dir)
        try files.createSymbolicLink(at:escaped.folder,withDestinationURL:folder)
        #expect(throws: LocalError.self) { _ = try escaped.directory(create:true) }
    }

    @Test func failedTransferLeavesNoPartialDownload() async throws {
        let dir = try temporary()
        defer { try? FileManager.default.removeItem(at:dir) }
        let library = ExampleLibrary(root:dir)
        let item = try #require(TechniqueExample.list.first)
        do {
            _ = try await library.cached(item) { _,staging in
                try Data([1,2,3]).write(to:staging)
                throw CancellationError()
            }
            Issue.record("没有取消失败的传输")
        } catch is CancellationError {}
        #expect(try FileManager.default.contentsOfDirectory(atPath:library.folder.path).isEmpty)
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func offlineReuseAndUserImport() async throws {
        let files = FileManager.default
        let dir = try temporary()
        defer { try? files.removeItem(at:dir) }
        let movie = dir.appendingPathComponent("manual.mov")
        try await ExportTests().makeMovie(movie,portrait:false)
        let library = ExampleLibrary(root:dir.appendingPathComponent("David"))
        let item = try #require(TechniqueExample.list.first)
        let saved = try await library.cached(item) { _,staging in
            try files.copyItem(at:movie,to:staging)
        }
        let replay = try await library.cached(item) { _,_ in
            Issue.record("本地已有示范，不应联网")
            throw LocalError("unexpected request")
        }
        #expect(saved == replay)
        #expect(saved.lastPathComponent == item.filename)
        #expect(TechniqueExample.label(for:saved).contains(item.name))
        let local = try await library.importExample(movie)
        let again = try await library.importExample(movie)
        #expect(again == local)
        #expect(try library.entries().count == 2)
        #expect(files.fileExists(atPath:movie.path))
        #expect(files.contentsEqual(atPath:local.path,andPath:movie.path))
    }
}
