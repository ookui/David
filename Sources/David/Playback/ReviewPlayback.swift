import AVFoundation
import SwiftUI

struct ReviewMedia: Equatable {
    let url: URL
    let start: Double
    let end: Double

    func bounded(_ time: Double) -> Double {
        time.isFinite ? min(end, max(start, time)) : start
    }

    /// A stage boundary only changes when to pause. Never seek over a gap in
    /// tracking or normalize stages of different lengths to a common duration.
    func playbackEnd(from time: Double, stageEnds: [Double]) -> Double {
        // Adjacent stages can share a sample. Stay on the outgoing stage, and
        // allow resuming through that same boundary after a rounded AV seek.
        let threshold = bounded(time) + 0.002
        guard let next = stageEnds.first(where: { $0 > threshold && $0 < end }) else { return end }
        return next - 0.001
    }
}

/// Keeps AVFoundation's observers and asynchronous seeks tied to one source.
/// A seek completion from a previous clip must not start playback in the next.
@MainActor
final class ReviewPlayback: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var available = false
    @Published private(set) var problem: String?
    @Published private(set) var dimensions = CGSize(width: 16, height: 9)
    @Published var repeats = false
    @Published var speed = 1.0 {
        didSet { if playing && !seeking { player.rate = Float(speed) } }
    }

    private var source: ReviewMedia?
    private var stageEnds: [Double] = []
    private var playbackEnd = 0.0
    private var periodic: Any?
    private var notifications: [NSObjectProtocol] = []
    private var observations: [NSKeyValueObservation] = []
    private var revision = 0
    private var seeking = false
    private var frameDuration: Double = 1 / 30
    private var videoTrack: AVAssetTrack?
    private var readFrameRate: Task<Void, Never>?

    private var format: PlaybackFormat?
    private var marker = PlayerMarker()

    /// An empty list means continuous playback. Changing modes while playing
    /// updates the native end time without touching the rate or playhead.
    func setStageEnds(_ ends: [Double]) {
        stageEnds = ends
        guard let source, let item = player.currentItem, playing else { return }
        refresh()
        if playing { applyBounds(item, source) }
    }

    func setMarker(_ value: PlayerMarker) {
        guard value != marker else { return }
        marker = value
        guard let item = player.currentItem, let format else { return }
        do { item.videoComposition = try format.composition(for:value) }
        catch { problem = error.localizedDescription }
    }

    func open(_ media: ReviewMedia, at time: Double, marker: PlayerMarker = PlayerMarker()) {
        if source?.url == media.url, player.currentItem != nil, available {
            if source != media { stageEnds = [] }
            source = media
            setMarker(marker)
            seek(time)
            return
        }
        close()
        problem = nil
        guard media.start.isFinite, media.end.isFinite, media.start >= 0, media.end > media.start else {
            problem = "片段的起止时间无效。"
            return
        }
        source = media
        self.marker = marker
        position = media.bounded(time)
        readFrameRate = Task { [weak self] in
            do {
                let asset = try await AnalysisMedia.asset(media.url)
                guard let track = try await asset.loadTracks(withMediaType:.video).first else {
                    throw LocalError("原片中没有可播放的视频轨道。")
                }
                let format = try await PlaybackFormat(asset:asset,video:track,sourceURL:media.url)
                guard let self, !Task.isCancelled else { return }
                let item = AVPlayerItem(asset: asset)
                self.applyBounds(item, media)
                if format.rate.isFinite, format.rate > 0 { self.frameDuration = 1 / Double(format.rate) }
                self.videoTrack = track
                self.format = format
                item.videoComposition = try format.composition(for:self.marker)
                self.observe(item)
                self.player.replaceCurrentItem(with:item)
            } catch {
                if !Task.isCancelled { self?.problem = error.localizedDescription }
            }
        }

    }

    private func observe(_ item: AVPlayerItem) {
        observations = [
            item.observe(\.status, options: [.new, .initial]) { [weak self, weak item] _, _ in
                DispatchQueue.main.async {
                    guard let self, let item, self.player.currentItem === item else { return }
                    switch item.status {
                    case .readyToPlay:
                        if !self.available {
                            self.available = true
                            self.seek(self.position, resume: self.playing)
                        }
                    case .failed:
                        self.fail(item)
                    default:
                        break
                    }
                }
            },
            item.observe(\.presentationSize, options: [.new, .initial]) { [weak self, weak item] _, _ in
                DispatchQueue.main.async {
                    guard let self, let item, self.player.currentItem === item else { return }
                    let size = item.presentationSize
                    if size.width > 0, size.height > 0 { self.dimensions = size }
                }
            }
        ]
        let center = NotificationCenter.default
        notifications = [
            center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) {
                [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.player.currentItem === item else { return }
                    self.reachedEnd()
                }
            },
            center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) {
                [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.player.currentItem === item else { return }
                    self.fail(item)
                }
            },
            center.addObserver(forName: .AVPlayerItemTimeJumped, object: item, queue: .main) {
                [weak self, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self, let item, self.player.currentItem === item else { return }
                    self.refresh()
                }
            }
        ]
        player.actionAtItemEnd = .pause
        periodic = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) {
            [weak self, weak item] _ in
            MainActor.assumeIsolated {
                guard let self, let item, self.player.currentItem === item else { return }
                self.refresh()
            }
        }
    }

    private func applyBounds(_ item: AVPlayerItem, _ media: ReviewMedia) {
        playbackEnd = media.playbackEnd(from: position, stageEnds: playing ? stageEnds : [])
        let limit = CMTime(seconds: playbackEnd, preferredTimescale: 60_000)
        if item.forwardPlaybackEndTime != limit { item.forwardPlaybackEndTime = limit }
        item.reversePlaybackEndTime = CMTime(seconds: media.start, preferredTimescale: 60_000)
    }

    private func fail(_ item: AVPlayerItem) {
        pause()
        available = false
        problem = item.error?.localizedDescription ?? "无法播放录像，请检查文件位置和视频格式。"
    }

    private func refresh() {
        guard !seeking, available, let source else { return }
        let time = player.currentTime().seconds
        if time.isFinite {
            if playing, time >= playbackEnd - 0.0001 { reachedEnd(); return }
            let clamped = source.bounded(time)
            if position != clamped { position = clamped }
        }
    }

    private func reachedEnd() {
        guard let source, !seeking, playing else { return }
        if repeats && playbackEnd == source.end {
            seek(source.start, resume: true)
        } else {
            pause()
            position = playbackEnd
        }
    }

    func pause() {
        playing = false
        player.pause()
        refresh()
    }

    func toggle() {
        guard let source, available, let item = player.currentItem else { return }
        if playing { pause(); return }
        if position >= source.end - 0.001 {
            seek(source.start, resume: true)
        } else {
            playing = true
            applyBounds(item, source)
            // Use normal AVPlayer preroll for the compositor. An immediate
            // start can advance the clock before the first frame is ready.
            if !seeking { player.rate = Float(speed) }
        }
    }

    func seek(_ time: Double, resume: Bool = false) {
        guard let source else { return }
        playing = resume
        player.pause()
        position = source.bounded(time)
        guard available, let item = player.currentItem else { return }
        revision &+= 1
        let expected = revision
        seeking = true
        applyBounds(item, source)
        let destination = ShiftDetector.frameTime(position)
        player.seek(to: destination, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, expected == self.revision else { return }
                self.seeking = false
                self.refresh()
                if finished && self.playing {
                    self.player.rate = Float(self.speed)
                } else if !finished {
                    self.playing = false
                }
            }
        }
    }

    func step(_ direction: Int) {
        guard available, let source else { return }
        pause()
        let backwards = direction < 0
        guard backwards ? position > source.start : position < source.end else { return }
        // Paused AVPlayerItem.step does not reliably publish time jumps.
        // Read the sample timestamps so both the overlay and video seek to
        // the actual next frame, including variable-frame-rate footage.
        let current = ShiftDetector.frameTime(position)
        if let cursor = videoTrack?.makeSampleCursor(presentationTimeStamp: current) {
            // AVPlayer and the track can round their times differently. Skip
            // a repeated timestamp, but accept a long frame in a VFR movie.
            for _ in 0..<3 {
                guard cursor.stepInPresentationOrder(byCount: backwards ? -1 : 1) != 0 else { break }
                let target = cursor.presentationTimeStamp.seconds
                let moved = (target - position) * (backwards ? -1.0 : 1.0)
                if target.isFinite, moved > 0.00005 {
                    seek(target)
                    return
                }
            }
        }
        seek(position + (backwards ? -frameDuration : frameDuration))
    }

    func close() {
        revision &+= 1
        playing = false
        available = false
        seeking = false
        source = nil
        stageEnds = []
        readFrameRate?.cancel()
        frameDuration = 1 / 30
        videoTrack = nil
        format = nil
        marker = PlayerMarker()
        if let periodic { player.removeTimeObserver(periodic) }
        periodic = nil
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        notifications.removeAll()
        observations.removeAll()
        player.pause()
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with: nil)
    }

    deinit {
        if let periodic { player.removeTimeObserver(periodic) }
        notifications.forEach { NotificationCenter.default.removeObserver($0) }
        readFrameRate?.cancel()
    }
}

/// An AVPlayerLayer-backed view avoids a second set of system transport
/// controls and keeps SwiftUI hit-testing and overlays in the same rectangle.
struct ReviewMovieLayer: NSViewRepresentable {
    let player: AVPlayer

    final class Surface: NSView {
        override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    }

    func makeNSView(context: Context) -> Surface {
        let surface = Surface()
        surface.wantsLayer = true
        let layer = surface.layer as? AVPlayerLayer
        layer?.videoGravity = .resizeAspect
        if #available(macOS 26, *) { layer?.preferredDynamicRange = .standard }
        layer?.player = player
        return surface
    }

    func updateNSView(_ view: Surface, context: Context) {
        if let layer = view.layer as? AVPlayerLayer, layer.player !== player { layer.player = player }
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        (view.layer as? AVPlayerLayer)?.player = nil
    }
}
