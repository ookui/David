import Foundation
import Testing
@testable import David

@Suite("同一回合的手工选点与自动合并")
struct ShiftFusionTests {
    private let movie = MovieSource(url: URL(fileURLWithPath: "/tmp/fusion.mov"), duration: 1200, label: "原片")

    private func point(_ time: Double, selected: Bool = false) -> PlayerBox {
        PlayerBox(time: time, rect: CGRect(x: 0.4, y: 0.4, width: 0.08, height: 0.2),
                  selected: selected ? true : nil)
    }

    private func confirmed(_ time: Double) -> Highlight {
        Highlight(sourceID: movie.id, start: time - 12, end: time + 12,
                  boxes: [point(time, selected: true)], status: .kept, decision: time, modified: true)
    }

    @Test func independentSightingsAreRequiredToCloseAnUnseenGap() {
        let a = point(11), b = point(13), c = point(18), d = point(19)
        let replay = ShiftDetector.supported([a,b,c,d], numbers: [], recovery: true)
        #expect(ShiftDetector.bridgeSupported(from: 10, to: 22, by: replay))
        #expect(!ShiftDetector.bridgeSupported(from: 10, to: 22, by: [a]))
        #expect(!ShiftDetector.bridgeSupported(from: 10, to: 22, by: [point(8),point(24)]))
        #expect(!ShiftDetector.bridgeSupported(from: 10, to: 22, by: [point(10),point(22)]))
        var read = point(15)
        read.numberSeen = true
        #expect(ShiftDetector.bridgeSupported(from: 10, to: 22, by: [read]))
        #expect(ShiftDetector.supported([a,b], numbers: [], recovery: false).isEmpty)
        #expect(ShiftDetector.supported([a,b], numbers: [read], recovery: false) == [a,b,read])
        var jump = b
        jump.rect.origin.x = 0.90
        #expect(ShiftDetector.supported([a,jump], numbers: [], recovery: true).isEmpty)
    }

    @Test func anOccludedPositionMaySupportTimingButNeverCreatesAMarker() {
        let unique = [point(7),point(10),point(27)]
        let motion = ShiftDetector.supported(unique, numbers: [], recovery: true)
        #expect(motion.map(\.time) == [7,10])
        let presence = [7.0,10,16,27,30]
        #expect(ShiftDetector.bridgeSupported(from: 10, to: 22, by: motion,
                                              presence: presence, distinct: unique.map(\.time)))
        #expect(!ShiftDetector.bridgeSupported(from: 10, to: 22, by: motion,
                                               presence: [7,10,27,30], distinct: unique.map(\.time)))
        #expect(!ShiftDetector.bridgeSupported(from: 10, to: 22, by: motion,
                                               presence: [7,10,16,27], distinct: unique.map(\.time)))
        #expect(!ShiftDetector.bridgeSupported(from: 10, to: 22, by: [],
                                               presence: presence, distinct: unique.map(\.time)))
    }

    @Test @MainActor func confirmingASecondClipRunsFusionAndPreservesReferenceClock() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("matches.json")
        var video = movie
        video.url = root.appendingPathComponent("placeholder.mov")
        try Data().write(to: video.url)
        let first = confirmed(20)
        var second = confirmed(40), reference = confirmed(300)
        second.status = .pending
        reference.technique.referenceID = second.id.uuidString
        reference.technique.rightOffset = 2
        let game = Match(number: "12", movies: [video], clips: [first,second,reference])
        let store = LibraryStore(fileURL: file)
        store.preferences.saveOnConfirm = false
        store.preferences.autoExport = false
        store.archive.matches = [game]
        store.choose(game,clip:second)
        store.edit(game.id,second.id) { $0.status = .kept }
        await store.job?.value
        #expect(store.clipID == first.id)
        #expect(store.message == nil)
        let saved = try #require(Archive.read(file).matches.first)
        #expect(saved.kept.count == 2)
        #expect(saved.kept.first?.end == second.end)
        #expect(saved.kept.last?.technique.referenceID == first.id.uuidString)
        #expect(saved.kept.last?.technique.rightOffset == 22)
        #expect(saved.kept.first?.boxes.filter { $0.selected == true }.count == 2)
    }

    @Test func thirteenConfirmedThumbnailsInFourShifts() throws {
        // A 36 s thumbnail cadence leaves 12 s between two padded cuts.
        let starts = [20.0, 160, 440, 1060]
        var pieces = [Highlight]()
        for (start, count) in zip(starts, [2, 3, 7, 1]) {
            for i in 0..<count { pieces.append(confirmed(start + 36 * Double(i))) }
        }
        var game = Match(number: "12", movies: [movie], clips: pieces.reversed())
        let pairs = game.fusionPairs(for: movie.id)
        #expect(pairs.count == 9)
        #expect(game.fuseShifts(for: movie.id, bridges: [:]).changed.isEmpty)
        let approved = Dictionary(uniqueKeysWithValues: pairs.map { ($0.1.id, [PlayerBox]()) })
        let changes = game.fuseShifts(for: movie.id, bridges: approved)
        #expect(changes.refreshed == 3 && changes.added == 0 && changes.absorbed.count == 9)
        #expect(changes.absorbed[pieces[11].id] == pieces[5].id)
        let saved = try JSONDecoder().decode(Match.self, from: JSONEncoder().encode(game))
        #expect(saved.kept.map(\.start) == [8, 148, 428, 1048])
        #expect(saved.kept.map(\.end) == [68, 244, 668, 1072])
        #expect(saved.kept.flatMap(\.boxes).filter { $0.selected == true }.count == 13)
        #expect(saved.kept.flatMap(\.moments).isEmpty)
        #expect(saved.scanStart(for: movie) == 1072)
        #expect(ReviewTrack(boxes: saved.kept[0].boxes).rect(at: 38) == nil)
        #expect(game.fuseShifts(for: movie.id, bridges: approved).changed.isEmpty)
    }

    @Test func verifiedBridgeRestoresPlaybackWithoutReplacingHandSelections() throws {
        var a = confirmed(20), b = confirmed(20.5)
        a.end = 20
        b.start = 20.5
        var game = Match(movies: [movie], clips: [a, b])
        let path = [18.0, 20.1, 20.2, 20.3, 20.4, 20.5, 23].map { point($0) }
        _ = game.fuseShifts(for: movie.id, bridges: [b.id: path])
        try #require(game.clips.count == 1)
        let boxes = game.clips[0].boxes
        #expect(boxes.map(\.time) == [20, 20.1, 20.2, 20.3, 20.4, 20.5])
        #expect(boxes.first == a.boxes.first && boxes.last == b.boxes.last)
        #expect(ReviewTrack(boxes: boxes).rect(at: 20.45) != nil)
    }

    @Test func nestedAndTouchingClipsPreserveAnnotationsAndManualPoints() throws {
        var a = confirmed(20), nested = confirmed(20.03), b = confirmed(44)
        nested.start = 18
        nested.end = 22
        a.analysis = AnalysisMedia(url: movie.url, sourceID: movie.id, start: a.start, end: a.end, blurred: false)
        a.ink = [VideoStroke(time: 19, points: [.zero])]
        b.ink = a.ink + [VideoStroke(time: 44, points: [.zero])]
        a.moments = [Moment(time: 16, conclusion: "抬头")]
        b.moments = [Moment(time: 48, conclusion: "加速")]
        b.notes = [AnalysisNote(time: 48, module: "战术", model: "", question: "", reply: "观察空位",
                                moment: b.moments.first?.id)]
        b.favorite = true
        var game = Match(movies: [movie], clips: [nested, b, a])
        let changes = game.fuseShifts(for: movie.id, bridges: [:])
        #expect(changes.absorbed == [nested.id: a.id, b.id: a.id])
        try #require(game.clips.count == 1)
        let joined = game.clips[0]
        #expect(joined.decision == 20 && joined.end == 56 && joined.favorite)
        #expect(joined.moments == a.moments + b.moments)
        #expect(joined.ink == b.ink && joined.notes.first?.moment == b.moments.first?.id)
        #expect(joined.boxes.map(\.time) == [20, 20.03, 44])
        #expect(joined.analysis == nil)
    }

    @Test func preserveIndependentCutsReviewBoundariesAndSpecialistWork() {
        let left = confirmed(20), right = confirmed(56)
        var barriers = [Highlight]()
        for status in [ReviewStatus.pending, .unclear, .excluded] {
            var clip = confirmed(38)
            clip.status = status
            barriers.append(clip)
        }
        var cut = confirmed(38), legacyCut = confirmed(38), partial = confirmed(38)
        var coach = confirmed(38), technique = confirmed(38), noIdentity = confirmed(38)
        cut.independentCut = true
        legacyCut.modified = false
        partial.reviewedThrough = 35
        coach.board.imageEdits = RinkPlay()
        technique.technique.notes = "屈膝"
        noIdentity.boxes = [point(38)]
        barriers += [cut, legacyCut, partial, coach, technique, noIdentity]
        for barrier in barriers {
            var game = Match(movies: [movie], clips: [left, barrier, right])
            #expect(game.fusionPairs(for: movie.id).isEmpty)
            let changes = game.fuseShifts(for: movie.id, bridges: [barrier.id: [], right.id: []])
            #expect(changes.changed.isEmpty && game.clips.count == 3)
        }
    }

    @Test func staleApprovalCannotBridgeDifferentSourcesLongAbsencesOrConflictingSelections() {
        let a = confirmed(20)
        var remote = confirmed(170), another = confirmed(56), conflict = confirmed(20)
        remote.start = a.end + 1
        another.sourceID = UUID()
        conflict.boxes[0].rect.origin.x = 0.05
        for b in [remote, another, conflict, confirmed(66)] {
            var game = Match(movies: [movie], clips: [a, b])
            let changes = game.fuseShifts(for: movie.id, bridges: [b.id: []])
            #expect(changes.changed.isEmpty && game.clips.count == 2)
        }
    }
}
