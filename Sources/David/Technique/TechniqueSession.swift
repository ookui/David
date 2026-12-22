import AVFoundation
import SwiftUI

private func mediaTime(_ seconds: Double) -> CMTime {
    CMTime(seconds: seconds, preferredTimescale: 60_000)
}

@MainActor
final class TechniqueLane: ObservableObject {
    let clip: TechniqueClip
    let player: AVPlayer
    private let format: PlaybackFormat
    private let track: AVAssetTrack
    let reader: TechniqueReader
    let aspect: Double
    let start: Double
    let last: Double
    let interval: Double
    @Published private(set) var subject: TechniqueSubject
    @Published private(set) var summary = TechniqueSummary()
    @Published private(set) var finding = false
    private var scan: Task<Void, Never>?
    private var follow: Task<Void, Never>?
    var origin: Double
    @Published var snapshot: TechniqueSnapshot?
    private var pending: Task<Void, Never>?
    private var lastRequested: Double?
    var showJoints = false
    var showDetail = true

    init(clip: TechniqueClip, offset: Double, manual: TechniqueTarget?) async throws {
        let asset = try await AnalysisMedia.asset(clip.url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw TechniqueFailure.noVideo
        }
        let duration = try await asset.load(.duration).seconds
        let (size, transform, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let displayed = size.applying(transform)
        guard duration.isFinite, duration > 0, abs(displayed.width) > 0, abs(displayed.height) > 0
        else { throw TechniqueFailure.noVideo }
        let first = max(0, clip.start), end = min(duration, clip.end)
        guard first < end else { throw TechniqueFailure.emptyRange }
        self.clip = clip
        self.track = track
        self.subject = TechniqueSubject(boxes: clip.boxes, manual: manual)
        self.aspect = abs(displayed.width / displayed.height)
        self.interval = fps > 0 ? 1 / Double(fps) : 1 / 30
        self.start = first
        self.last = max(first, end - 0.001)
        self.origin = min(max(first + offset, first), last)
        self.reader = TechniqueReader(asset: asset)
        let item = AVPlayerItem(asset: asset)
        let format = try await PlaybackFormat(asset:asset,video:track,sourceURL:clip.url)
        self.format = format
        let visible = UserDefaults.standard.object(forKey:"David.showPlayerMarkers") as? Bool ?? true
        item.videoComposition = try format.composition(for:PlayerMarker(boxes:clip.boxes,
            number:clip.number.isEmpty ? nil : clip.number,visible:visible))
        item.forwardPlaybackEndTime = mediaTime(end)
        self.player = AVPlayer(playerItem: item)
        self.player.automaticallyWaitsToMinimizeStalling = false
        self.player.isMuted = true
    }

    func stepped(from seconds: Double, by amount: Int) -> Double {
        if let time = track.neighbour(of: seconds, by: amount) { return min(last, max(start, time)) }
        return min(last, max(start, seconds + Double(amount) * interval))
    }

    func updateMarker(_ marker: PlayerMarker) {
        do { player.currentItem?.videoComposition = try format.composition(for:marker) }
        catch { snapshot = TechniqueSnapshot(pose:nil,message:error.localizedDescription,seconds:player.currentTime().seconds) }
    }

    func select(_ target: TechniqueTarget?) {
        guard !subject.inherited else { return }
        stop()
        subject = TechniqueSubject(boxes: [], manual: target)
        summary = TechniqueSummary()
        startAnalysis()
    }

    func startAnalysis() {
        if let target = subject.manual, subject.review.boxes.isEmpty {
            trackFromTap(target)
        } else {
            // Angle statistics are no longer shown, so no background pose sampling.
        }
    }

    /// Standalone comparison footage has no match track. Start with the
    /// explicitly chosen body only, then apply the same tracker as playback.
    private func trackFromTap(_ target: TechniqueTarget) {
        guard (start...last).contains(target.seconds) else { return }
        let url = clip.url, start = start, last = last, reader = reader
        finding = true
        follow = Task { [weak self] in
            defer { if !Task.isCancelled { self?.finding = false } }
            guard let first = try? await reader.detect(time: target.seconds, selection: .manual(target.point)),
                  let box = first.pose?.fullBody, !Task.isCancelled else { return }
            let seed = PlayerBox(time: target.seconds, rect: box, selected: true)
            var frames = [seed]
            for end in [max(start, seed.time-12), min(last, seed.time+12)] where abs(end-seed.time) > 0.05 {
                if let more = try? await ShiftDetector.track(url: url, seed: seed, end: end) {
                    frames += more.filter { abs($0.time-seed.time) > 0.001 }
                }
                guard !Task.isCancelled else { return }
            }
            guard let self, !Task.isCancelled else { return }
            self.clearTrace()
            self.subject = TechniqueSubject(boxes: [], manual: target, local: ShiftDetector.continuousRuns(frames))
            self.refresh(at: self.player.currentTime().seconds, force: true)
        }
    }

    private func sampleTrack() {
        let times = subject.sampleTimes(in: start...last)
        guard !times.isEmpty else { return }
        summary = TechniqueSummary(total: times.count)
        guard let asset = player.currentItem?.asset else { return }
        let track = subject.review
        scan = Task(priority: .utility) { [weak self] in
            let sampler = TechniqueReader(asset: asset)
            for time in times {
                guard !Task.isCancelled, let rect = track.rect(at: time) else { return }
                let frame = try? await sampler.detect(time: time, selection: .tracked(rect), track: track)
                guard !Task.isCancelled, let self else { return }
                if let frame, frame.pose != nil { self.summary.poses.append(frame) }
                self.summary.processed += 1
            }
        }
    }

    func selection(at time: Double) -> TechniqueSelection? {
        subject.selection(at: time, interval: interval)
    }

    func clearTrace() {
        pending?.cancel()
        pending = nil
        lastRequested = nil
        snapshot = nil
    }

    func refresh(at seconds: Double, force: Bool) {
        // A detail crop is only displayed when paused. Avoid running a pose
        // detector during playback when the skeleton overlay is disabled.
        guard showJoints || (showDetail && force),
              seconds.isFinite, let selection = selection(at: seconds) else {
            if pending != nil || snapshot != nil { clearTrace() }
            return
        }
        if !force {
            guard pending == nil, abs((lastRequested ?? -1) - seconds) >= min(interval, 0.04) else { return }
        }
        pending?.cancel()
        if force { snapshot = nil }
        lastRequested = seconds
        let reader = reader, track = subject.review, joints = showJoints
        pending = Task { [weak self] in
            if force { try? await Task.sleep(for: .milliseconds(55)) }
            guard !Task.isCancelled else { return }
            let result: TechniqueSnapshot
            do {
                result = try await reader.detect(time: seconds, selection: selection, track: track, joints: joints)
            } catch {
                result = TechniqueSnapshot(pose: nil, message: "此帧无法分析", seconds: seconds)
            }
            guard let self, !Task.isCancelled else { return }
            self.snapshot = result
            self.pending = nil
        }
    }

    func stop() {
        scan?.cancel()
        follow?.cancel()
        finding = false
        player.pause()
        clearTrace()
    }
}

@MainActor
final class TechniqueSession: ObservableObject {
    @Published var primary: TechniqueLane?
    @Published var reference: TechniqueLane?
    @Published var elapsed: Double = 0
    @Published var playing = false
    @Published var rate: Double = 0.5
    @Published var error: String?
    @Published var preparing = false
    private var ticker: Task<Void, Never>?
    private var starter: Task<Void, Never>?
    private var preparation: Task<Void, Never>?
    private var joints = false
    private var detail = true

    func overlays(joints: Bool, detail: Bool) {
        self.joints = joints
        self.detail = detail
        for lane in lanes {
            lane.showJoints = joints
            lane.showDetail = detail
            lane.clearTrace()
            if !playing { lane.refresh(at: lane.origin + elapsed, force: true) }
        }
    }
    var lanes: [TechniqueLane] { [primary, reference].compactMap { $0 } }
    var span: Double { lanes.map { $0.last - $0.origin }.min() ?? 0 }

    func load(clip: TechniqueClip, reference: TechniqueClip?, record: TechniqueRecord) async {
        close()
        primary = nil
        self.reference = nil
        elapsed = 0
        error = nil
        do {
            let left = try await TechniqueLane(clip: clip, offset: record.leftOffset, manual: record.leftTarget)
            var right: TechniqueLane?
            var warning: String?
            if let reference {
                do {
                    right = try await TechniqueLane(clip: reference, offset: record.rightOffset, manual: record.rightTarget)
                } catch {
                    warning = "对照录像无法打开，请重新选择。\(error.localizedDescription)"
                }
            } else if record.referenceID != nil {
                warning = "对照片段已移除，请重新选择。"
            }
            try Task.checkCancellation()
            primary = left
            self.reference = right
            error = warning
            for lane in lanes {
                lane.showJoints = joints
                lane.showDetail = detail
            }
            let anchor = left.subject.firstAnchor(in: left.origin...left.last)
            let initial = right == nil && record.leftOffset == 0 ? (anchor ?? left.origin) - left.origin : 0
            seek(initial)
            left.startAnalysis()
            right?.startAnalysis()
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func close() {
        ticker?.cancel()
        starter?.cancel()
        preparation?.cancel()
        preparing = false
        playing = false
        lanes.forEach { $0.stop() }
    }

    func pause(refresh: Bool = true) {
        ticker?.cancel()
        starter?.cancel()
        playing = false
        for lane in lanes {
            lane.player.pause()
            if refresh {
                let time = lane.origin + elapsed
                lane.player.currentItem?.cancelPendingSeeks()
                lane.player.seek(to: ShiftDetector.frameTime(time), toleranceBefore: .zero, toleranceAfter: .zero)
                lane.refresh(at: time, force: true)
            }
        }
    }

    func seek(_ time: Double) {
        let value = min(max(0, time), span)
        if abs(value - elapsed) > 0.45 { lanes.forEach { $0.clearTrace() } }
        elapsed = value
        pause()
    }

    func step(_ direction: Int) {
        guard let primary else { return }
        let next = primary.stepped(from: primary.origin + elapsed, by: direction)
        seek(next - primary.origin)
    }

    func align(_ lane: TechniqueLane, to time: Double) {
        lane.origin = min(max(time, lane.start), lane.last)
        lane.clearTrace()
        seek(0)
    }

    /// Resume from the paused frame. The pause leaves an exact seek and a
    /// close-up decode in flight; starting the clock on top of them froze the
    /// picture while the timeline kept counting. Finish the seek, preroll,
    /// then start every lane on one host time.
    func play() {
        guard let primary, span > 0 else { return }
        guard lanes.allSatisfy({ $0.player.currentItem?.status == .readyToPlay }) else {
            error = "录像尚未准备好，请稍后重试。"
            return
        }
        error = nil
        if elapsed >= span - 0.001 { seek(0) }
        ticker?.cancel()
        starter?.cancel()
        playing = true
        let rate = Float(rate)
        let lanes = self.lanes
        let from = elapsed
        for lane in lanes { lane.clearTrace() }
        starter = Task { [weak self] in
            for lane in lanes {
                lane.player.pause()
                lane.player.currentItem?.cancelPendingSeeks()
                _ = await lane.player.seek(to: mediaTime(lane.origin + from), toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled else { return }
            }
            for lane in lanes where lane.player.status == .readyToPlay {
                _ = await lane.player.preroll(atRate: rate)
                guard !Task.isCancelled else { return }
            }
            guard let self, self.playing, !Task.isCancelled else { return }
            // Both players use the same host clock, including when the source frame rates differ.
            let host = CMClockGetTime(CMClockGetHostTimeClock()) + mediaTime(0.05)
            for lane in lanes {
                lane.player.setRate(rate, time: .invalid, atHostTime: host)
            }
            self.runTicker(primary: primary, rate: rate)
        }
    }

    private func runTicker(primary: TechniqueLane, rate: Float) {
        ticker = Task { [weak self] in
            var stalled = 0
            var restarted = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, self.playing, !Task.isCancelled else { return }
                let delta = primary.player.currentTime().seconds - primary.origin
                guard delta.isFinite else { continue }
                if delta >= self.span - 0.002 || (primary.player.rate == 0 && delta > self.span - primary.interval) {
                    self.seek(self.span)
                    return
                }
                stalled = abs(delta - self.elapsed) < 0.0001 ? stalled + 1 : 0
                // One quiet restart before reporting a failure: a decoder
                // that was busy with the close-up can miss the host time.
                if stalled == 15 && !restarted {
                    restarted = true
                    for lane in self.lanes { lane.player.playImmediately(atRate: rate) }
                }
                if stalled > 75 || primary.player.status == .failed || self.reference?.player.status == .failed {
                    self.pause()
                    self.error = "播放中断，请检查录像能否正常播放。"
                    return
                }
                self.elapsed = min(self.span, max(0, delta))
                if let other = self.reference,
                   abs(other.player.currentTime().seconds - other.origin - self.elapsed) > 0.12 {
                    _ = await other.player.seek(to: mediaTime(other.origin + self.elapsed), toleranceBefore: .zero, toleranceAfter: .zero)
                    guard !Task.isCancelled else { return }
                    other.player.playImmediately(atRate: rate)
                }
                for lane in self.lanes {
                    lane.refresh(at: lane.origin + self.elapsed, force: false)
                }
            }
        }
    }

    /// Sample around the paused frame, densely around the instant of contact.
    /// A missing comparison target must never be counted as evidence for the child.
    func prepareFrames(callback: @escaping ([TechniqueFrame], Double) -> Void) {
        guard !preparing, let primary else { return }
        pause()
        let time = elapsed, lanes = self.lanes, span = self.span
        let anchor = primary.origin + time
        guard primary.selection(at: anchor) != nil else {
            error = "此刻没有完整的目标球员定位，请移到能看清本人和冰刀的位置。"
            return
        }
        error = nil
        preparing = true
        preparation = Task { [weak self] in
            defer { if !Task.isCancelled { self?.preparing = false } }
            do {
                var frames = [TechniqueFrame]()
                for (index, lane) in lanes.enumerated() {
                    let center = lane.origin + time
                    let limits = lane.origin...(lane.origin + span)
                    var samples = [TechniqueFrame]()
                    let subject = lane.subject
                    if let window = subject.movementWindow(at: center, in: limits) {
                        let times = TechniqueSubject.frameTimes(around: center, in: window, reference: index > 0)
                        for absolute in times {
                            try Task.checkCancellation()
                            guard let frame = try? await lane.reader.actionFrame(time: absolute,
                                track: subject.review, reference: index > 0),
                                frame.seconds >= window.lowerBound - min(0.045,lane.interval),
                                frame.seconds <= window.upperBound + 0.001,
                                frame.seconds > (samples.last?.seconds ?? -.infinity) + 0.001 else { continue }
                            samples.append(frame)
                        }
                    }
                    try Task.checkCancellation()
                    if index == 0 {
                        guard samples.count >= 3, let first = samples.first, let last = samples.last,
                              last.seconds - first.seconds >= 0.19,
                              samples.contains(where:{ abs($0.seconds - anchor) <= max(0.045,lane.interval) }) else {
                            self?.error = "当前动作的连续画面不足。请移到一段没有遮挡、能看到本人完整动作的位置。"
                            return
                        }
                    }
                    if index == 0 || samples.count >= 2 { frames += samples }
                }
                try Task.checkCancellation()
                callback(frames, anchor)
            } catch {
                if !Task.isCancelled { self?.error = "提取分析画面失败。\(error.localizedDescription)" }
            }
        }
    }
}
