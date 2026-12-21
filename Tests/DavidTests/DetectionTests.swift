import Testing
import Foundation
import CoreGraphics
@testable import David

// Concurrent initialisation of multiple Vision OCR requests can stall on macOS.
@Suite("上冰识别与定位", .serialized)
struct DetectionTests {
    @Test func numberMustBeIsolated() {
        #expect(ShiftDetector.jerseyNumber("  #８８ ") == "88")
        #expect(ShiftDetector.jerseyNumber("08") == "08")
        #expect(ShiftDetector.jerseyNumber("88:00") == nil)
        #expect(ShiftDetector.jerseyNumber("B8") == nil)
        #expect(ShiftDetector.jerseyNumber("8-8") == nil)
        #expect(ShiftDetector.jerseyNumber("2017") == nil)
        #expect(ShiftDetector.jerseyNumber("") == nil)
    }

    @Test func uniformColorsAndOcclusion() throws {
        let context = try #require(CGContext(data: nil, width: 100, height: 100,
            bitsPerComponent: 8, bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.68, green: 0.07, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 42, y: 25, width: 16, height: 50))
        let image = try #require(context.makeImage())
        #expect(try ShiftDetector.colorCoverage(in: image, color: .red) > 0.67)
        #expect(try ShiftDetector.colorCoverage(in: image, color: .white) < 0.30)
        #expect(try ShiftDetector.colorCoverage(in: image, color: .blue) == 0)
        #expect(JerseyColor.blue.matches(red: 0.07, green: 0.11, blue: 0.24))
        #expect(JerseyColor.black.matches(red: 0.05, green: 0.04, blue: 0.07))
        #expect(!JerseyColor.white.matches(red: 0.06, green: 0.1, blue: 0.18))
        #expect(JerseyColor.any.matches(red: 0, green: 0, blue: 0))
        let result = try ShiftDetector.recognizeJerseys(in: image, people: [ShiftDetector.unit],
                                                        at: 3, number: "88", color: .blue)
        #expect(result == nil)
    }

    @Test func mergeAndClip() throws {
        let boxes = [38, 1, 6, 16, 31].map {
            PlayerBox(time: Double($0), rect: ShiftDetector.unit, confidence: 0.75, numberSeen: true)
        }
        let groups = ShiftDetector.shifts(from: boxes, duration: 39, interval: 1, padding: 5)
        try #require(groups.count == 2)
        #expect(groups[0].start == 0)
        #expect(groups[0].end == 21)
        #expect(groups[0].boxes.map(\.time) == [1, 6, 16])
        #expect(groups[1].start == 26)
        #expect(groups[1].end == 39)
        #expect(groups[0].confidence == 0.75)
        #expect(ShiftDetector.shifts(from: [], duration: 9, interval: 1, padding: 5).isEmpty)
    }

    @Test func normalizedCoordinates() {
        let upright = CGRect(x: 0.1, y: 0.125, width: 0.21, height: 0.25)
        let vision = ShiftDetector.flipY(upright)
        #expect(vision.minY == 0.625)
        #expect(ShiftDetector.flipY(vision) == upright)
        #expect(ShiftDetector.overlap(upright, vision) == 0)
        #expect(ShiftDetector.overlap(upright, upright) > 0.99)
    }
}

import CoreText
import AVFoundation

extension DetectionTests {
    @Test func torsoFlagIsOptionalForOldMatches() throws {
        var box = PlayerBox(time: 4, rect: ShiftDetector.unit)
        let archive = try JSONEncoder().encode(box)
        #expect(!String(decoding: archive, as: UTF8.self).contains("upperBodyOnly"))
        let legacy = try JSONDecoder().decode(PlayerBox.self, from: archive)
        #expect(legacy.upperBodyOnly == nil)
        box.upperBodyOnly = true
        let update = try JSONDecoder().decode(PlayerBox.self, from: JSONEncoder().encode(box))
        #expect(update.upperBodyOnly == true)
    }

    @Test func trackSpansRejectCrossings() throws {
        let anchors = [2, 4, 9].map {
            PlayerBox(time: Double($0), rect: CGRect(x: 0.1, y: 0.4, width: 0.08, height: 0.2),
                      numberSeen: true)
        }
        let window = DetectedShift(start: 0, end: 10, confidence: 1, boxes: anchors)
        let jobs = ShiftDetector.spans(in: window)
        #expect(jobs.map(\.end) == [0, 4, 9, 10])
        let bridge = try #require(jobs.first { $0.destination != nil })
        #expect(!bridge.accepts([anchors[0]]))
        var end = anchors[1]
        end.time -= 0.08
        #expect(bridge.accepts([end]))
        end.rect.origin.x += 0.4
        #expect(!bridge.accepts([end]))
    }

    /// Known torso coordinates isolate OCR from the trained human detector.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func readSyntheticJersey() throws {
        let image = try syntheticPlayer(x: 120)
        let box = syntheticRect(x: 120)
        let hit = try ShiftDetector.recognizeJerseys(in: image, people: [box], at: 1,
                                                     number: "88", color: .red)
        #expect(hit?.numberSeen == true)
        let wrong = try ShiftDetector.recognizeJerseys(in: image, people: [box], at: 1,
                                                       number: "8", color: .red)
        #expect(wrong == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func weakNumberNeedsASeparateVisibleFrame() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await syntheticMovie(url, hidden: 12..<24)
        let asset = try await AnalysisMedia.asset(url)
        let visible = PlayerBox(time: 0.5, rect: syntheticRect(x: 144), confidence: 0.68, numberSeen: true)
        let hidden = PlayerBox(time: 1.5, rect: syntheticRect(x: 192), confidence: 0.68, numberSeen: true)
        let result = try await ShiftDetector.verified([visible, hidden], in: asset, range: 0...3,
                                                       number: "88", color: .red)
        #expect(result == [visible])
        let isolated = try await ShiftDetector.verified([visible], in: asset, range: 0.5...0.55,
                                                         number: "88", color: .red)
        #expect(isolated.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func trackMovieInBothDirections() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await syntheticMovie(url)
        let seed = PlayerBox(time: 1.5, rect: syntheticRect(x: 192))
        for end in [0.0, 3.0] {
            let frames = try await ShiftDetector.track(url: url, seed: seed, end: end)
            try #require(frames.count > 5)
            let first = try #require(frames.first)
            let last = try #require(frames.last)
            #expect(last.rect.midX > first.rect.midX)
            #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.time < $1.time })
        }
        // A comparison between two known positions must be made on the
        // actual destination frame even when stepping backward.
        let movie = try await AnalysisMedia.asset(url)
        for (a,b) in [(0.5, 1.5), (1.5, 0.5)] {
            var times = [Double]()
            try await ShiftDetector.read(movie: movie, from: a, to: b, step: 1.0 / 12,
                                         resolution: 1280, includeEnd: true, progress: { _ in }) { _, time in
                times.append(time)
                return true
            }
            #expect(times.first == a && times.last == b)
            #expect(times.count == 13 && Set(times).count == 13)
        }
        // The geometric test figure isn't a human. The verified anchor should
        // still supply a short track, even if full-frame detection gets no hits.
        let results = try await ShiftDetector.scan(url: url, number: "88", color: .red, seed: seed)
        let window = try #require(results.first)
        #expect(window.boxes.contains(seed))
        #expect(window.boxes.count > 5)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func movingPlayerReappearsAfterTwelveHiddenFramesInBothDirections() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await syntheticMovie(url, hidden: 12..<24)
        for frame in [3, 33] {
            let seed = PlayerBox(time: Double(frame)/12, rect: syntheticRect(x: 120 + frame * 4), selected: true)
            let boxes = try await ShiftDetector.track(url: url, seed: seed, end: frame == 3 ? 3 : 0, color: .red)
            let track = ReviewTrack(boxes: boxes)
            for time in [0.5, 2.5] {
                let rect = try #require(track.rect(at: time))
                #expect(abs(Double(rect.midX) * 640 - (200 + time * 48)) < 20)
            }
            #expect(!boxes.contains { (1.0..<2.0).contains($0.time) })
            #expect(track.rect(at: 1.5) == nil)
            #expect(track.trail(at: 1.5).isEmpty)
            // A reverse pass must also place the break after the gap in playback order.
            let resumed = try #require(boxes.first { $0.time >= 2 })
            #expect(resumed.breakBefore == true)
            #expect(track.trail(at: resumed.time).count == 1)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func extendingBothEndsKeepsOriginalObservations() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await syntheticMovie(url)
        let original = (12...24).map { frame in
            PlayerBox(time: Double(frame)/12, rect: syntheticRect(x: 120 + frame * 4),
                      confidence: 0.9, selected: frame == 18 ? true : nil)
        }
        var clip = Highlight(sourceID: UUID(), start: 1, end: 2, boxes: original, status: .kept, modified: true)
        // Even without a readable number the edge observations carry an identity.
        let longer = try await ShiftDetector.extend(url: url, clip: clip, to: 1...3, number: "", color: .red)
        #expect(longer.filter { $0.time <= 2 } == original)
        let last = try #require(longer.last)
        #expect(last.time > 2.75 && last.rect.midX > syntheticRect(x: 216).midX)
        clip.end = 3
        clip.boxes = longer
        let both = try await ShiftDetector.extend(url: url, clip: clip, to: 0...3, number: "", color: .red)
        #expect(both.filter { $0.time >= 1 } == longer)
        let first = try #require(both.first)
        #expect(first.time < 0.25 && first.rect.midX < syntheticRect(x: 168).midX)
        #expect(zip(both, both.dropFirst()).allSatisfy { $0.time < $1.time })
        let track = ReviewTrack(boxes: both)
        #expect(track.rect(at: 1 - 1.0/24) != nil)
        #expect(track.rect(at: 2 + 1.0/24) != nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func manualTrackingContinuesBeyondTwelveSeconds() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await syntheticMovie(url, frames: 162, pixelsPerFrame: 2)
        let clip = Highlight(sourceID: UUID(), start: 0, end: 13.5)
        let seed = PlayerBox(time: 0.25, rect: syntheticRect(x: 126), selected: true)
        let boxes = try await ShiftDetector.retrack(url: url, seed: seed, clip: clip, color: .red, progress: { _ in })
        #expect(boxes.contains(seed))
        let last = try #require(boxes.last)
        #expect(last.time > 13 && last.time <= clip.end)
        let expectedX = 120 + 80 + last.time * 24
        #expect(abs(Double(last.rect.midX) * 640 - expectedX) < 20)
        #expect(ReviewTrack(boxes: boxes).rect(at: 12.5) != nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    @MainActor func firstFrameSelectionExpandsAcrossBothNeighboursAndCanUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("shift.mov")
        try await syntheticMovie(url)
        let movie = MovieSource(url: url, duration: 3, label: "整场")
        // The test figure is geometric. Supply exactly the body boxes the
        // pointer detector would have returned so the real video tracker runs.
        func hand(_ frame: Int) -> PlayerBox {
            PlayerBox(time: Double(frame) / 12, rect: syntheticRect(x: 120 + frame * 4), selected: true)
        }
        let earlier = Highlight(sourceID: movie.id, start: 0.25, end: 0.75, boxes: [hand(6)],
                                status: .kept, moments: [Moment(time: 0.5, conclusion: "接球")], modified: true)
        let read = PlayerBox(time: 1.5, rect: syntheticRect(x: 192), numberSeen: true)
        let owner = Highlight(sourceID: movie.id, start: 1.25, end: 1.75, boxes: [read], confidence: 0.8)
        let later = Highlight(sourceID: movie.id, start: 2, end: 2.75, boxes: [hand(30)],
                              notes: [AnalysisNote(time: 2.5, module: "滑行", model: "", question: "", reply: "转身")],
                              modified: true)
        var cut = Highlight(sourceID: movie.id, start: 1.33, end: 1.58, favorite: true, independentCut: true)
        cut.technique.referenceID = later.id.uuidString
        cut.technique.rightOffset = 0.25
        let game = Match(number: "88", color: .red, movies: [movie], clips: [later, owner, cut, earlier])
        let store = LibraryStore(fileURL: root.appendingPathComponent("matches.json"))
        store.preferences.saveOnConfirm = false
        store.preferences.autoExport = false
        store.archive.matches = [game]
        store.choose(game, clip: owner)
        let seed = hand(15)
        #expect(seed.time == owner.start)
        store.track(game, movie: movie, clip: owner, seed: seed)
        await store.job?.value
        #expect(store.message == nil)
        let joined = try #require(store.current)
        try #require(joined.clips.count == 2)
        let result = try #require(joined.clips.first { $0.id == owner.id })
        #expect(store.clipID == owner.id)
        #expect(result.start < earlier.start && result.end > later.end)
        #expect(result.moments == earlier.moments && result.notes.first?.id == later.notes.first?.id)
        #expect(result.boxes.filter { $0.selected == true }.map(\.time) == [0.5, 1.25, 2.5])
        #expect(result.boxes.contains { $0.time == read.time && $0.numberSeen })
        #expect(zip(result.boxes, result.boxes.dropFirst()).allSatisfy { $0.time < $1.time })
        let track = ReviewTrack(boxes: result.boxes)
        // Probe between decoded samples, including the former clip seams.
        for frame in 4...31 {
            let time = (Double(frame) + 0.5) / 12
            let rect = try #require(track.rect(at: time))
            #expect(abs(Double(rect.midX) * 640 - (200 + time * 48)) < 20)
        }
        let independent = try #require(joined.clips.first { $0.id == cut.id })
        #expect(independent.start == cut.start && independent.end == cut.end && independent.favorite)
        #expect(independent.technique.referenceID == owner.id.uuidString)
        #expect(abs(result.start + independent.technique.rightOffset - 2.25) < 0.001)

        store.undoTrack(gameID: game.id, clipID: owner.id)
        let restored = try #require(store.current)
        #expect(restored.timeline.map(\.id) == game.timeline.map(\.id))
        for original in game.clips {
            let clip = try #require(restored.clips.first { $0.id == original.id })
            #expect(clip.start == original.start && clip.end == original.end && clip.status == original.status)
            #expect(clip.boxes == original.boxes && clip.technique == original.technique)
            #expect(clip.notes.map(\.id) == original.notes.map(\.id) && clip.moments == original.moments)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func correctionsOnConsecutiveFramesAndTwoSplicesStayContinuous() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await syntheticMovie(url)
        func hand(_ frame: Int) -> PlayerBox {
            PlayerBox(time: Double(frame)/12, rect: syntheticRect(x: 120 + 4 * frame), selected: true)
        }
        let original = Highlight(sourceID: UUID(), start: 0.75, end: 1.75, boxes: [hand(15)])
        let corrected = try await ShiftDetector.retrack(url: url, seed: hand(16), clip: original, color: .red,
                                                         progress: { _ in })
        #expect(corrected.filter { $0.selected == true }.map(\.time) == [hand(15).time, hand(16).time])
        let samples = ShiftDetector.continuousRuns([hand(4), hand(12), hand(13), hand(14), hand(23)])
        let fixed = try await ShiftDetector.repairJoins(url: url, positions: samples, seams: [0.7, 1.4],
            color: .red, number: "", profile: SkaterKitProfile([]))
        #expect(fixed.filter { $0.breakBefore == true }.isEmpty)
        #expect(fixed.filter { $0.selected == true }.count == 5)
        let track = ReviewTrack(boxes: fixed)
        for frame in 4..<23 { #expect(track.rect(at: (Double(frame)+0.5)/12) != nil) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func resumedScanUsesOriginalClockAndSkipsReviewedFrames() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await syntheticMovie(url)
        let start = 1.75
        let old = PlayerBox(time: 1, rect: syntheticRect(x: 168), selected: true)
        let fresh = PlayerBox(time: 2.25, rect: syntheticRect(x: 228), selected: true)
        for seed in [old, fresh] {
            var candidates = [[PlayerBox]]()
            let results = try await ShiftDetector.scan(url: url, number: "88", color: .red,
                padding: 2, from: start, seed: seed, candidatesFound: { candidates = $0 })
            let boxes = results.flatMap(\.boxes)
            #expect(boxes.allSatisfy { $0.time >= start })
            #expect(candidates.joined().allSatisfy { $0.time >= start })
            if seed == fresh {
                // breakBefore is determined by the neighbouring frames.
                #expect(boxes.contains { $0.time == fresh.time && $0.rect == fresh.rect && $0.selected == true })
                #expect(boxes.contains { $0.time > 2.5 })
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    @MainActor func resumeFromConfirmedEdgeWithoutFreshNumber() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("game.mov")
        try await syntheticMovie(url)
        let movie = MovieSource(url: url, duration: 3, label: "整场")
        let edge = PlayerBox(time: 17.0/12, rect: syntheticRect(x: 188), selected: true)
        let old = Highlight(sourceID: movie.id, start: 0, end: 1.5, boxes: [edge], status: .kept, modified: true)
        // The drawing says 88. Searching for 99 isolates the continuation path.
        let game = Match(number: "99", color: .red, movies: [movie], clips: [old])
        let file = root.appendingPathComponent("matches.json")
        let store = LibraryStore(fileURL: file)
        store.preferences.saveOnConfirm = false
        store.archive.matches = [game]
        store.choose(game)
        store.scan(game, movies: [movie], interval: 0.5, pad: 5)
        await store.job?.value
        #expect(store.message == nil)
        let restored = try #require(Archive.read(file).matches.first)
        try #require(restored.clips.count == 1)
        let clip = restored.clips[0]
        #expect(clip.id == old.id && clip.status == .kept && clip.boxes.first == edge)
        #expect(clip.end > 2.75 && clip.end <= 3)
        #expect(clip.boxes.dropFirst().allSatisfy { $0.time >= old.end && !$0.numberSeen })
        #expect(clip.boxes.count >= 14)
        #expect(restored.scanStart(for: movie) == clip.end)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func paddingAtResumeBoundaryDoesNotHideEarlierTrack() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await syntheticMovie(url, hidden: 14..<31)
        let prior = PlayerBox(time: 5.0/12, rect: syntheticRect(x: 140), selected: true)
        let later = PlayerBox(time: 33.0/12, rect: syntheticRect(x: 252), selected: true)
        let results = try await ShiftDetector.scan(url: url, number: "99", color: .red, padding: 5,
                                                  from: 0.5, seed: later, continuation: prior)
        try #require(results.count == 1)
        let window = results[0]
        #expect(window.start == 0.5)
        #expect(window.boxes.contains { $0.time >= 0.5 && $0.time < 1.0 })
        #expect(window.boxes.contains { $0.time == later.time && $0.selected == true })
        #expect(ReviewTrack(boxes: window.boxes).rect(at: 2) == nil)
    }

    private func syntheticRect(x: Int) -> CGRect {
        CGRect(x: Double(x)/640, y: 30.0/480, width: 160.0/640, height: 425.0/480)
    }

    private func syntheticPlayer(x: Int) throws -> CGImage {
        let c = try #require(CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8,
            bytesPerRow: 2560, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(gray: 0.92, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        c.setFillColor(red: 0.65, green: 0.05, blue: 0.05, alpha: 1)
        c.fill(CGRect(x: x, y: 180, width: 160, height: 200))
        c.setFillColor(gray: 0.15, alpha: 1)
        c.fillEllipse(in: CGRect(x: x + 40, y: 380, width: 80, height: 70))
        c.fill(CGRect(x: x + 5, y: 25, width: 50, height: 155))
        c.fill(CGRect(x: x + 95, y: 25, width: 50, height: 155))
        let attrs: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 90, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "88", attributes: attrs))
        c.textPosition = CGPoint(x: x + 30, y: 240)
        CTLineDraw(line, c)
        return try #require(c.makeImage())
    }

    private func syntheticMovie(_ url: URL, frames: Int = 36, pixelsPerFrame: Int = 4,
                                hidden: Range<Int> = 0..<0) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 480
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 480
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)
        for i in 0..<frames {
            let deadline = Date().addingTimeInterval(5)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < deadline else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            var raw: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw)
            let buffer = try #require(raw)
            CVPixelBufferLockBaseAddress(buffer, [])
            let c = try #require(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 640,
                height: 480, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            let bounds = CGRect(x: 0, y: 0, width: 640, height: 480)
            if hidden.contains(i) {
                c.setFillColor(gray: 0.92, alpha: 1)
                c.fill(bounds)
            } else {
                c.draw(try syntheticPlayer(x: 120 + i * pixelsPerFrame), in: bounds)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 12))
            else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }
}
