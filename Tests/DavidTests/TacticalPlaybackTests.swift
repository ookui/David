import AVFoundation
import Foundation
import Testing
@testable import David

@Suite("战术复盘时钟")
struct TacticalPlaybackTests {
    @Test func unequalStagesAndTrackingGapsOnlySetAPause() {
        let media = ReviewMedia(url: URL(fileURLWithPath: "/test.mov"), start: 13, end: 41)
        let ends = [14.3, 21.7, 31.1, 41.0]
        let first = media.playbackEnd(from: 13.7, stageEnds: ends)
        #expect(first < 14.3 && first > 14.298)
        let second = media.playbackEnd(from: first, stageEnds: ends)
        #expect(second < 21.7 && second > 21.698)
        #expect(media.playbackEnd(from: 14.3, stageEnds: ends) == second)
        #expect(media.playbackEnd(from: 17, stageEnds: ends) == second)
        #expect(media.playbackEnd(from: 13.7, stageEnds: []) == media.end)
        #expect(media.playbackEnd(from: 31.1, stageEnds: ends) == media.end)
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func resumeAndChangeModeWithoutChangingRateOrSeeking() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ExportTests().makeMovie(url, portrait: false)
        let deck = ReviewPlayback()
        let layer = AVPlayerLayer(player: deck.player)
        defer { layer.player = nil; deck.close() }
        let media = ReviewMedia(url: url, start: 0.1, end: 0.95)
        deck.open(media, at: 0.2)
        try await waitUntil { deck.available && abs(deck.player.currentTime().seconds - 0.2) < 0.001 }
        let item = try #require(deck.player.currentItem)
        let ends = [0.4, 0.8]
        deck.speed = 0.5
        deck.setStageEnds(ends)
        deck.toggle()
        #expect(abs(item.forwardPlaybackEndTime.seconds - 0.399) < 0.0001)
        try await waitUntil { !deck.playing && abs(deck.position - 0.399) < 0.002 }
        deck.toggle()
        #expect(abs(item.forwardPlaybackEndTime.seconds - 0.799) < 0.0001)
        try await waitUntil { deck.player.rate == 0.5 && deck.position > 0.415 }
        deck.toggle()
        let paused = deck.position
        #expect(paused > 0.4 && paused < 0.8)
        deck.toggle()
        #expect(deck.position == paused)
        deck.setStageEnds([])
        #expect(abs(item.forwardPlaybackEndTime.seconds - media.end) < 0.0001)
        deck.setStageEnds(ends)
        #expect(abs(item.forwardPlaybackEndTime.seconds - 0.799) < 0.0001)
        deck.setStageEnds([])
        #expect(deck.speed == 0.5)
        try await waitUntil { deck.position > 0.81 && deck.player.rate == 0.5 }
        try await waitUntil { !deck.playing && abs(deck.position - media.end) < 0.002 }

        // A seek that skips an old pause must immediately use the new limit.
        deck.setStageEnds(ends)
        deck.seek(0.6, resume: true)
        try await waitUntil { !deck.playing && abs(deck.position - 0.799) < 0.002 }
    }

    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func stepAcrossLongVariableRateFrame() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ExportTests().makeMovie(url, portrait: false, longFrame: true)
        let deck = ReviewPlayback()
        let layer = AVPlayerLayer(player: deck.player)
        defer { layer.player = nil; deck.close() }
        deck.open(ReviewMedia(url: url, start: 0, end: 1), at: 0.3)
        try await waitUntil { deck.available && abs(deck.player.currentTime().seconds - 0.3) < 0.001 }
        deck.step(1)
        try await waitUntil { abs(deck.player.currentTime().seconds - 0.5) < 0.001 }
        deck.step(-1)
        try await waitUntil { abs(deck.player.currentTime().seconds - 0.3) < 0.001 }
    }

    @MainActor private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }
}
