import Testing
import Foundation
import CoreGraphics
@testable import David

@Suite("上冰识别与定位")
struct DetectionTests {
    @Test func numberMustBeIsolated() {
        #expect(ShiftDetector.jerseyNumber("  #８８ ") == "88")
        #expect(ShiftDetector.jerseyNumber("08") == "08")
        #expect(ShiftDetector.jerseyNumber("88:00") == nil)
        #expect(ShiftDetector.jerseyNumber("B8") == nil)
        #expect(ShiftDetector.jerseyNumber("8-8") == nil)
        #expect(ShiftDetector.jerseyNumber("2017") == nil)
        #expect(ShiftDetector.jerseyNumber("") == nil)
    }

    @Test func uniformColorsAndOcclusion() throws {
        let context = try #require(CGContext(data: nil, width: 100, height: 100,
            bitsPerComponent: 8, bytesPerRow: 400, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.68, green: 0.07, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 42, y: 25, width: 16, height: 50))
        let image = try #require(context.makeImage())
        #expect(try ShiftDetector.colorCoverage(in: image, color: .red) > 0.67)
        #expect(try ShiftDetector.colorCoverage(in: image, color: .white) < 0.30)
        #expect(try ShiftDetector.colorCoverage(in: image, color: .blue) == 0)
        #expect(JerseyColor.blue.matches(red: 0.07, green: 0.11, blue: 0.24))
        #expect(JerseyColor.black.matches(red: 0.05, green: 0.04, blue: 0.07))
        #expect(!JerseyColor.white.matches(red: 0.06, green: 0.1, blue: 0.18))
        #expect(JerseyColor.any.matches(red: 0, green: 0, blue: 0))
        let result = try ShiftDetector.recognizeJerseys(in: image, people: [ShiftDetector.unit],
                                                        at: 3, number: "88", color: .blue)
        #expect(result == nil)
    }

    @Test func mergeAndClip() throws {
        let boxes = [38, 1, 6, 16, 31].map {
            PlayerBox(time: Double($0), rect: ShiftDetector.unit, confidence: 0.75, numberSeen: true)
        }
        let groups = ShiftDetector.shifts(from: boxes, duration: 39, interval: 1, padding: 5)
        try #require(groups.count == 2)
        #expect(groups[0].start == 0)
        #expect(groups[0].end == 21)
        #expect(groups[0].boxes.map(\.time) == [1, 6, 16])
        #expect(groups[1].start == 26)
        #expect(groups[1].end == 39)
        #expect(groups[0].confidence == 0.75)
        #expect(ShiftDetector.shifts(from: [], duration: 9, interval: 1, padding: 5).isEmpty)
    }

    @Test func normalizedCoordinates() {
        let upright = CGRect(x: 0.1, y: 0.125, width: 0.21, height: 0.25)
        let vision = ShiftDetector.flipY(upright)
        #expect(vision.minY == 0.625)
        #expect(ShiftDetector.flipY(vision) == upright)
        #expect(ShiftDetector.overlap(upright, vision) == 0)
        #expect(ShiftDetector.overlap(upright, upright) > 0.99)
    }
}

import CoreText
import AVFoundation

extension DetectionTests {
    @Test func torsoFlagIsOptionalForOldMatches() throws {
        var box = PlayerBox(time: 4, rect: ShiftDetector.unit)
        let archive = try JSONEncoder().encode(box)
        #expect(!String(decoding: archive, as: UTF8.self).contains("upperBodyOnly"))
        let legacy = try JSONDecoder().decode(PlayerBox.self, from: archive)
        #expect(legacy.upperBodyOnly == nil)
        box.upperBodyOnly = true
        let update = try JSONDecoder().decode(PlayerBox.self, from: JSONEncoder().encode(box))
        #expect(update.upperBodyOnly == true)
    }

    @Test func trackSpansRejectCrossings() throws {
        let anchors = [2, 4, 9].map {
            PlayerBox(time: Double($0), rect: CGRect(x: 0.1, y: 0.4, width: 0.08, height: 0.2),
                      numberSeen: true)
        }
        let window = DetectedShift(start: 0, end: 10, confidence: 1, boxes: anchors)
        let jobs = ShiftDetector.spans(in: window)
        #expect(jobs.map(\.end) == [0, 4, 9, 10])
        let bridge = try #require(jobs.first { $0.destination != nil })
        #expect(!bridge.accepts([anchors[0]]))
        var end = anchors[1]
        end.time -= 0.08
        #expect(bridge.accepts([end]))
        end.rect.origin.x += 0.4
        #expect(!bridge.accepts([end]))
    }

    /// Known torso coordinates isolate OCR from the trained human detector.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func readSyntheticJersey() throws {
        let image = try syntheticPlayer(x: 120)
        let box = CGRect(x: 120.0/640, y: 30.0/480, width: 160.0/640, height: 425.0/480)
        let hit = try ShiftDetector.recognizeJerseys(in: image, people: [box], at: 1,
                                                     number: "88", color: .red)
        #expect(hit?.numberSeen == true)
        let wrong = try ShiftDetector.recognizeJerseys(in: image, people: [box], at: 1,
                                                       number: "8", color: .red)
        #expect(wrong == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_MEDIA_TESTS"] == "1"))
    func trackMovieInBothDirections() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await syntheticMovie(url)
        let box = CGRect(x: 192.0/640, y: 30.0/480, width: 160.0/640, height: 425.0/480)
        let seed = PlayerBox(time: 1.5, rect: box)
        for end in [0.0, 3.0] {
            let frames = try await ShiftDetector.track(url: url, seed: seed, end: end)
            try #require(frames.count > 5)
            let first = try #require(frames.first)
            let last = try #require(frames.last)
            #expect(last.rect.midX > first.rect.midX)
            #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.time < $1.time })
        }
        // The geometric test figure isn't a human. The verified anchor should
        // still supply a short track, even if full-frame detection gets no hits.
        let results = try await ShiftDetector.scan(url: url, number: "88", color: .red, seed: seed)
        let window = try #require(results.first)
        #expect(window.boxes.contains(seed))
        #expect(window.boxes.count > 5)
    }

    private func syntheticPlayer(x: Int) throws -> CGImage {
        let c = try #require(CGContext(data: nil, width: 640, height: 480, bitsPerComponent: 8,
            bytesPerRow: 2560, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(gray: 0.92, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        c.setFillColor(red: 0.65, green: 0.05, blue: 0.05, alpha: 1)
        c.fill(CGRect(x: x, y: 180, width: 160, height: 200))
        c.setFillColor(gray: 0.15, alpha: 1)
        c.fillEllipse(in: CGRect(x: x + 40, y: 380, width: 80, height: 70))
        c.fill(CGRect(x: x + 5, y: 25, width: 50, height: 155))
        c.fill(CGRect(x: x + 95, y: 25, width: 50, height: 155))
        let attrs: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 90, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "88", attributes: attrs))
        c.textPosition = CGPoint(x: x + 30, y: 240)
        CTLineDraw(line, c)
        return try #require(c.makeImage())
    }

    private func syntheticMovie(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 480
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 480
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)
        for i in 0..<36 {
            let deadline = Date().addingTimeInterval(5)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, Date() < deadline else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            var raw: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &raw)
            let buffer = try #require(raw)
            CVPixelBufferLockBaseAddress(buffer, [])
            let c = try #require(CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 640,
                height: 480, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            c.draw(try syntheticPlayer(x: 120 + i * 4), in: CGRect(x: 0, y: 0, width: 640, height: 480))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 12))
            else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }
}
