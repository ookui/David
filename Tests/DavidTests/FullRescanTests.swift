import Foundation
import Testing
@testable import David

@Suite("当前原片从头识别")
struct FullRescanTests {
    private let movie = MovieSource(url: URL(fileURLWithPath: "/tmp/period-one.mov"), duration: 60, label: "第一节")

    private func hit(_ time: Double, hand: Bool = false) -> PlayerBox {
        PlayerBox(time: time, rect: CGRect(x: 0.45, y: 0.4, width: 0.11, height: 0.2),
                  numberSeen: !hand, selected: hand ? true : nil)
    }

    private func shift(_ start: Double, _ end: Double, _ times: [Double]) -> DetectedShift {
        DetectedShift(start: start, end: end, confidence: 0.86, boxes: times.map { hit($0) })
    }

    @Test func fromZeroAfterEndOfRecordingDoesNotResetResumeProgress() {
        let final = Highlight(sourceID: movie.id, start: 53, end: 60, boxes: [hit(58, hand: true)], status: .kept)
        var game = Match(movies: [movie], clips: [final])
        #expect(SourceScanMode.resume.start(in: game, for: movie) == 60)
        #expect(SourceScanMode.full.start(in: game, for: movie) == 0)
        let (changes, _) = game.applyFullRescan([shift(3, 9, [6]), shift(53, 60, [57])], for: movie, preserving: [])
        #expect(changes.added == 1)
        #expect(game.clips.first == final)
        #expect(game.timeline.first?.boxes == [hit(6)])
        #expect(game.scanStart(for: movie) == 60)
    }

    @Test func onlyUntouchedSuggestionsFromThisSourceAreRebuilt() {
        let another = MovieSource(url: URL(fileURLWithPath: "/tmp/period-two.mov"), duration: 60, label: "第二节")
        let stale = Highlight(sourceID: movie.id, start: 0, end: 4, boxes: [hit(1)], confidence: 0.8)
        let other = Highlight(sourceID: another.id, start: 0, end: 4, boxes: [hit(1)], confidence: 0.7)
        let hand = Highlight(sourceID: movie.id, start: 6, end: 9, boxes: [hit(8, hand: true)], confidence: 0.8)
        let annotated = Highlight(sourceID: movie.id, start: 10, end: 15, boxes: [hit(11)], confidence: 0.8,
                                  moments: [Moment(time: 12, conclusion: "传球")])
        let referenced = Highlight(sourceID: movie.id, start: 17, end: 19, boxes: [hit(18)], confidence: 0.8)
        let saved = Highlight(sourceID: movie.id, start: 20, end: 22, boxes: [hit(21)], confidence: 0.9,
                              analysis: AnalysisMedia(url: movie.url, sourceID: movie.id, start: 20, end: 22, blurred: false))
        let independent = Highlight(sourceID: movie.id, start: 24, end: 31, confidence: 0.8, independentCut: true)
        let protected = [other, hand, annotated, referenced, saved, independent]
        var game = Match(movies: [movie, another], clips: [stale] + protected)
        let (changes, removed) = game.applyFullRescan([], for: movie, preserving: [referenced.id])
        #expect(removed == [stale.id])
        #expect(changes.added == 0)
        #expect(game.clips == protected)
    }

    @Test func noDuplicateOrBridgeAcrossRejectedAndCorrectedIntervals() {
        let rejected = Highlight(sourceID: movie.id, start: 12, end: 19, boxes: [hit(15)], status: .excluded)
        let corrected = Highlight(sourceID: movie.id, start: 25, end: 30, boxes: [hit(27, hand: true)],
                                  status: .kept, favorite: true, modified: true, reviewedThrough: 29)
        var game = Match(movies: [movie], clips: [rejected, corrected])
        let detections = [shift(4, 33, [5, 12, 15, 19, 22, 25, 27, 30, 31]), shift(32, 39, [35])]
        for _ in 0..<2 {
            let (changes, _) = game.applyFullRescan(detections, for: movie, preserving: [])
            #expect(changes.added == 3)
            #expect(game.clips.prefix(2).elementsEqual([rejected, corrected]))
            let pending = game.timeline.filter { $0.status == .pending }
            #expect(pending.map(\.start) == [4, 19, 30])
            #expect(pending.map(\.end) == [12, 25, 39])
            #expect(pending.flatMap(\.boxes).map(\.time) == [5, 22, 31, 35])
            #expect(game.scanStart(for: movie) == 29)
        }
    }

    @MainActor @Test func cancelledRescanLeavesSuggestionsAndReviewIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(fileURL: root.appendingPathComponent("matches.json"))
        let candidate = Highlight(sourceID: movie.id, start: 8, end: 12, boxes: [hit(9)], confidence: 0.76)
        let confirmed = Highlight(sourceID: movie.id, start: 50, end: 60, status: .kept)
        let game = Match(number: "12", movies: [movie], clips: [candidate, confirmed])
        store.archive.matches = [game]
        store.scan(game, movies: [movie], interval: nil, pad: 5, mode: .full)
        let job = try #require(store.job)
        job.cancel()
        await job.value
        #expect(store.archive.matches.first?.clips == game.clips)
        #expect(store.fullScanSources.isEmpty)
    }
}
