import Foundation
import Testing
@testable import David

@Suite("按原片续扫和合并")
struct DetectionMergeTests {
    private func movie(_ label: String = "第一节") -> MovieSource {
        MovieSource(url: URL(fileURLWithPath: "/tmp/\(UUID()).mov"), duration: 60, label: label)
    }
    private func point(_ time: Double, selected: Bool = false) -> PlayerBox {
        PlayerBox(time: time, rect: CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.2),
                  confidence: 0.9, numberSeen: !selected, selected: selected ? true : nil)
    }
    private func shift(_ start: Double, _ end: Double, times: [Double]) -> DetectedShift {
        DetectedShift(start: start, end: end, confidence: 0.8, boxes: times.map { point($0) })
    }

    @Test func onlyUntouchedRefereeDetectionsAreDiscardedOnRescan() {
        let a = movie(), b = movie("第二节")
        let referee = point(20)
        func suggestion() -> Highlight {
            Highlight(sourceID: a.id, start: 15, end: 25, boxes: [referee], confidence: 0.68)
        }
        let stale = suggestion(), referenced = suggestion()
        var corrected = suggestion(), kept = suggestion(), annotated = suggestion(), selected = suggestion()
        var otherSource = suggestion(), mixed = suggestion(), starred = suggestion()
        corrected.modified = true
        kept.status = .kept
        annotated.moments = [Moment(time: 21)]
        selected.boxes.append(point(22, selected: true))
        otherSource.sourceID = b.id
        mixed.boxes.append(point(23))
        starred.favorite = true
        var game = Match(number: "12", movies: [a,b], clips: [
            stale, referenced, corrected, kept, annotated, selected, otherSource, mixed, starred
        ])
        #expect(game.discardOfficials([], for: a.id, from: 0, preserving: []).isEmpty)
        #expect(game.discardOfficials([referee], for: a.id, from: 16, preserving: []).isEmpty)
        let rejected = game.discardOfficials([referee], for: a.id, from: 0, preserving: [referenced.id])
        #expect(rejected == [stale.id])
        #expect(game.clips.count == 8)
        #expect(!game.clips.contains { $0.id == stale.id })
    }

    @Test func progressSurvivesReopeningAndFollowsReviewPerMovie() throws {
        let a = movie(), b = movie("第二节")
        let game = Match(number: "88", movies: [a, b], clips: [
            Highlight(sourceID: a.id, start: 32, end: 52, confidence: 0.9),
            Highlight(sourceID: b.id, start: 40, end: 48, status: .unclear),
            Highlight(sourceID: a.id, start: 10, end: 21.5, status: .kept),
            Highlight(sourceID: b.id, start: 1, end: 8, status: .excluded),
            Highlight(sourceID: a.id, start: 2, end: 7, status: .kept)
        ])
        var restored = try JSONDecoder().decode(Match.self, from: JSONEncoder().encode(game))
        #expect(restored.scanStart(for: a) == 21.5)
        #expect(restored.scanStart(for: b) == 8)
        restored.clips[2].status = .pending
        #expect(restored.scanStart(for: a) == 7)
        #expect(restored.scanStart(for: movie()) == 0)
    }

    @Test func continuationPreservesReviewedFramesAndMetadata() throws {
        let m = movie()
        let before = Highlight(sourceID: m.id, start: 4, end: 12, boxes: [point(11.85, selected: true),point(11.94)],
                               status: .kept, favorite: true, moments: [Moment(time: 7, conclusion: "观察队友")],
                               decision: 7, modified: true)
        var game = Match(number: "88", movies: [m], clips: [before])
        let changes = game.applyDetections([shift(11.96, 19, times: [11.97, 12.02, 12.1, 16])],
                                           for: m.id, from: game.scanStart(for: m))
        try #require(game.clips.count == 1)
        let next = game.clips[0]
        #expect(changes.added == 0 && changes.refreshed == 1)
        #expect(changes.changed == [before.id])
        #expect(next.id == before.id && next.start == 4 && next.end == 19)
        #expect(next.moments == before.moments && next.favorite && next.decision == 7)
        #expect(next.modified && next.status == .kept && next.confidence == nil)
        #expect(Array(next.boxes.prefix(2)) == before.boxes)
        #expect(next.boxes.map(\.time) == [11.85, 11.94, 12.02, 12.1, 16])
        #expect(ReviewTrack(boxes: next.boxes).rect(at: 12) != nil)
        #expect(ReviewTrack(boxes: next.boxes).rect(at: 14) == nil)
        #expect(game.scanStart(for: m) == 19)
    }

    @Test func smallOverlapsTouchingCutsAndBridgeCoalesceOnlyWithinOneMovie() throws {
        let a = movie(), b = movie("第二节")
        let left = Highlight(sourceID: a.id, start: 2, end: 7, boxes: [point(5)], confidence: 0.7,
                             status: .kept, moments: [Moment(time: 5)])
        let right = Highlight(sourceID: a.id, start: 13, end: 18, boxes: [point(16)], confidence: 0.7,
                              favorite: true, moments: [Moment(time: 14, conclusion: "传球")])
        let unrelated = Highlight(sourceID: b.id, start: 1, end: 19, confidence: 0.7)
        var game = Match(movies: [a, b], clips: [left, right, unrelated])
        let result = game.applyDetections([
            shift(21.05, 26, times: [22]), shift(7, 13.05, times: [9,12]),
            shift(28, 33, times: [29]), shift(18, 21, times: [20])
        ], for: a.id, from: 7)
        #expect(result.added == 1 && result.refreshed == 1)
        #expect(result.absorbed[right.id] == left.id)
        try #require(game.clips.count == 3)
        let joined = game.clips[0]
        #expect(joined.id == left.id && joined.start == 2 && joined.end == 26)
        #expect(joined.status == .kept && joined.favorite)
        #expect(joined.moments == left.moments + right.moments)
        #expect(joined.boxes.map(\.time) == [5,9,12,16,20,22])
        #expect(game.clips[1].id == unrelated.id && game.clips[1].boxes.isEmpty)
        #expect(game.clips[2].start == 28 && game.clips[2].status == .pending)
    }

    @Test func exclusionsDoNotBecomePositiveAndRepeatedPendingScansAreStable() throws {
        let m = movie()
        let ruledOut = Highlight(sourceID: m.id, start: 5, end: 10, boxes: [point(9)], confidence: 0.8, status: .excluded)
        var g = Match(movies: [m], clips: [ruledOut])
        let windows = [shift(4, 8, times: [6]), shift(8, 15, times: [9,11]), shift(14.9, 20, times: [16])]
        let first = g.applyDetections(windows, for: m.id, from: g.scanStart(for: m))
        #expect(first.added == 1 && first.refreshed == 0)
        let second = g.applyDetections(windows, for: m.id, from: g.scanStart(for: m))
        #expect(second.added == 0)
        try #require(g.clips.count == 2)
        #expect(g.clips[0].status == .excluded && g.clips[0].boxes == ruledOut.boxes)
        #expect(g.clips[1].status == .pending && g.clips[1].start == 10 && g.clips[1].end == 20)
        #expect(g.clips[1].boxes.map(\.time) == [11,16])
    }

    @Test func bridgeKeepsUnreviewedTailAndItsProgressAcrossReopen() throws {
        let m = movie()
        let old = Highlight(sourceID: m.id, start: 0, end: 10, boxes: [point(9.95, selected: true)], status: .kept)
        let pending = Highlight(sourceID: m.id, start: 9, end: 35, boxes: [point(32)], confidence: 0.65)
        var game = Match(movies: [m], clips: [old, pending])
        #expect(game.continuation(for: m, at: 10) == old.boxes.last)
        _ = game.applyDetections([shift(10, 15, times: [10.02, 13])], for: m.id, from: 10)
        let reloaded = try JSONDecoder().decode(Match.self, from: JSONEncoder().encode(game))
        try #require(reloaded.clips.count == 1)
        #expect(reloaded.clips[0].end == 35)
        #expect(reloaded.clips[0].boxes.last?.time == 32)
        #expect(reloaded.scanStart(for: m) == 15)
        #expect(reloaded.continuation(for: m, at: 15) == nil)
        var resumed = reloaded
        _ = resumed.applyDetections([shift(15, 23, times: [16, 19])], for: m.id, from: 15)
        #expect(resumed.scanStart(for: m) == 23)
        #expect(resumed.clips[0].boxes.contains { $0.time == 19 })
    }

    @Test func sparseNewReadingsKeepEarlierPositionsAndCustomCuts() {
        let m = movie()
        let old = Highlight(sourceID: m.id, start: 10, end: 20, boxes: [point(12),point(16),point(18)], confidence: 0.7)
        let cut = Highlight(sourceID: m.id, start: 11, end: 13, favorite: true)
        var game = Match(movies: [m], clips: [old, cut])
        _ = game.applyDetections([shift(12, 20, times: [18.02])], for: m.id)
        #expect(game.clips.count == 2)
        #expect(game.clips.first?.boxes.map(\.time) == [12,16,18.02])
        #expect(game.clips.last?.id == cut.id)
        #expect(game.clips.last?.favorite == true)
    }

    @Test func identifiedSourceSelectionsDoNotCreateDuplicates() throws {
        let m = movie()
        var g = Match(movies: [m])
        let manual = DetectedShift(start: 0, end: 12, confidence: 1, boxes: [point(8, selected: true)])
        let later = DetectedShift(start: 11.8, end: 24, confidence: 1, boxes: [point(14, selected: true)])
        let first = g.applyDetections([manual], for: m.id)
        let second = g.applyDetections([later], for: m.id)
        try #require(g.clips.count == 1)
        #expect(first.changed == second.changed)
        #expect(g.clips[0].modified && g.clips[0].confidence == nil)
        #expect(g.clips[0].end == 24 && g.clips[0].decision == 8)
        #expect(g.clips[0].boxes.map(\.time) == [8,14])
    }

    @Test @MainActor func reviewedToEndSkipsOpeningUnavailableMovie() {
        let m = movie()
        let game = Match(number: "88", movies: [m], clips: [Highlight(sourceID: m.id, start: 54, end: 60, status: .kept)])
        let store = LibraryStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.archive.matches = [game]
        store.scan(game, movies: [m], interval: nil, pad: 5)
        #expect(store.job == nil && store.busy == nil && store.message == nil)
        #expect(store.notice?.contains("片尾") == true)
    }

    @Test func longWindowHasNoFixedCutoffAndOnlyHolesNeedNumberSearch() {
        let jobs = ShiftDetector.spans(in: shift(4, 90, times: [20, 67]))
        #expect(jobs.map(\.end) == [4,67,90])
        #expect(jobs[1].destination?.time == 67)
        let visible = (0...24).map { point(Double($0) / 12) }
        let holes = ShiftDetector.gaps(in: 0...6, positions: visible + [point(4), point(4.08)])
        #expect(holes.count == 2)
        #expect(holes.first?.lowerBound ?? 0 > 2)
        #expect(holes.first?.upperBound ?? 5 < 4)
        #expect(holes.last?.upperBound == 6)
    }
}
