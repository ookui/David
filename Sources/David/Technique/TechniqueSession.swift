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
        if let cursor = track.makeSampleCursor(presentationTimeStamp: mediaTime(seconds)) {
            let count = cursor.stepInPresentationOrder(byCount: Int64(amount))
            let time = cursor.presentationTimeStamp.seconds
            // A cursor may land just beyond a frame at a rounded presentation timestamp.
            // Only accept a move in the requested direction, within a plausible frame interval.
            let dt = (time - seconds) * (amount < 0 ? -1.0 : 1.0)
            if count != 0, time.isFinite, dt > 0.00001, dt < interval * (Double(abs(amount)) + 0.8) {
                return min(last, max(start, time))
            }
        }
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
            sampleTrack()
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
            self.sampleTrack()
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
        guard seconds.isFinite, let selection = selection(at: seconds) else {
            if pending != nil || snapshot != nil { clearTrace() }
            return
        }
        if !force {
            guard pending == nil, abs((lastRequested ?? -1) - seconds) >= min(interval, 0.04) else { return }
        }
        pending?.cancel()
        if force { snapshot = nil }
        lastRequested = seconds
        let reader = reader, track = subject.review
        pending = Task { [weak self] in
            if force { try? await Task.sleep(for: .milliseconds(55)) }
            guard !Task.isCancelled else { return }
            let result: TechniqueSnapshot
            do {
                result = try await reader.detect(time: seconds, selection: selection, track: track)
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
    private var preparation: Task<Void, Never>?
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
        preparation?.cancel()
        preparing = false
        playing = false
        lanes.forEach { $0.stop() }
    }

    func pause(refresh: Bool = true) {
        ticker?.cancel()
        playing = false
        for lane in lanes {
            lane.player.pause()
            if refresh {
                let time = lane.origin + elapsed
                lane.player.seek(to: mediaTime(time), toleranceBefore: .zero, toleranceAfter: .zero)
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

    func play() {
        guard let primary, span > 0 else { return }
        guard lanes.allSatisfy({ $0.player.currentItem?.status == .readyToPlay }) else {
            error = "录像尚未准备好，请稍后重试。"
            return
        }
        error = nil
        if elapsed >= span - 0.001 { seek(0) }
        ticker?.cancel()
        playing = true
        // Both players use the same host clock, including when the source frame rates differ.
        let rate = Float(rate)
        let host = CMClockGetTime(CMClockGetHostTimeClock()) + mediaTime(0.1)
        for lane in lanes {
            lane.player.setRate(rate, time: mediaTime(lane.origin + elapsed), atHostTime: host)
        }
        ticker = Task { [weak self] in
            var stalled = 0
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

    func prepareAnalysis(record: TechniqueRecord, callback: @escaping (String, [Data], Double) -> Void) {
        guard !preparing, primary != nil else { return }
        pause()
        let time = elapsed, lanes = self.lanes
        guard let primary, primary.selection(at: primary.origin + time) != nil else {
            error = "当前帧无法定位本人，请先跳到已定位的画面。"
            return
        }
        error = nil
        var samples = [time]
        if time >= 0.3 { samples.insert(time - 0.3, at: 0) }
        else if span - time >= 0.3 { samples.append(time + 0.3) }
        let focus = TechniqueFocus(rawValue: record.focus) ?? .posture
        preparing = true
        preparation = Task { [weak self] in
            do {
                var images = [Data]()
                var lines = [String]()
                for (index, lane) in lanes.enumerated() {
                    for second in samples {
                        let absolute = lane.origin + second
                        guard let selection = lane.selection(at: absolute) else { continue }
                        let track = lane.subject.review
                        let framePose = try await lane.reader.detect(time: absolute, selection: selection, track: track)
                        try Task.checkCancellation()
                        guard let body = framePose.pose?.fullBody ?? track.rect(at: absolute) else { continue }
                        let crop = TechniqueSelection.tracked(track.rect(at: absolute) ?? body)
                        let data = try await lane.reader.jpeg(time: absolute, selection: crop)
                        try Task.checkCancellation()
                        images.append(data)
                        var line = "图\(images.count) · \(index == 0 ? "本人" : "对照") · \(TechniqueMath.clock(absolute)) · 仅分析裁切区域中央的球员"
                        let marked = index == 0 ? record.leftAngle : record.rightAngle
                        if let marked, abs(marked.seconds - absolute) < lane.interval / 2,
                           let angle = marked.degrees(aspect: lane.aspect) {
                            line += String(format: " · 手动三点测角 %.1f°", angle)
                        }
                        if framePose.pose != nil { line += " · 二维估测 " + framePose.message }
                        lines.append(line)
                    }
                    if index == 0 && images.isEmpty {
                        self?.preparing = false
                        self?.error = "未识别到目标球员，请定位后再分析。"
                        return
                    }
                }
                if let speed = record.speed, let seconds = record.measuredSeconds {
                    lines.append(String(format: "本人手动计时 %.3f 秒，通过 %@ 米，均速 %.2f 米/秒。", seconds, record.distance, speed))
                }
                if !record.notes.isEmpty { lines.append("用户记录了以下观察。\n" + record.notes) }
                let prompt = """
                请用中文给青少年冰球运动员做一次\(focus.rawValue)复盘。\(focus.question)
                \(lines.joined(separator: "\n"))
                只描述以上画面能验证的动作，分开写观察与推测。对照组仅作动作参考，说明机位和阶段差异。
                二维关节角仅供参考，不从静帧推算力量、冰面距离或真实速度。无法分辨球员或冰球时明确指出。
                给出一条最值得练习的动作、一项适龄练习及下次复看的检查点。
                """
                try Task.checkCancellation()
                self?.preparing = false
                callback(prompt, images, lanes[0].origin + time)
            } catch {
                guard !Task.isCancelled else { return }
                self?.preparing = false
                self?.error = "提取分析画面失败。\(error.localizedDescription)"
            }
        }
    }
}
