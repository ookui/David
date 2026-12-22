import Foundation

/// Store image-space observations once. Changing calibration must not require
/// running the detector again. Original clips may have no tracking cache.
struct DetectedPlayers: Codable, Equatable {
    var start: Double
    var end: Double
    var color: JerseyColor
    var focus: [PlayerBox]
    var tokens: [RinkToken]
    // Older libraries did not check the ice under the skates or compare
    // shirts against the selected player. Keep those IDs for edit matching
    // after a rescan, but never display the stale roster as a new formation.
    // Version 4 keeps lost skaters longer, follows faster pans, finds
    // distant skaters and joins fragments of one path; older caches are
    // scanned again once. Version 5 looks again, closely, where a known
    // skater went missing. Version 6 follows skaters behind other players
    // between two sightings. Version 7 searches smaller windows, keeps
    // sprinting skaters, those beside our player and those cut off below.
    static let detectorVersion = 8
    var version: Int? = Self.detectorVersion

    func matches(start: Double, end: Double, color: JerseyColor, boxes: [PlayerBox]) -> Bool {
        version == Self.detectorVersion && start >= self.start && end <= self.end && self.color == color && focus == boxes
    }
}

extension RinkBoard {
    /// Do not rescale the scene when adding a suggestion, editing a token
    /// or moving a player in a simulation.
    func cameraViewport(boxes: [PlayerBox], start: Double, end: Double, color: JerseyColor) -> CGRect {
        guard start <= end else { return ShiftDetector.unit }
        let detected = self.detected?.matches(start:start,end:end,color:color,boxes:boxes) == true
            ? self.detected?.tokens ?? [] : []
        let players = detected.map { player in
            var token = player
            token.samples.removeAll { $0.time < start || $0.time > end }
            return token
        }
        let feet = ReviewTrack(boxes:boxes).skateObservations(in:start...end)
            .map { CGPoint(x:$0.rect.midX,y:$0.rect.maxY) }
        return RinkPlay(tokens:players).viewport(also:feet)
    }

    /// Coexist with hand placed tokens, allowing a user to correct, hide
    /// or reclassify a detector track. Never copy detected samples into edits.
    func combined(_ tracked: [RinkToken], with edits: RinkPlay) -> RinkPlay {
        var scene = edits
        for var token in tracked where !token.samples.isEmpty {
            if let index = scene.tokens.firstIndex(where: { $0.id == token.id }) {
                let manual = scene.tokens.remove(at: index)
                token.role = manual.role
                if let keeper = manual.keeper { token.keeper = keeper }
                let custom = manual.samples.sorted { $0.time < $1.time }
                token.samples.removeAll { sample in
                    guard let last = custom.last(where: { $0.time <= sample.time }) else { return false }
                    return last.point == nil || sample.time - last.time < 0.24
                }
                token.samples += custom
                token.samples.sort { $0.time < $1.time }
            }
            scene.tokens.append(token)
        }
        return scene
    }

    func synchronizedPlay(boxes: [PlayerBox], start: Double, end: Double,
                          color: JerseyColor, imageSpace: Bool) -> RinkPlay {
        let team = detected?.matches(start:start,end:end,color:color,boxes:boxes) == true
            ? detected?.tokens ?? [] : []
        var hero = RinkToken(role: .focus)
        guard start <= end else { return RinkPlay() }
        hero.samples = TrackSmoothing.smoothed(ReviewTrack(boxes:boxes).skateObservations(in:start...end).map { b in
            RinkSample(time:b.time,point:CGPoint(x:b.rect.midX,y:b.rect.maxY),
                       knownNumber:b.numberSeen, detected:true, breakBefore:b.breakBefore)
        }, role:.focus)
        let all = team.map { token in
            var smooth = token
            smooth.samples = TrackSmoothing.smoothed(token.samples, role:token.role)
            return smooth
        } + [hero]
        let registrations = calibrations.sorted { $0.time < $1.time }
        var tracked: [RinkToken] = []
        for var token in all {
            let samples = token.samples.filter { $0.time >= start && $0.time <= end }
            if imageSpace {
                token.samples = samples.map { point in
                    var s = point
                    s.detected = true
                    return s
                }
            } else {
                token.samples = []
                for (i, setup) in registrations.enumerated() {
                    guard let transform = setup.transform else { continue }
                    let boundary = i+1 < registrations.count ? registrations[i+1].time : end+0.001
                    let until = min(boundary, setup.fixed ? end+0.001 : setup.time+0.001)
                    let visible: [RinkSample]
                    if setup.fixed {
                        visible = samples.filter { $0.time >= setup.time && $0.time < until }
                    } else if token.role == .focus {
                        // Check the original track before reducing it to a single
                        // frame. Otherwise a break after this sample is lost.
                        if let prior = hero.position(at:setup.time,proposed:false,causal:true),
                           setup.time - prior.time <= prior.hold(for:.focus) {
                            visible = [prior]
                        } else { visible = [] }
                    } else if let prior = samples.last(where: { $0.time <= setup.time }),
                              setup.time - prior.time <= 0.17 {
                        visible = [prior]
                    } else { visible = [] }
                    for var s in visible {
                        guard let position = s.point, let ice = transform.project(position), Self.onSurface(ice) else { continue }
                        if !setup.fixed { s.time = setup.time }
                        s.point = ice
                        s.registration = setup.id
                        s.through = until
                        s.detected = true
                        token.samples.append(s)
                    }
                }
            }
            tracked.append(token)
        }
        return combined(tracked, with:imageSpace ? imageEdits ?? RinkPlay() : actual)
    }
}

extension RinkPlay {
    /// A stable, labelled crop of the action, independent of playback time.
    /// The view stretches the depth axis to separate players near the boards.
    func viewport(also extra: [CGPoint] = []) -> CGRect {
        let positions = tokens.flatMap { $0.samples.compactMap(\.point) } + arrows.flatMap(\.path) + extra
        guard !positions.isEmpty else { return ShiftDetector.unit }
        let xs = positions.map(\.x), ys = positions.map(\.y)
        func bounds(_ coords: [CGFloat], span: CGFloat) -> (CGFloat,CGFloat) {
            let lo = coords.min() ?? 0, hi = coords.max() ?? 1
            let length = min(1,max(span,(hi-lo)*1.15))
            return (max(0,min(1-length,(lo+hi-length)/2)),length)
        }
        let (x,w) = bounds(xs,span:0.40), (y,h) = bounds(ys,span:0.18)
        return CGRect(x:x,y:y,width:w,height:h)
    }
}

/// Box bottoms jump with every stride, stick and partial occlusion. Fit a
/// local straight line through each continuous run (weighted by time) and
/// keep its value at the sample. Straight skating is unchanged, the ends of
/// a run are not pulled inwards, and a break or camera cut is never crossed.
enum TrackSmoothing {
    static func smoothed(_ samples: [RinkSample], role: RinkRole) -> [RinkSample] {
        guard samples.count >= 3, role != .puck else { return samples }
        let sigma = role == .focus ? 0.10 : 0.20
        var runs: [Range<Int>] = []
        var begin = 0
        for i in 1..<samples.count {
            let a = samples[i-1], b = samples[i], gap = b.time - a.time
            if b.breakBefore == true || a.point == nil || b.point == nil || a.detected != true || b.detected != true
                || a.registration != b.registration || gap <= 0 || gap > min(0.6, a.maxGap(for:role) + 1e-6) {
                runs.append(begin..<i)
                begin = i
            }
        }
        runs.append(begin..<samples.count)
        var result = samples
        for run in runs where run.count >= 3 {
            for i in run {
                let t0 = samples[i].time
                var sw = 0.0, st = 0.0, stt = 0.0, sx = 0.0, sy = 0.0, stx = 0.0, sty = 0.0
                for j in run {
                    let dt = samples[j].time - t0
                    guard abs(dt) <= 2.5*sigma, let p = samples[j].point else { continue }
                    let w = exp(-dt*dt / (2*sigma*sigma))
                    sw += w; st += w*dt; stt += w*dt*dt
                    sx += w*p.x; sy += w*p.y; stx += w*dt*p.x; sty += w*dt*p.y
                }
                guard sw > 0 else { continue }
                let det = sw*stt - st*st
                let x = det > 1e-9 ? (stt*sx - st*stx)/det : sx/sw
                let y = det > 1e-9 ? (stt*sy - st*sty)/det : sy/sw
                guard x.isFinite, y.isFinite else { continue }
                result[i].point = CGPoint(x:x, y:y)
            }
        }
        return result
    }
}
