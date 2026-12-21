import Foundation
import Testing
@testable import David

@Suite("点选后双向扩展与原片合并")
struct TrackedMergeTests {
    private let movie = MovieSource(url: URL(fileURLWithPath: "/tmp/tracked.mov"), duration: 120, label: "原片")

    private func point(_ time: Double, x: Double = 0.4, hand: Bool = false,
                       number: Bool = false, stop: Bool = false) -> PlayerBox {
        PlayerBox(time: time, rect: CGRect(x: x, y: 0.45, width: 0.03, height: 0.10),
                  numberSeen: number, breakBefore: stop ? true : nil, selected: hand ? true : nil)
    }

    private func piece(_ start: Double, _ end: Double, status: ReviewStatus = .pending) -> Highlight {
        Highlight(sourceID: movie.id, start: start, end: end,
                  boxes: [point((start + end) / 2, hand: true)], status: status, modified: true)
    }

    @Test func cascadingBothWaysKeepsInitiatingIDAndReviewLimits() throws {
        let a = piece(2, 10, status: .unclear), b = piece(9, 14, status: .kept)
        var owner = piece(13, 23, status: .kept)
        owner.reviewedThrough = 22
        let c = piece(22, 26), d = piece(26, 32)
        var game = Match(movies: [movie], clips: [d, b, a, c, owner])
        let changes = game.mergeTracked(into: owner.id, refreshed: 13...23)
        #expect(changes.absorbed.count == 4 && changes.absorbed.values.allSatisfy { $0 == owner.id })
        #expect(changes.changed == [owner.id] && changes.refreshed == 1 && changes.added == 0)
        let restored = try JSONDecoder().decode(Match.self, from: JSONEncoder().encode(game))
        try #require(restored.clips.count == 1)
        let joined = restored.clips[0]
        #expect(joined.id == owner.id && joined.start == 2 && joined.end == 32)
        #expect(joined.status == .kept && joined.reviewedFrom == 9 && joined.reviewedThrough == 22)
        #expect(restored.scanStart(for: movie) == 22)
        #expect(joined.boxes.map(\.time) == [6, 11.5, 18, 24, 29])
        #expect(game.mergeTracked(into: owner.id, refreshed: 2...32).absorbed.isEmpty)
    }

    @Test func bridgeReplacesDriftAndClearsStaleBreakButNotACameraCut() throws {
        var earlier = piece(5, 10.4), owner = piece(10, 15)
        earlier.boxes = [point(9.80), point(9.90), point(10.0, x: 0.8),
                         point(10.05, x: 0.8), point(10.2, hand: true, stop: true),
                         point(10.3, number: true), point(10.39, x: 0.8)]
        owner.boxes = [point(10.0, stop: true), point(10.1), point(10.2), point(10.21, hand: true),
                       point(10.3), point(10.4), point(10.5, stop: true), point(11.2)]
        var game = Match(movies: [movie], clips: [owner, earlier])
        _ = game.mergeTracked(into: owner.id, refreshed: 10...15)
        let boxes = try #require(game.clips.first?.boxes)
        #expect(boxes.map(\.time) == [9.8, 9.9, 10, 10.1, 10.2, 10.21, 10.3, 10.4, 10.5, 11.2])
        #expect(boxes.allSatisfy { $0.rect.minX == 0.4 })
        #expect(boxes.filter { $0.selected == true }.map(\.time) == [10.2,10.21])
        #expect(boxes.filter(\.numberSeen).map(\.time) == [10.3])
        #expect(boxes.filter { $0.breakBefore == true }.map(\.time) == [10.5,11.2])
        let track = ReviewTrack(boxes: boxes)
        #expect(track.rect(at: 9.95) != nil && track.rect(at: 10.15) != nil)
        #expect(track.rect(at: 10.45) == nil && track.rect(at: 10.8) == nil)
    }

    @Test func explicitExtensionPreservesEarlierAnnotationsAndUnrelatedWork() throws {
        var owner = piece(10, 30, status: .kept)
        owner.decision = 20
        owner.technique.leftOffset = 3
        owner.notes = [AnalysisNote(time: 21, module: "战术", model: "", question: "", reply: "看球")]
        owner.ink = [VideoStroke(time: 20, points: [.zero])]
        owner.moments = [Moment(time: 19, conclusion: "接球")]
        owner.analysis = AnalysisMedia(url: movie.url, sourceID: movie.id, start: 10, end: 30, blurred: false)
        var other = piece(5, 21, status: .kept)
        other.favorite = true
        other.moments = [Moment(time: 8, conclusion: "提前转身")] + owner.moments
        other.ink = owner.ink + [VideoStroke(time: 9, points: [.zero])]
        other.notes = owner.notes + [AnalysisNote(time: 8, module: "战术", model: "", question: "",
                                                reply: "观察空位", moment: other.moments.first?.id)]
        other.decision = 7
        other.boxes += [point(11.5), point(16.5)]
        var game = Match(movies: [movie], clips: [owner,other])
        _ = game.mergeTracked(into: owner.id, refreshed: 10...15)
        try #require(game.clips.count == 1)
        let joined = game.clips[0]
        #expect(joined.id == owner.id && joined.decision == 20 && joined.favorite)
        #expect(joined.technique.leftOffset == 8 && joined.analysis == nil)
        #expect(joined.moments.map(\.time) == [7,8,19])
        #expect(joined.notes.count == 2 && joined.notes.last?.moment == joined.moments[1].id)
        #expect(joined.ink == other.ink && joined.boxes.map(\.time) == [13,16.5,20])
        #expect(joined.reviewedFrom == nil && joined.reviewedThrough == nil)
    }

    @Test func unrelatedCutsAndConflictingIdentitiesStayIndependent() {
        let owner = piece(10, 20)
        var cut = piece(8, 16), board = piece(8, 17), training = piece(8, 18)
        var differentMovie = piece(8, 19), collision = piece(10, 20), legacy = piece(10, 21)
        cut.independentCut = true
        legacy.modified = false
        legacy.decision = 16
        board.board.imageEdits = RinkPlay()
        training.technique.notes = "抬头"
        differentMovie.sourceID = UUID()
        collision.boxes[0].rect.origin.x = 0.75
        let veto = piece(9, 18, status: .excluded)
        let review = piece(6, 10, status: .unclear)
        var game = Match(movies: [movie], clips: [cut, board, training, differentMovie, collision, legacy, veto, review])
        #expect(game.trackingNeighbors(of: owner).map(\.id) == [review.id])
        game.clips.append(owner)
        let changes = game.mergeTracked(into: owner.id, refreshed: 10...20)
        #expect(changes.absorbed == [review.id:owner.id])
        #expect(game.clips.last?.status == .pending)
        #expect(game.scanStart(for: movie) == veto.end)
        #expect(game.mergeTracked(into: cut.id, refreshed: 8...16).absorbed.isEmpty)
    }

    @Test func addingTimeWithoutDetectionsKeepsNeighbourTrack() throws {
        var owner = piece(10, 15, status: .kept)
        owner.extendTrackedRange(10...20)
        var adjacent = piece(15.5, 19)
        adjacent.boxes = [point(16), point(16.08), point(16.16)]
        var game = Match(movies: [movie], clips: [owner, adjacent])
        let changes = game.mergeTracked(into: owner.id, refreshed: nil)
        #expect(changes.absorbed[adjacent.id] == owner.id)
        let result = try #require(game.clips.first)
        #expect(result.boxes.map(\.time) == [12.5, 16, 16.08, 16.16])
        #expect(ReviewTrack(boxes: result.boxes).rect(at: 16.04) != nil)
        #expect(game.scanStart(for: movie) == 15)
    }

    @MainActor @Test func sourceSelectionIgnoresStandaloneCutAndObeysRejections() {
        let clip = piece(10,20)
        var cut = piece(12,14)
        cut.independentCut = true
        let left = piece(3,6,status: .excluded)
        let right = piece(24,28,status: .excluded)
        let game = Match(movies:[movie], clips:[clip,cut,left,right])
        let store = LibraryStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        store.choose(game, clip: cut)
        #expect(store.covering(game,movie,at:13)?.id == cut.id)
        #expect(store.covering(game,movie,at:13,forTracking:true)?.id == clip.id)
        #expect(game.trackingBounds(for: movie, clip: clip, time: 13) == 6...24)
        #expect(game.trackingBounds(for: movie, clip: cut, time: 13) == 12...14)
    }

    @Test func turnsRequireTwoCompatibleFramesInBothDirections() {
        for sign in [-1.0, 1.0] {
            var recovery = ShiftDetector.TurnRecovery()
            let a = point(2), b = point(2 + 0.16 * sign, x: 0.42)
            #expect(recovery.observe(a) == nil)
            #expect(recovery.observe(b) == a)
            #expect(recovery.observe(nil) == nil)
            #expect(recovery.observe(a) == nil)
            #expect(recovery.observe(point(b.time, x: 0.75)) == nil)
            #expect(recovery.observe(point(b.time + sign, x: 0.75)) == nil)
        }
    }
}
