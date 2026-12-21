import AVFoundation

extension ShiftDetector {
    /// Two confident positions restrict the search in a crossing. On longer
    /// gaps use overlapping crops to resolve small players in the distance.
    /// No projection is ever returned as a position.
    static func observedGap(in movie: AVAsset, left: PlayerBox, right: PlayerBox,
                            number: String, color: JerseyColor, profile: SkaterKitProfile,
                            wide: Bool) async throws -> [PlayerBox] {
        let span = right.time - left.time
        guard let hue = profile.helmetColour, span >= 0.35, span <= (wide ? 36 : 5.5),
              left.upperBodyOnly != true, right.upperBodyOnly != true else { return [] }
        let step = wide ? 0.5 : 1.0/12
        let start = wide ? (left.time * 2).rounded(.up) / 2 : left.time + step
        let a = left.rect, b = right.rect
        var observations = [PlayerBox]()
        try await read(movie: movie, from: start, to: right.time - 0.04, step: step, resolution: 1920,
                       progress: { _ in }) { image, time in
            guard time > left.time + 0.04, time < right.time - 0.04 else { return true }
            let f = (time - left.time)/span
            let cx = a.midX + (b.midX - a.midX) * f, cy = a.midY + (b.midY - a.midY) * f
            let bodyHeight = a.height + (b.height - a.height) * f
            var windows = [CGRect]()
            if wide {
                let y = max(0, min(0.61, (cy * 4).rounded() / 4 - 0.155))
                for x in stride(from: 0.0, to: 0.95, by: 0.2) {
                    windows.append(CGRect(x: x, y: y, width: 0.25, height: 0.39))
                }
            } else {
                for w in [max(0.29, bodyHeight * 3.5), max(0.185, bodyHeight * 2.3)] {
                    windows.append(CGRect(x: cx - w/2, y: cy - w*0.57, width: w, height: w*1.14))
                }
            }
            var ranked = [(rect: CGRect, score: Double)]()
            for window in windows {
                for body in people(in: window, image: image, upperBodyOnly: false) {
                    if !wide {
                        // During a pan the speed may change rapidly, while
                        // skaters standing by the net lie outside the path.
                        let pad = 2 * max(a.width,b.width)
                        guard body.midX >= min(a.midX,b.midX) - pad, body.midX <= max(a.midX,b.midX) + pad,
                              abs(body.midY - cy) < 0.43 * bodyHeight,
                              (0.65...1.45).contains(body.height / bodyHeight) else { continue }
                    }
                    guard let kit = SkaterKit.sample(image, rect: body), kit.hasHelmet(hue),
                          !profile.contradicts(kit), let score = profile.similarity(to: kit), score >= 0.78,
                          profile.distinctiveMatch(to: kit), !wide || profile.confirmsEquipment(kit) || score >= 0.81,
                          JerseyRegion.isPlayer(image, rect: body), !RefereeUniform.matches(image, rect: body)
                    else { continue }
                    ranked.append((body, score))
                }
            }
            guard let best = ranked.max(by: { $0.score < $1.score }),
                  !ranked.contains(where: { best.score - $0.score < 0.05 && overlap(best.rect, $0.rect) < 0.35 })
            else { return true }
            var conflict = false
            _ = try? recognizeJerseys(in: image, people: [best.rect], at: time, number: number, color: color,
                                      otherNumber: { _ in conflict = true })
            if !conflict { observations.append(PlayerBox(time: time, rect: best.rect, confidence: 0.69)) }
            return true
        }
        return MotionContinuity.supported(observations, cadence: step)
    }
}

extension ShiftDetector {
    /// Check short, unanchored runs after an occlusion in either direction.
    /// Sample the run at several instants so a foreground skate in one
    /// frame cannot erase a track. Never trim a click or a jersey reading.
    static func verifyResumptions(in movie: AVAsset, boxes: [PlayerBox],
                                  profile: SkaterKitProfile) async throws -> [PlayerBox] {
        guard boxes.count >= 5, !profile.isEmpty else { return boxes }
        var cuts = [0]
        for i in 1..<boxes.count where boxes[i].time - boxes[i-1].time >= 0.35 { cuts.append(i) }
        guard cuts.count > 1 else { return boxes }
        cuts.append(boxes.count)
        let reader = AVAssetImageGenerator(asset: movie)
        reader.maximumSize = CGSize(width: 1920, height: 1080)
        reader.appliesPreferredTrackTransform = true
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        var result = [PlayerBox]()
        for (lo, hi) in zip(cuts, cuts.dropFirst()) {
            let run = boxes[lo..<hi]
            if run.count >= 5, boxes[hi-1].time - boxes[lo].time <= 5,
               !run.contains(where: { $0.selected == true || $0.numberSeen || $0.upperBodyOnly == true }) {
                var kits = [SkaterKit]()
                for n in 0..<5 {
                    try Task.checkCancellation()
                    let p = boxes[lo + (2*n+1) * run.count / 10]
                    let time = CMTime(seconds: p.time, preferredTimescale: 60_000)
                    if let frame = try? await reader.image(at: time),
                       let kit = SkaterKit.sample(frame.image, rect: p.rect) { kits.append(kit) }
                }
                if profile.conflictingStripes(kits) { continue }
            }
            result.append(contentsOf: run)
        }
        try Task.checkCancellation()
        return result
    }
}
