import AVFoundation

extension AVAssetTrack {
    /// Presentation time of the neighbouring frame, or nil past either end.
    /// Encoded clips start their samples a few frames late and hide that delay
    /// with an edit, so cursor times are shifted against the player's clock.
    /// Without the shift, the first step in a saved clip skipped two frames.
    func neighbour(of seconds: Double, by amount: Int) -> Double? {
        let first = makeSampleCursorAtFirstSampleInDecodeOrder()?.presentationTimeStamp.seconds ?? 0
        let delay = first.isFinite && first > 0 && first < 0.5 && timeRange.start.seconds < 0.001 ? first : 0
        guard let cursor = makeSampleCursor(presentationTimeStamp: ShiftDetector.frameTime(seconds + delay)) else { return nil }
        // The player and the track can round differently. Skip a repeated
        // timestamp, but accept a long frame in variable-frame-rate footage.
        for _ in 0..<3 {
            guard cursor.stepInPresentationOrder(byCount: Int64(amount)) != 0 else { return nil }
            let time = cursor.presentationTimeStamp.seconds - delay
            if time.isFinite, (time - seconds) * (amount < 0 ? -1 : 1) > 0.00005 { return time }
        }
        return nil
    }
}
