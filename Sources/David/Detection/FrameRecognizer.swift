import CoreGraphics
import CoreML
import Foundation
import os
import Vision

extension ShiftDetector {
    /// Crop people *before* OCR. This keeps clocks, scoreboards and most rink
    /// advertising out of recognition, and gives distant numbers more pixels
    /// in the text recognizer's input than a full-frame OCR pass would.
    static func recognize(_ image: CGImage, at time: Double, number: String,
                          color: JerseyColor, conflictsFound: (([CGRect]) -> Void)? = nil,
                          candidatesFound: (([PlayerBox]) -> Void)? = nil) throws -> PlayerBox? {
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        let upperBody = VNDetectHumanRectanglesRequest()
        upperBody.upperBodyOnly = true
        try VNImageRequestHandler(cgImage: image).perform([request, upperBody])
        func candidates(_ detector: VNDetectHumanRectanglesRequest, minHeight: Double) -> [CGRect] {
            (detector.results ?? [])
                .filter { $0.confidence >= 0.40 }
                .map { flipY($0.boundingBox).intersection(unit) }
                .filter { !$0.isEmpty && $0.height * Double(image.height) >= minHeight
                    && $0.width * Double(image.width) >= 12 }
        }
        var people = candidates(request, minHeight: 45)
        // The full image detector resizes a 1080p rink until a distant skater
        // occupies only a few pixels. Run overlapping windows at rink scale.
        if image.width >= 1000 && (people.count < 5 || people.allSatisfy({ $0.height < 0.22 })) {
            people = try rinkPeople(image, initial:people)
        }
        // Keep partial torsos where legs were hidden by boards or other skaters.
        // Avoid a whole-frame OCR fallback, which includes the scoreboard.
        let torsos = candidates(upperBody, minHeight: 28).filter { torso in
            !people.contains { person in
                let covered = torso.intersection(person)
                return !covered.isEmpty && covered.width * covered.height > torso.width * torso.height * 0.72
            }
        }
        return try recognizeJerseys(in: image, people: people, at: time,
                                    number: number, color: color, torsos: torsos, conflictsFound: conflictsFound, candidatesFound: candidatesFound)
    }

    /// `far` adds a band of smaller tiles over the far boards, where skaters
    /// are often under 45 px tall and the full-frame request misses them.
    static func rinkPeople(_ image:CGImage, initial:[CGRect], far: Bool = false, regular: Bool = true) throws -> [CGRect] {
        var boxes = initial
        let bounds = CGRect(x:0,y:0,width:image.width,height:image.height)
        let W = bounds.width, H = bounds.height
        var tiles: [(x: Double, y: Double, w: Double, h: Double)] = []
        for row in [0.25,0.55] where regular {
            for column in [0.0,0.19,0.38,0.57,0.76] { tiles.append((column,row,0.24,0.45)) }
        }
        if far {
            for column in stride(from:0.0, through:0.82, by:0.164) { tiles.append((column,0.24,0.18,0.30)) }
        }
        let minimum: Double = far ? 32 : 44
        for tile in tiles {
                try Task.checkCancellation()
                let viewport = CGRect(x:tile.x*W,y:tile.y*H,width:tile.w*W,height:tile.h*H).integral.intersection(bounds)
                guard let crop = image.cropping(to:viewport) else { continue }
                let req = VNDetectHumanRectanglesRequest()
                req.upperBodyOnly = false
                try VNImageRequestHandler(cgImage:crop).perform([req])
                for person in req.results ?? [] where person.confidence >= 0.4 {
                    let local = flipY(person.boundingBox)
                    let box = CGRect(x:(viewport.minX+local.minX*viewport.width)/W,
                                     y:(viewport.minY+local.minY*viewport.height)/H,
                                     width:local.width*viewport.width/W,height:local.height*viewport.height/H).intersection(unit)
                    guard box.height*H >= minimum, box.width*W >= 10, box.height < 0.45 else { continue }
                    if let index = boxes.firstIndex(where:{ overlap($0,box) > 0.35 }) {
                        if boxes[index].height < box.height { boxes[index] = box }
                    } else { boxes.append(box) }
                }
        }
        return boxes
    }

    // Separate numbers from navy cloth, preserving small light and orange strokes.
    static func contrast(_ image: CGImage, color:JerseyColor) -> CGImage? {
        guard color == .blue || color == .black, let ctx = bitmap(width:image.width,height:image.height),
              let raw = ctx.data else { return nil }
        ctx.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
        let bytes = raw.assumingMemoryBound(to:UInt8.self)
        for i in stride(from:0,to:image.width*image.height*4,by:4) {
            let r = Int(bytes[i]), b = Int(bytes[i+2])
            let signal = (r+2*Int(bytes[i+1])+b)/4
            let warm = min(r-b,r-Int(bytes[i+1])) > 8
            let value = UInt8(clamping: 255 - (signal - (warm ? 40 : 110)) * (warm ? 9 : 4))
            bytes[i] = value; bytes[i+1] = value; bytes[i+2] = value
        }
        return ctx.makeImage()
    }

    /// Coloured outlines can be nearly invisible in a luminance mask.
    /// Let the strongest channel expose the strokes at several contrasts.
    /// Do not pick a threshold merely because it returns the wanted number.
    static func printedNumber(_ image: CGImage, color: JerseyColor) -> String? {
        guard color == .blue || color == .black, image.width >= 12, image.height >= 16 else { return nil }
        let w = image.width, h = image.height
        var readings: [String: Int] = [:]
        if let ink = contrast(image, color: color), let value = JerseyGlyphs.read(ink) {
            readings[value, default: 0] += 1
        }
        guard let rgb = bitmap(width: w, height: h), let data = rgb.data,
              let mask = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0), let raw = mask.data
        else { return nil }
        rgb.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let source = data.assumingMemoryBound(to: UInt8.self)
        let pixels = raw.assumingMemoryBound(to: UInt8.self)
        for threshold: UInt8 in [70, 80, 90] {
            for i in 0..<(w*h) {
                let j = i*4
                pixels[i] = max(source[j], source[j+1], source[j+2]) > threshold ? 0 : 255
            }
            if let ink = mask.makeImage(), let value = JerseyGlyphs.read(ink) {
                readings[value, default: 0] += 1
            }
        }
        guard let best = readings.max(by: { $0.value < $1.value }),
              !readings.contains(where: { $0.key != best.key && $0.value == best.value }) else { return nil }
        return best.key
    }

    struct UniformTile {
        let rect: CGRect
        let image: CGImage
        let coverage: Double
        let upperBodyOnly: Bool
    }

    private enum OCRMode: Int, CaseIterable { case automatic, cpu, fast }
    private static let workingOCR = OSAllocatedUnfairLock(initialState: OCRMode.automatic)

    /// Vision can fail while preparing an accelerated text model. Retry on
    /// this frame and remember a working configuration for later frames.
    private static func jerseyText(in image: CGImage) throws -> [VNRecognizedTextObservation] {
        let start = workingOCR.withLock { $0 }
        for mode in OCRMode.allCases where mode.rawValue >= start.rawValue {
            try Task.checkCancellation()
            let levels: [VNRequestTextRecognitionLevel] = mode == .fast ? [.fast] : [.accurate, .fast]
            let requests = levels.map { level in
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = level
                request.recognitionLanguages = ["en-US"]
                request.usesLanguageCorrection = false
                request.minimumTextHeight = Float(12.0 / Double(image.height))
                return request
            }
            do {
                if mode == .cpu {
                    for request in requests {
                        for device in try request.supportedComputeStageDevices[.main] ?? [] {
                            if case .cpu = device { request.setComputeDevice(device, for: .main); break }
                        }
                    }
                }
                try VNImageRequestHandler(cgImage: image).perform(requests)
                if mode != start { workingOCR.withLock { $0 = mode } }
                return requests.flatMap { $0.results ?? [] }
            } catch {
                if mode == .fast { throw error }
            }
        }
        return []
    }

    static func recognizeJerseys(in image: CGImage, people: [CGRect], at time: Double,
                                 number: String, color: JerseyColor,
                                 torsos: [CGRect] = [], conflictsFound: (([CGRect]) -> Void)? = nil,
                                 otherNumber: ((String) -> Void)? = nil,
                                 candidatesFound: (([PlayerBox]) -> Void)? = nil) throws -> PlayerBox? {
        var tiles: [UniformTile] = []
        let regions = people.map { ($0, false) } + torsos.map { ($0, true) }
        for (person, partial) in regions.sorted(by: { $0.0.height > $1.0.height }) {
            let pixels = CGRect(x: person.minX * Double(image.width),
                                y: person.minY * Double(image.height),
                                width: person.width * Double(image.width),
                                height: person.height * Double(image.height))
            let torso = CGRect(x: pixels.minX + pixels.width * 0.06,
                               y: pixels.minY + pixels.height * (partial ? 0.15 : 0.08),
                               width: pixels.width * 0.88, height: pixels.height * (partial ? 0.85 : 0.55))
            guard let crop = image.cropping(to: torso.integral) else { continue }
            let coverage = try colorCoverage(in: crop, color: color)
            let threshold = color == .white || color == .black ? 0.33 : (color == .blue ? 0.115 : 0.16)
            guard coverage >= threshold, JerseyRegion.isPlayer(image, rect: person, upperBodyOnly: partial),
                  !RefereeUniform.matches(image, rect: person, upperBodyOnly: partial) else { continue }
            tiles.append(.init(rect: person, image: crop, coverage: coverage, upperBodyOnly: partial))
            if tiles.count == 20 { break }
        }
        if let candidatesFound {
            candidatesFound(tiles.sorted { $0.rect.height * $0.coverage > $1.rect.height * $1.coverage }.map {
                PlayerBox(time:time, rect:$0.rect, confidence:0, numberSeen:false, upperBodyOnly:$0.upperBodyOnly)
            })
        }
        guard !tiles.isEmpty else { return nil }

        // Lay out the torso crops on one canvas. Core Graphics and Vision both
        // measure y from the bottom here, unlike our displayed PlayerBox.
        let columns = min(4, tiles.count)
        let rows = (tiles.count + columns - 1) / columns
        let w = 256 * columns, h = 256 * rows
        guard let canvas = bitmap(width: w, height: h) else { throw ShiftDetectionError.rendering }
        canvas.setFillColor(gray: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: w, height: h))
        canvas.interpolationQuality = .high
        var placements: [CGRect] = []
        var printed: [PlayerBox] = []
        var conflicts = [CGRect]()
        var clearOther = [CGRect]()
        for (i, tile) in tiles.enumerated() {
            let factor = 228.0 / Double(max(tile.image.width, tile.image.height))
            let width = Double(tile.image.width) * factor
            let height = Double(tile.image.height) * factor
            let position = CGRect(x: Double((i % columns) * 256 + 128) - width / 2,
                                  y: Double((i / columns) * 256 + 128) - height / 2,
                                  width: width, height: height)
            canvas.draw(tile.image, in: position)
            if let value = printedNumber(tile.image, color: color) {
                if value == number {
                    printed.append(PlayerBox(time: time, rect: tile.rect, confidence: 0.68,
                                             numberSeen: true, upperBodyOnly: tile.upperBodyOnly))
                } else {
                    conflicts.append(tile.rect)
                }
            }
            placements.append(position)
        }
        guard let quilt = canvas.makeImage() else { throw ShiftDetectionError.rendering }
        var matches: [PlayerBox] = []
        for line in try jerseyText(in: quilt) {
            guard let word = line.topCandidates(1).first,
                  let value = jerseyNumber(word.string) else { continue }
            let box = VNImageRectForNormalizedRect(line.boundingBox, w, h)
            let center = CGPoint(x: box.midX, y: box.midY)
            guard let index = placements.firstIndex(where: { $0.contains(center) }) else { continue }
            let tile = tiles[index], bounds = placements[index]
            // Reject digits near the crop edge, on the boards or adjacent skaters.
            guard JerseyRegion.containsNumber(box, in: bounds, upperBodyOnly: tile.upperBodyOnly) else { continue }
            let minConfidence = (number.count == 1 ? 0.78 : 0.64) + (color == .any ? 0.10 : 0)
            let score = Double(word.confidence)
            guard score >= minConfidence else { continue }
            if value != number {
                // An isolated digit can be part of a two-digit back number.
                if score >= 0.80 && !(value.count < number.count && number.contains(value)) {
                    conflicts.append(tile.rect)
                    clearOther.append(tile.rect)
                    if score >= 0.86 { otherNumber?(value) }
                }
                continue
            }
            let reliability = color == .any ? 0.80 : 0.86 + 0.12 * min(1, tile.coverage * 2)
            matches.append(.init(time: time, rect: tile.rect,
                                 confidence: score * reliability, numberSeen: true,
                                 upperBodyOnly: tile.upperBodyOnly))
        }
        matches += printed
        matches.removeAll { hit in clearOther.contains { overlap($0, hit.rect) > 0.5 } }
        conflictsFound?(conflicts)
        guard let best = matches.max(by: { $0.confidence < $1.confidence }) else { return nil }
        // A number may occur on both teams. Never choose arbitrarily.
        guard matches.allSatisfy({ overlap($0.rect, best.rect) >= 0.5 }) else { return nil }
        return best
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let intersection = a.intersection(b)
        guard !intersection.isEmpty else { return 0 }
        let area = intersection.width * intersection.height
        return area / (a.width * a.height + b.width * b.height - area)
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let layout = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: width * 4, space: space, bitmapInfo: layout)
    }

    static func colorCoverage(in crop: CGImage, color: JerseyColor) throws -> Double {
        if color == .any { return 1 }
        guard let context = bitmap(width: 24, height: 24), let data = context.data
        else { throw ShiftDetectionError.rendering }
        context.interpolationQuality = .medium
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 24, height: 24))
        let rgb = data.assumingMemoryBound(to: UInt8.self)
        var count = 0
        for y in 3..<21 {
            for x in 4..<20 {
                let j = (y * 24 + x) * 4
                if color.matches(red: Double(rgb[j]) / 255, green: Double(rgb[j + 1]) / 255,
                                 blue: Double(rgb[j + 2]) / 255) { count += 1 }
            }
        }
        return Double(count) / (18 * 16)
    }
}
