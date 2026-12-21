import CoreGraphics

/// Detect a striped shirt independently of the selected team's uniform colour.
/// A dark referee shirt in shade may have no white pixels in absolute terms.
enum RefereeUniform {
    static func matches(_ image: CGImage, rect: CGRect, upperBodyOnly: Bool = false) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        // Use chest to waist, keeping the helmet, stick and trousers outside.
        let torso = CGRect(x: (rect.minX + rect.width * 0.08) * w,
                           y: (rect.minY + rect.height * (upperBodyOnly ? 0.40 : 0.25)) * h,
                           width: rect.width * 0.84 * w,
                           height: rect.height * (upperBodyOnly ? 0.44 : 0.24) * h)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard torso.width >= 11, torso.height >= 7,
              let crop = image.cropping(to: torso) else { return false }
        let width = min(64, crop.width), height = 12
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = c.data else { return false }
        c.interpolationQuality = .medium
        c.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rgb = data.assumingMemoryBound(to: UInt8.self)
        // Distant shirts have stripes only one or two pixels wide. Sampling
        // mixes adjacent dark and light pixels, reducing their contrast.
        let prominence = width < 28 ? 21 : 32
        var bands = [0, 0, 0], denseRows = 0
        for row in 0..<height {
            // Count local dark-light-dark cycles per row. A slant changes the
            // columns occupied by a stripe but leaves these cycles intact.
            var low = 255, high = 0, peaks = 0
            var first = -1, last = -1
            for x in 0..<width {
                let i = (row * width + x) * 4
                let r = Int(rgb[i]), g = Int(rgb[i+1]), b = Int(rgb[i+2])
                let luma = (r + 2*g + b) / 4
                guard max(r,g,b) - min(r,g,b) <= 18 + luma/8 else {
                    low = 255
                    high = 0
                    continue
                }
                if high == 0 {
                    low = min(low, luma)
                    if low < 100, luma >= max(62, low + prominence) { high = luma }
                } else {
                    high = max(high, luma)
                    if luma < 100, high - luma >= prominence {
                        if first < 0 { first = x }
                        last = x
                        peaks += 1
                        high = 0
                        low = luma
                    }
                }
            }
            if peaks >= 3, (last - first) * 5 >= width {
                bands[row / 4] += 1
                if peaks >= 4 { denseRows += 1 }
            }
        }
        // Numbers can produce several bright strokes, but their bars and
        // curves interrupt them. Require stripes throughout the torso.
        return denseRows >= 2 && bands.allSatisfy { $0 >= 2 } && bands.reduce(0, +) >= 8
    }
}
