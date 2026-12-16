import AVFoundation

/// A value snapshot, refreshed when the selection or the setting changes.
/// Playback time never creates a new compositor or starts a second decoder.
struct PlayerMarker: Equatable {
    var boxes: [PlayerBox] = []
    var number: String?

    init(boxes: [PlayerBox] = [], number: String? = nil, visible: Bool = true) {
        self.boxes = visible ? boxes : []
        self.number = visible ? number : nil
    }
}

/// Use one presentation pipeline in review, tactical playback and comparison.
/// The compositor receives the native video samples, not a second BGRA tap on
/// the AVPlayerItem. Both the mask and the number use the frame's actual PTS.
struct PlaybackFormat {
    let url: URL
    let id: CMPersistentTrackID
    let size: CGSize
    let transform: CGAffineTransform
    let duration: CMTime
    let rate: Float
    let hdr: Bool

    static func isHDR(transfer: String?) -> Bool {
        transfer == AVVideoTransferFunction_ITU_R_2100_HLG ||
            transfer == AVVideoTransferFunction_SMPTE_ST_2084_PQ
    }

    init(asset: AVAsset, video: AVAssetTrack, sourceURL: URL? = nil) async throws {
        let (size, transform, rate, features, formats) = try await video.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .mediaCharacteristics, .formatDescriptions)
        self.duration = try await asset.load(.duration)
        guard let file = sourceURL ?? (asset as? AVURLAsset)?.url else { throw LocalError("找不到录像位置。") }
        self.url = file
        self.id = video.trackID
        self.size = size
        self.transform = transform
        self.rate = rate
        self.hdr = features.contains(.containsHDRVideo) || formats.contains { description in
            let transfer = CMFormatDescriptionGetExtension(description, extensionKey:
                kCMFormatDescriptionExtension_TransferFunction) as? String
            return Self.isHDR(transfer: transfer)
        }
    }

    func composition(for marker: PlayerMarker) throws -> AVVideoComposition? {
        guard hdr || !marker.boxes.isEmpty else { return nil }
        let render = AVMutableVideoComposition()
        let upright = CGRect(origin:.zero, size:size).applying(transform).standardized.size
        let scale = min(1, 3840/max(1,max(upright.width,upright.height)),2160/max(1,min(upright.width,upright.height)))
        render.renderSize = CGSize(width:max(2,(upright.width*scale/2).rounded()*2),
                                   height:max(2,(upright.height*scale/2).rounded()*2))
        render.frameDuration = CMTime(seconds:1/Double(rate.isFinite && rate > 0 ? rate : 30),preferredTimescale:60_000)
        render.sourceTrackIDForFrameTiming = id
        // Use the SDR conversion for HDR even with invisible markers. Switching
        // markings during playback must not switch the movie's dynamic range.
        if hdr {
            render.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            render.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            render.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }
        let cut = VideoCut(url:url,start:0,end:duration.seconds,boxes:marker.boxes,number:marker.number ?? "")
        render.customVideoCompositorClass = ShiftCompositor.self
        render.instructions = [try VideoCutInstruction(
            timeRange: CMTimeRange(start:.zero,duration:duration), trackID:id,sourceStart:0,
            size:size,transform:transform,cut:cut,marked:!marker.boxes.isEmpty,privacy:false,
            showNumber:marker.number != nil)]
        return render
    }
}
