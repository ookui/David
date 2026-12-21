import Foundation
import Testing
import AVFoundation
import CoreImage
@testable import David

struct ExportTests {
    @Test func ringTracksSkatesInBothVideoOrientations() {
        for size in [CGSize(width: 1280, height: 720), CGSize(width: 720, height: 1280)] {
            let center = CGPoint(x: 0.65 * size.width, y: 0.92 * size.height)
            func frame(_ playerHeight: CGFloat) -> CGRect {
                SkateRing.bounds.applying(SkateRing.transform(center: center, playerHeight: playerHeight, video: size))
            }
            let ring = frame(120)
            #expect(abs(ring.midX - center.x) < 1e-6)
            #expect(abs(ring.midY - center.y) < 1e-6)
            #expect(ring.width > ring.height)
            #expect(frame(40).width < ring.width)
            #expect(frame(240).width > ring.width)
            let near = CGPoint(x: center.x, y: size.height * 0.1)
            let closer = SkateRing.bounds.applying(SkateRing.transform(center: near, playerHeight: 120, video: size))
            #expect(closer.height > 1.5 * ring.height)
        }
    }

    @Test func ringPassesBehindSkatesAndCrossingPlayers() throws {
        let video = CGRect(x: 0, y: 0, width: 640, height: 360)
        let player = CGRect(x: 0.45, y: 0.30, width: 0.10, height: 0.40)
        let skates = CGPoint(x: 0.5, y: 0.7)
        func bitmap(_ rect: CGRect) -> CGContext? {
            CGContext(data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8,
                      bytesPerRow: 4 * Int(rect.width), space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        let layer = SkateRing.patch(video: video, marker: player, foot: skates) { area in
            guard let scene = bitmap(area) else { return nil }
            scene.translateBy(x: -area.minX, y: -area.minY)
            scene.setFillColor(gray: 0.70, alpha: 1)
            scene.fill(video)
            // Only the far arc is behind this skate. Another player crosses both arcs.
            scene.setFillColor(gray: 0.12, alpha: 1)
            scene.fill(CGRect(x: 310, y: 108, width: 20, height: 70))
            scene.setFillColor(red: 0.15, green: 0.23, blue: 0.86, alpha: 1)
            scene.fill(CGRect(x: 342, y: 68, width: 7, height: 82))
            return scene.makeImage()
        }
        let ring = try #require(layer)
        let view = try #require(bitmap(video))
        view.draw(ring.image, in: ring.extent)
        let bytes = try #require(view.data).assumingMemoryBound(to: UInt8.self)
        func maxAlpha(at x: Int, in rows: Range<Int>) -> UInt8 {
            rows.map { bytes[(view.height - $0 - 1) * view.bytesPerRow + 4*x + 3] }.max() ?? 0
        }
        #expect(maxAlpha(at: 320, in: 108..<135) == 0)
        #expect(maxAlpha(at: 320, in: 80..<108) > 160)
        #expect(maxAlpha(at: 345, in: 80..<135) == 0)
        #expect(maxAlpha(at: 300, in: 108..<135) > 160)
        #expect(maxAlpha(at: 300, in: 80..<108) > 160)
    }

    @Test func invalidRangesAndSourceOverwriteLeaveExistingFilesAlone() async throws {
        let directory = try workDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("keep.mp4")
        let original = Data("original".utf8)
        try original.write(to: url)
        let collision = VideoCut(url: url, start: 0, end: 1, boxes: [], number: "88")
        let invalid = VideoCut(url: directory.appendingPathComponent("other.mov"), start: 1, end: 0, boxes: [], number: "88")
        for cuts in [[], [collision], [invalid]] {
            do {
                try await VideoExporter.export(cuts, to: url, marked: false)
                Issue.record("Expected rejection")
            } catch {
                let saved = try Data(contentsOf: url)
                #expect(saved == original)
            }
        }
    }

    @Test func alreadyCancelledExportCreatesNoFile() async throws {
        let directory = try workDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("cancelled.mp4")
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let segment = VideoCut(url: directory.appendingPathComponent("source.mov"), start: 0, end: 1, boxes: [], number: "88")
            try await VideoExporter.export([segment], to: url, marked: true)
        }
        do {
            try await job.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(files.isEmpty)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func appliesPerClipOrientationAndLooksUpOriginalTimestamp() throws {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 180)
        let source = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 160, height: 180))
            .composited(over: CIImage(color: .blue).cropped(to: rect))
        let sample = PlayerBox(time: 30.5, rect: CGRect(x: 0.4, y: 0.5, width: 0.2, height: 0.3))
        let cut = VideoCut(url: URL(fileURLWithPath: "/test.mov"), start: 30, end: 35, boxes: [sample], number: "88")
        let instruction = try VideoCutInstruction(
            timeRange: CMTimeRange(start: CMTime(value: 10, timescale: 1), duration: CMTime(value: 5, timescale: 1)),
            trackID: 1, sourceStart: 30, size: rect.size,
            transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0), cut: cut, marked: true, privacy: false)
        let renderer = CIContext()
        func still(_ time: Double) throws -> CGImage {
            let image = try instruction.frame(from: source, at: CMTime(seconds: time, preferredTimescale: 30), bounds: rect)
            return try #require(renderer.createCGImage(image, from: rect))
        }
        let marked = try still(10.5)
        let hidden = try still(12.0)
        #expect(pixels(marked, x: 144, y: 90, w: 32, h: 24).contains { $0.g > 150 && $0.b > 150 && $0.r < 165 })
        #expect(!pixels(hidden, x: 144, y: 90, w: 32, h: 24).contains { $0.g > 150 })
        // Center (160, 36) uses the oriented picture, without its side bars.
        #expect(pixels(marked, x: 144, y: 27, w: 32, h: 18).contains { $0.g > 150 && $0.b > 150 && $0.r < 165 })
        #expect(!pixels(marked, x: 158, y: 34, w: 4, h: 4).contains { $0.g > 100 })
        #expect(!pixels(hidden, x: 144, y: 27, w: 32, h: 18).contains { $0.g > 150 })
        #expect(pixels(hidden, x: 160, y: 140).first!.r > 140)
        #expect(pixels(hidden, x: 160, y: 30).first!.b > 140)
        #expect(pixels(hidden, x: 16, y: 45).first!.r < 40)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func torsoHasNumberButNoFootMarker() throws {
        let frame = CGRect(x: 0, y: 0, width: 640, height: 360)
        let source = CIImage(color: .black).cropped(to: frame)
        let sample = PlayerBox(time: 0, rect: CGRect(x: 0.2, y: 0.5, width: 0.1, height: 0.3), upperBodyOnly: true)
        let cut = VideoCut(url: URL(fileURLWithPath: "/test.mov"), start: 0, end: 1, boxes: [sample], number: "88")
        let instruction = try VideoCutInstruction(
            timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1)),
            trackID: 1, sourceStart: 0, size: frame.size,
            transform: .identity, cut: cut, marked: true, privacy: false)
        let image = try instruction.frame(from: source, at: .zero, bounds: frame)
        let marked = try #require(CIContext().createCGImage(image, from: frame))
        #expect(pixels(marked, x: 144, y: 180, w: 32, h: 24).contains { $0.g > 150 })
        #expect(!pixels(marked, x: 120, y: 52, w: 80, h: 40).contains { $0.g > 100 })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func joinsRotatedMovieAndHidesMissingMarker() async throws {
        let directory = try workDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("wide.mov")
        let second = directory.appendingPathComponent("portrait.mov")
        let output = directory.appendingPathComponent("joined.mp4")
        try await makeMovie(first, portrait: false)
        try await makeMovie(second, portrait: true, sound: true)
        let sample = PlayerBox(time: 0.3, rect: CGRect(x: 0.2, y: 0.5, width: 0.1, height: 0.3))
        let cuts = [
            VideoCut(url: first, start: 0.1, end: 0.6, boxes: [sample], number: "88"),
            VideoCut(url: second, start: 0.2, end: 0.7, boxes: [], number: "88")
        ]
        try Data("previous".utf8).write(to: output)
        try await VideoExporter.export(cuts, to: output, marked: true)
        let movie = AVURLAsset(url: output)
        let audio = try await movie.loadTracks(withMediaType: .audio)
        #expect(audio.count == 1)
        let duration = try await movie.load(.duration)
        #expect(abs(duration.seconds - 1) < 0.05)
        let frame = AVAssetImageGenerator(asset: movie)
        frame.requestedTimeToleranceBefore = .zero
        frame.requestedTimeToleranceAfter = .zero
        let a = try await frame.image(at: CMTime(value: 2, timescale: 10)).image
        let b = try await frame.image(at: CMTime(value: 7, timescale: 10)).image
        #expect(a.width == 320 && a.height == 180)
        // The cyan label belongs over the head, never on the second cut.
        #expect(pixels(a, x: 64, y: 90, w: 32, h: 24).contains { $0.g > 150 && $0.b > 150 && $0.r < 165 })
        #expect(!pixels(b, x: 64, y: 90, w: 32, h: 24).contains { $0.g > 150 })
        #expect(pixels(a, x: 60, y: 26, w: 40, h: 20).contains { $0.g > 140 && $0.b > 140 && $0.r < 175 })
        #expect(!pixels(b, x: 60, y: 26, w: 40, h: 20).contains { $0.g > 140 })
        // A clockwise-rotated movie should have red on top, blue underneath
        // and letterboxing at the sides. Sampling here uses Core Image axes.
        #expect(pixels(b, x: 160, y: 140).first!.r > 140)
        #expect(pixels(b, x: 160, y: 30).first!.b > 140)
        #expect(pixels(b, x: 16, y: 45).first!.r < 40)
        let clean = directory.appendingPathComponent("clean.mp4")
        try await VideoExporter.export([cuts[0]], to: clean, marked: false, blurFaces: true)
        let still = try await AVAssetImageGenerator(asset: AVURLAsset(url: clean)).image(at: CMTime(value: 2, timescale: 10)).image
        #expect(!pixels(still, x: 64, y: 90, w: 32, h: 24).contains { $0.g > 150 })
        #expect(!pixels(still, x: 60, y: 26, w: 40, h: 20).contains { $0.g > 140 })
    }

    private func workDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func pixels(_ frame: CGImage, x: Int, y: Int, w: Int = 1, h: Int = 1) -> [(r: UInt8, g: UInt8, b: UInt8)] {
        var data = [UInt8](repeating: 0, count: 4 * w * h)
        CIContext().render(CIImage(cgImage: frame), toBitmap: &data, rowBytes: w * 4,
                           bounds: CGRect(x: x, y: y, width: w, height: h),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return stride(from: 0, to: data.count, by: 4).map { (data[$0], data[$0 + 1], data[$0 + 2]) }
    }

    func makeMovie(_ url: URL, portrait: Bool, sound: Bool = false, longFrame: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        if portrait { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        writer.add(input)
        var soundInput: AVAssetWriterInput?
        if sound {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: nil)
            writer.add(audio)
            soundInput = audio
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        if let soundInput {
            let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
            buffer.frameLength = 16_000
            let data = try #require(buffer.int16ChannelData?.pointee)
            for index in 0..<16_000 { data[index] = Int16(1000 * sin(Double(index) * 0.2)) }
            var sample: CMSampleBuffer?
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 16_000),
                                            presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
            var bytes = 2
            let status = CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false,
                makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription, sampleCount: 16_000,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &bytes,
                sampleBufferOut: &sample)
            try #require(status == noErr)
            let pcm = try #require(sample)
            let copied = CMSampleBufferSetDataBufferFromAudioBufferList(pcm, blockBufferAllocator: nil,
                blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList)
            try #require(copied == noErr)
            try #require(CMSampleBufferSetDataReady(pcm) == noErr)
            guard soundInput.append(pcm) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            soundInput.markAsFinished()
        }
        let pool = try #require(adaptor.pixelBufferPool)
        for i in 0..<30 {
            let limit = Date().addingTimeInterval(5)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < limit else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            var pixel: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel)
            let buffer = try #require(pixel)
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!
            for row in 0..<180 {
                let line = base.advanced(by: row * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
                for x in 0..<320 { line[x] = x < 160 ? 0xffff0000 : 0xff0000ff }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let tick = longFrame && i >= 10 ? i + 5 : i
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(tick), timescale: 30))
            else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
