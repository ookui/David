import CoreGraphics
import Foundation

/// Appearance evidence attached to an independently identified skater. Store
/// compact colour counts rather than an image or a running average of players.
struct SkaterKit: Codable, Equatable, Sendable {
    private struct Swatch: Codable, Equatable, Sendable {
        // Dark, neutral, light, red, yellow, green, cyan, blue, purple.
        var bins: [UInt8]
        var quality: UInt8

        func agreement(with other: Swatch) -> Double {
            let shared = zip(bins, other.bins).reduce(0.0) { $0 + Double(min($1.0, $1.1)) }
            // Allow exposure to move neutral colours by one brightness bin.
            let neutral = min(Int(bins[0]) + Int(bins[1]) + Int(bins[2]),
                              Int(other.bins[0]) + Int(other.bins[1]) + Int(other.bins[2]))
            let delta = max(0, neutral - (0..<3).reduce(0) { $0 + Int(min(bins[$1], other.bins[$1])) })
            let adjacent = min(delta, abs(Int(bins[1]) - Int(other.bins[1])))
            return min(1, (shared + Double(adjacent) * 0.62) / 255)
        }

        var coloured: Bool { bins.dropFirst(3).contains { $0 >= 44 } }
    }

    private var helmet: Swatch?
    private var jersey: Swatch?
    private var pants: Swatch?
    private var socks: Swatch?
    private var bands: [UInt8]
    // A crouching skater's helmet is frequently to one side of the box.
    // Keep compact coloured patches across its top, apart from the central
    // histogram. A stripe spanning the boards is not a helmet.
    private var crown: [UInt8]?

    static func accent(_ r: Int, _ g: Int, _ b: Int) -> Int? {
        let v = max(r,g,b), delta = v - min(r,g,b)
        guard delta > max(16, v / 4), v > 37 else { return nil }
        if v == r { return (g-b)*2 > delta ? 4 : ((b-g)*2 > delta ? 8 : 3) }
        if v == g { return (r-b)*2 > delta ? 4 : ((b-r)*2 > delta ? 6 : 5) }
        return (g-r)*2 > delta ? 6 : ((r-g)*2 > delta ? 8 : 7)
    }

    var helmetColour: Int? {
        guard let crown, let i = crown.indices.max(by: { crown[$0] < crown[$1] }),
              crown[i] >= 20 else { return nil }
        return i
    }

    func hasHelmet(_ hue: Int) -> Bool {
        guard let crown, crown.indices.contains(hue) else { return false }
        return crown[hue] >= 8
    }

    fileprivate var sockColour: Int? {
        guard let bins = socks?.bins, bins.count == 9,
              let i = (3..<9).max(by: { bins[$0] < bins[$1] }), bins[i] >= 46 else { return nil }
        return i
    }

    /// Independent regions agreeing at once are useful when the skater
    /// bends or turns and the pixel template no longer fits the silhouette.
    fileprivate func confirmsEquipment(_ other: Self) -> Bool {
        guard let hue = helmetColour, let band = sockColour, hue != band,
              let peaks = other.crown, peaks.indices.contains(hue), peaks[hue] >= 16,
              let socks = other.socks, socks.bins.count == 9, socks.bins[band] >= 36,
              let a = jersey, let b = other.jersey, let c = pants, let d = other.pants,
              [a,b,c,d].allSatisfy({ $0.bins.count == 9 }) else { return false }
        return a.agreement(with: b) >= 0.48 && c.agreement(with: d) >= 0.48
    }

    func contradicts(_ other: Self) -> Bool {
        guard let hue = helmetColour else { return false }
        if let band = sockColour, let otherSocks = other.socks, otherSocks.bins.count == 9 {
            // A small splash from a board, stick or another helmet is
            // insufficient to outweigh clearly different socks.
            let peak = other.crown.flatMap { $0.indices.contains(hue) ? $0[hue] : nil } ?? 0
            return peak < 18 && otherSocks.bins[band] < 22
        }
        return !other.hasHelmet(hue) && other.helmetColour != nil
    }

    /// A top-left normalized person box. Do not stretch the visible part
    /// of a clipped skater over missing legs or assign a trouser colour to ice.
    static func sample(_ image: CGImage, rect: CGRect, upperBodyOnly: Bool = false) -> SkaterKit? {
        let width = 24, height = 64
        let w = Double(image.width), h = Double(image.height)
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width * w >= 10, rect.height * h >= (upperBodyOnly ? 19 : 32),
              rect.width <= 1, rect.height <= 1, rect.intersects(CGRect(x: 0, y: 0, width: 1, height: 1)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = c.data else { return nil }
        let sx = Double(width) / rect.width, sy = Double(height) / rect.height
        c.clear(CGRect(x: 0, y: 0, width: width, height: height))
        c.interpolationQuality = .medium
        c.draw(image, in: CGRect(x: -rect.minX*sx, y: (rect.maxY-1)*sy, width: sx, height: sy))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var low = 255, high = 0
        var bands = [UInt8]()

        func region(_ rows: Range<Int>, _ cols: Range<Int>, legs: Bool = false) -> Swatch? {
            var bins = [Int](repeating: 0, count: 9)
            var count = 0
            for y in rows {
                var ink = 0, accent = 0
                for x in cols {
                    let i = (y * width + x) * 4
                    guard pixels[i+3] > 220 else { continue }
                    let r = Int(pixels[i]), g = Int(pixels[i+1]), b = Int(pixels[i+2])
                    let v = max(r,g,b), delta = v - min(r,g,b)
                    let luma = (r + 2*g + b) / 4
                    low = min(low, luma)
                    high = max(high, luma)
                    let bin: Int
                    if delta > max(14, v / 4), v > 37 {
                        if v == r { bin = (g-b)*2 > delta ? 4 : ((b-g)*2 > delta ? 8 : 3) }
                        else if v == g { bin = (r-b)*2 > delta ? 4 : ((b-r)*2 > delta ? 6 : 5) }
                        else { bin = (g-r)*2 > delta ? 6 : ((r-g)*2 > delta ? 8 : 7) }
                    } else {
                        bin = luma < 83 ? 0 : (luma < 154 ? 1 : 2)
                    }
                    // Neutral bright pixels at the sides of skates are
                    // mostly ice. Keep a little evidence for white socks.
                    let weight = (bin == 2 && legs) ? 1 : (abs(x - 12) < 5 || legs ? 4 : 2)
                    bins[bin] += weight
                    if bin != 2 { ink += 1 }
                    if bin >= 3 || (bin == 1 && luma >= 115) { accent += 1 }
                    count += 1
                }
                if legs { bands.append(ink < 4 ? 0 : UInt8(clamping: accent * 255 / ink)) }
            }
            let total = bins.reduce(0,+)
            guard count >= rows.count * cols.count / 2, total > 0 else { return nil }
            // A mostly empty sock region supplies little evidence. Occluded
            // or mixed-colour regions should not dominate a clear helmet.
            let dominant = Double(bins.max() ?? 0) / Double(total)
            let coverage = Double(total) / Double(rows.count * cols.count * 4)
            let quality = min(1, coverage * 1.6) * min(1, dominant * 1.8)
            return Swatch(bins: bins.map { UInt8(($0 * 255 + total/2) / total) },
                          quality: UInt8(quality * 255))
        }

        let head = region(upperBodyOnly ? 3..<18 : 2..<10, 6..<18)
        let shirt = region(upperBodyOnly ? 26..<50 : 15..<30, 5..<19)
        let pants = upperBodyOnly ? nil : region(34..<43, 5..<19)
        let socks = upperBodyOnly ? nil : region(43..<57, 2..<22, legs: true)
        guard high - low >= 30, shirt != nil, head != nil || pants != nil else { return nil }
        var peaks = [UInt8](repeating: 0, count: 9)
        for row in stride(from: 0, through: upperBodyOnly ? 16 : 9, by: 3) {
            var blocks = Array(repeating: [UInt8](repeating: 0, count: 9), count: 4)
            for y in row..<(row + 6) {
                for x in 0..<width {
                    let i = (y * width + x) * 4
                    if let hue = accent(Int(pixels[i]), Int(pixels[i+1]), Int(pixels[i+2])) {
                        blocks[x/6][hue] += 1
                    }
                }
            }
            for hue in 3..<9 {
                let fields = blocks.map { $0[hue] }
                guard fields.min()! < 8 || (head?.bins[hue] ?? 0) >= 128 else { continue }
                peaks[hue] = max(peaks[hue], fields.max()!)
            }
        }
        return SkaterKit(helmet: head, jersey: shirt, pants: pants, socks: socks, bands: bands, crown: peaks)
    }

    /// Horizontal accents on socks can shift by a few rows with knee bend
    /// and box jitter. Compare their distribution at the best small offset.
    private func bandAgreement(_ other: Self) -> Double? {
        guard !bands.isEmpty, bands.count == other.bands.count else { return nil }
        let mass = bands.reduce(0) { $0 + Int($1) } + other.bands.reduce(0) { $0 + Int($1) }
        guard mass > 120 else { return nil }
        var best = 0
        for shift in -2...2 {
            var shared = 0
            for i in bands.indices where bands.indices.contains(i+shift) {
                shared += Int(min(bands[i], other.bands[i+shift]))
            }
            best = max(best, shared)
        }
        return min(1, Double(2 * best) / Double(mass))
    }

    private func compare(_ other: Self) -> (score: Double, distinctive: Bool)? {
        var sum = 0.0, weight = 0.0, count = 0
        func include(_ a: Swatch?, _ b: Swatch?, _ importance: Double, pattern: Double? = nil) -> Double? {
            guard let a, let b, a.bins.count == 9, b.bins.count == 9 else { return nil }
            let quality = Double(min(a.quality, b.quality)) / 255
            guard quality >= 0.34 else { return nil }
            let colour = a.agreement(with: b)
            let score = pattern.map { 0.53 * colour + 0.47 * $0 } ?? colour
            sum += score * importance * quality
            weight += importance * quality
            count += 1
            return score
        }
        let stripes = bandAgreement(other)
        let head = include(helmet, other.helmet, 0.37)
        let shirt = include(jersey, other.jersey, 0.23)
        let shorts = include(pants, other.pants, 0.14)
        let legs = include(socks, other.socks, 0.26, pattern: stripes)
        guard count >= 2, weight >= 0.30 else { return nil }
        var score = sum / weight
        // A visible helmet disagreement is stronger evidence against the
        // match than a shared team shirt is for it.
        if let head, head < 0.35 { score *= 0.72 }
        if let shirt, shirt < 0.34 { score *= 0.72 }
        if let shorts, shorts < 0.33 { score *= 0.86 }
        if let legs, legs < 0.57 { score *= 0.87 }
        let distinctiveHead = helmetColour.map { other.hasHelmet($0) } == true
        let distinctiveLegs = (stripes ?? 0) > 0.50 || (socks?.coloured == true && other.socks?.coloured == true)
        let distinctive = !contradicts(other) && score >= 0.78 && (shirt ?? 0) >= 0.60 && (head ?? 0) >= 0.67 &&
            ((distinctiveHead && (shorts ?? 0) >= 0.65) || (distinctiveLegs && (legs ?? 0) >= 0.69))
        return (min(1, max(0, score)), distinctive)
    }

    func similarity(to other: Self) -> Double? { compare(other)?.score }
    fileprivate func distinctiveMatch(to other: Self) -> Bool { compare(other)?.distinctive == true }
}

/// Callers supply only trusted number readings or explicit reviewer choices
/// for the current match. Keep each sighting intact to allow a gear change
/// without combining a helmet from one player and socks from another.
struct SkaterKitProfile: Sendable {
    private let samples: [SkaterKit]
    init(_ kits: [SkaterKit]) { samples = Array(kits.suffix(12)) }
    var isEmpty: Bool { samples.isEmpty }
    func adding(_ kits: [SkaterKit]) -> Self { Self(samples + kits) }

    var helmetColour: Int? {
        let hues = samples.compactMap(\.helmetColour)
        let counts = Dictionary(grouping: hues, by: { $0 })
        guard let best = counts.max(by: { $0.value.count < $1.value.count }),
              best.value.count * 2 > samples.count else { return nil }
        return best.key
    }

    func confirmsEquipment(_ candidate: SkaterKit) -> Bool {
        samples.contains { $0.confirmsEquipment(candidate) }
    }

    func contradicts(_ candidate: SkaterKit) -> Bool {
        !samples.isEmpty && samples.filter { $0.contradicts(candidate) }.count * 2 > samples.count
    }

    func similarity(to candidate: SkaterKit) -> Double? {
        samples.compactMap { $0.similarity(to: candidate) }.max()
    }

    func distinctiveMatch(to candidate: SkaterKit) -> Bool {
        samples.contains { $0.distinctiveMatch(to: candidate) }
    }
}

extension SkaterKitProfile {
    /// A goal frame can be the same colour as the helmet. Repeated
    /// evidence for a *different* sock stripe survives that false match.
    func conflictingStripes(_ observations: [SkaterKit]) -> Bool {
        let reference = samples.compactMap(\.sockColour)
        let colors = Dictionary(grouping: reference, by: { $0 })
        guard let (target, votes) = colors.max(by: { $0.value.count < $1.value.count }),
              votes.count >= 2, votes.count * 2 > reference.count else { return false }
        let alternatives = observations.compactMap { $0.alternateStripe(to: target) }
        return Dictionary(grouping: alternatives, by: { $0 }).values.contains {
            $0.count >= 3 && $0.count * 2 > observations.count
        }
    }
}

fileprivate extension SkaterKit {
    func alternateStripe(to target: Int) -> Int? {
        guard let color = sockColour, color != target, let bins = socks?.bins,
              bins.indices.contains(target), bins[target] < 23 else { return nil }
        return color
    }
}
