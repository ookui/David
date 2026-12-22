import Foundation
import Testing
import AVFoundation
import os
@testable import David

@Suite("个人回放")
struct PlaybackTests {
    private func sample(_ time: Double, _ x: CGFloat, _ confidence: Double = 1) -> PlayerBox {
        PlayerBox(time: time, rect: CGRect(x: x, y: 0.2, width: 0.1, height: 0.2),
                  confidence: confidence, numberSeen: true)
    }

    @Test func interpolateOnlyContinuousSightings() throws {
        let track = ReviewTrack(boxes: [sample(27, 0.4), sample(25, 0.3), sample(24, 0.2), sample(25, 0.65, 0.4)])
        #expect(track.boxes.map(\.time) == [24, 25, 27])
        let middle = try #require(track.rect(at: 24.5))
        #expect(abs(middle.minX - 0.25) < 1e-6)
        #expect(track.rect(at: 23) == nil)
        #expect(track.rect(at: 26) == nil)
        #expect(track.rect(at: 27.4) == nil)
        #expect(track.trail(at: 25).count == 2)
        #expect(track.trail(at: 27).count == 1)
        #expect(track.trail(at: 28).isEmpty)
        #expect(track.rect(at: .nan) == nil)
    }

    @Test func noMarkerOnAmbiguousFrames() {
        let lowConfidence = ReviewTrack(boxes: [sample(1, 0.3), sample(1.5, 0.34, 0.35), sample(2, 0.38)])
        #expect(lowConfidence.rect(at: 1.5) == nil)
        #expect(lowConfidence.trail(at: 2).count == 1)
        let jump = ReviewTrack(boxes: [sample(3, 0.05), sample(4, 0.80)])
        #expect(jump.rect(at: 3.5) == nil)
        #expect(jump.trail(at: 4).count == 1)
        #expect(ReviewTrack(boxes: [sample(4, 0.97)]).rect(at: 4) == nil)
        var torso = sample(2, 0.35)
        torso.upperBodyOnly = true
        let partial = ReviewTrack(boxes: [sample(1, 0.3), torso])
        #expect(partial.rect(at: 1.5) == nil)
        #expect(partial.trail(at: 1.9).isEmpty)
        #expect(partial.trail(at: 2).isEmpty)
    }

    @Test func normalizedSelectionSurvivesResize() {
        let landscape = ReviewGeometry.fitted(CGSize(width: 1920, height: 1080), in: CGSize(width: 640, height: 560))
        #expect(landscape == CGSize(width: 640, height: 360))
        let upper = ReviewGeometry.unit(CGPoint(x: 160, y: 90), in: landscape)
        let lower = ReviewGeometry.unit(CGPoint(x: 320, y: 180), in: landscape)
        let box = ReviewGeometry.selection(from: lower, to: upper, in: landscape)
        #expect(box == CGRect(x: 0.25, y: 0.25, width: 0.25, height: 0.25))
        let tap = ReviewGeometry.selection(from: .zero, to: .zero, in: landscape)
        #expect(ReviewGeometry.isTap(from: .zero, to: .zero, in: landscape))
        #expect(!ReviewGeometry.isTap(from: upper, to: lower, in: landscape))
        #expect(tap.midX == 0 && tap.midY == 0)
        #expect(tap.width * landscape.width == 1 && tap.height * landscape.height == 1)
        for size in [landscape, CGSize(width: 1132, height: 637), CGSize(width: 450, height: 790)] {
            for focus in [CGPoint(x: 1, y: 1), CGPoint(x: 0.999, y: 0.001), lower] {
                let rect = ReviewGeometry.selection(from: focus, to: focus, in: size)
                #expect(abs(rect.midX - focus.x) < 1e-9 && abs(rect.midY - focus.y) < 1e-9)
                #expect(rect.width * size.width <= 1.01 && rect.height * size.height <= 1.01)
            }
        }
        #expect(ReviewGeometry.unit(CGPoint(x: -10, y: 580), in: landscape) == CGPoint(x: 0, y: 1))
    }

    @Test func strokePersistsAtSourceTime() throws {
        let stroke = VideoStroke(time: 73, points: [.zero, CGPoint(x: 0.25, y: 0.35)], style: .arrow, tint: .blue)
        let recovered = try JSONDecoder().decode(VideoStroke.self, from: JSONEncoder().encode(stroke))
        #expect(recovered == stroke)
        #expect(recovered.visible(at: 73.15))
        #expect(!recovered.visible(at: 72))
    }

    @MainActor @Test func clockAndBounds() {
        let media = ReviewMedia(url: URL(fileURLWithPath: "/example.mov"), start: 22, end: 34)
        #expect(media.bounded(0) == 22)
        #expect(media.bounded(100) == 34)
        #expect(media.bounded(.nan) == 22)
        #expect(ReviewPlayer.timestamp(59.9999) == "01:00.00")
        #expect(ReviewPlayer.timestamp(3601.25) == "1:00:01.25")
    }

    @Test func marksBelongToTheFrameOnScreen() {
        let d = 1.0 / 30
        // Any refresh inside a frame's time shows that frame.
        for offset in [0.0, 0.008, 0.017, 0.032] {
            #expect(abs(PlaybackClock.frame(at: 616 + 5 * d + offset, every: d) - (616 + 5 * d)) < 1e-6)
        }
        // A clock that reads a hair early has still reached the next frame.
        #expect(abs(PlaybackClock.frame(at: 6 * d - 0.0003, every: d) - 6 * d) < 1e-6)
        // Saved clips start their frames at the clip, not at a whole frame of the source.
        #expect(abs(PlaybackClock.frame(at: 10.01 + 2.5 * d, every: d, from: 10.01) - (10.01 + 2 * d)) < 1e-6)
        #expect(PlaybackClock.frame(at: 3.7, every: 0) == 3.7)
    }

    @Test func recognizePhoneAndPQVideo() {
        #expect(PlaybackFormat.isHDR(transfer: AVVideoTransferFunction_ITU_R_2100_HLG))
        #expect(PlaybackFormat.isHDR(transfer: AVVideoTransferFunction_SMPTE_ST_2084_PQ))
        #expect(!PlaybackFormat.isHDR(transfer: AVVideoTransferFunction_ITU_R_709_2))
        #expect(!PlaybackFormat.isHDR(transfer: nil))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func markerIsCompositedAtEverySourceFrame() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ExportTests().makeMovie(url, portrait: false)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        let format = try await PlaybackFormat(asset: asset, video: track)
        let samples = [sample(0, 0.20), sample(1, 0.28)]
        let marker = PlayerMarker(boxes: samples)
        let disabled = try format.composition(for: PlayerMarker(boxes: samples, visible: false))
        #expect(disabled == nil)
        let composition = try #require(try format.composition(for: marker))
        #expect(composition.sourceTrackIDForFrameTiming == track.trackID)
        let instruction = try #require(composition.instructions.first as? VideoCutInstruction)
        #expect(instruction.badge == nil)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.videoComposition = composition
        reader.add(output)
        try #require(reader.startReading())
        var frames = 0
        while let frame = output.copyNextSampleBuffer() {
            let buffer = try #require(CMSampleBufferGetImageBuffer(frame))
            let seconds = CMSampleBufferGetPresentationTimeStamp(frame).seconds
            let footX = Int((0.25 + 0.08 * seconds) * 320)
            let footY = 72
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let bytes = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            var visible = false
            for y in (footY - 10)...(footY + 10) {
                for x in (footX - 16)...(footX + 16) {
                    let i = row * y + 4 * x
                    if bytes[i] < 130 && bytes[i+1] > 140 && bytes[i+2] > 200 { visible = true }
                }
            }
            #expect(visible, "No ring at \(seconds)")
            frames += 1
        }
        #expect(reader.status == .completed)
        #expect(frames == 30)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func playSeekStepAndStop() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ExportTests().makeMovie(url, portrait: false)
        let deck = ReviewPlayback()
        let layer = AVPlayerLayer(player: deck.player)
        defer { layer.player = nil; deck.close() }
        let media = ReviewMedia(url: url, start: 0.1, end: 0.8)
        deck.open(media, at: 0.3)
        try await waitFor("open at 0.3", deck) { deck.available && abs(deck.player.currentTime().seconds - 0.3) < 0.01 }
        let item = try #require(deck.player.currentItem)
        #expect(item.outputs.isEmpty)
        let marker = PlayerMarker(boxes: [sample(0, 0.2), sample(1, 0.28)], number: "88")
        deck.setMarker(marker)
        #expect(item.videoComposition != nil)
        #expect(item.outputs.isEmpty)
        deck.step(1)
        try await waitFor("step forward to 1/3", deck) { abs(deck.position - 10 / 30.0) < 0.01 && abs(deck.player.currentTime().seconds - 10 / 30.0) < 0.01 }
        deck.step(-1)
        try await waitFor("step backward to 0.3", deck) { abs(deck.position - 0.3) < 0.01 && abs(deck.player.currentTime().seconds - 0.3) < 0.01 }
        deck.setMarker(PlayerMarker())
        #expect(item.videoComposition == nil)
        deck.seek(-1)
        try await waitFor("seek before clip to 0.1", deck) { abs(deck.player.currentTime().seconds - 0.1) < 0.01 }
        deck.seek(0.6)
        deck.toggle()
        try await waitFor("play through clip end 0.8", deck) { !deck.playing && abs(deck.position - 0.8) < 0.01 }
    }

    /// Playing, pausing and seeking inside one clip must leave both limits
    /// alone: every assignment rebuilds the decoders and the picture stumbles.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func limitsAreSetOnce() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ExportTests().makeMovie(url, portrait: false)
        let deck = ReviewPlayback(pagePeriod: 0.1)
        let layer = AVPlayerLayer(player: deck.player)
        defer { layer.player = nil; deck.close() }
        deck.open(ReviewMedia(url: url, start: 0.1, end: 0.9), at: 0.1)
        try await waitFor("open", deck) { deck.available && abs(deck.player.currentTime().seconds - 0.1) < 0.01 }
        let item = try #require(deck.player.currentItem)
        let count = OSAllocatedUnfairLock(initialState: 0)
        let watch = [item.observe(\.reversePlaybackEndTime) { _, _ in count.withLock { $0 += 1 } },
                     item.observe(\.forwardPlaybackEndTime) { _, _ in count.withLock { $0 += 1 } }]
        defer { watch.forEach { $0.invalidate() } }
        deck.toggle()
        try await waitFor("play", deck) { deck.now > 0.25 }
        deck.toggle()
        #expect(!deck.playing && deck.position == deck.now && deck.clock.time == deck.now)
        deck.seek(0.4, resume: true)
        try await waitFor("resume", deck) { deck.now > 0.5 }
        deck.pause()
        #expect(count.withLock { $0 } == 0)
    }

    @MainActor
    private func waitFor(_ label: String, _ deck: ReviewPlayback, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(4)
        while !condition() && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        if !condition() {
            let reason = deck.player.reasonForWaitingToPlay?.rawValue ?? "none"
            let status = deck.player.currentItem?.status.rawValue ?? -1
            let message = "\(label) timed out. ready=\(deck.available), error=\(deck.problem ?? "none"), position=\(deck.position), AVTime=\(deck.player.currentTime().seconds), playing=\(deck.playing), rate=\(deck.player.rate), status=\(status), waiting=\(reason)"
            print(message)
            throw NSError(domain: "ReviewPlayback", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }
}
