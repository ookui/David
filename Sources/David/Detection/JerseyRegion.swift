import CoreGraphics

/// A second check on a *detected person*. A matching number or shirt colour
/// never turns an arbitrary crop (in particular a user's drawing) into a player.
enum JerseyRegion {
    /// Both rectangles are on the OCR canvas, where y increases upwards.
    /// The torso tile already excludes the legs. Leave some room for text
    /// detector padding, but reject labels crossing between adjacent tiles.
    static func containsNumber(_ box: CGRect, in bounds: CGRect, upperBodyOnly: Bool = false) -> Bool {
        guard !bounds.isEmpty, !box.isEmpty else { return false }
        let y = (bounds.maxY - box.midY) / bounds.height
        let vertical: ClosedRange<CGFloat> = upperBodyOnly ? 0.27...0.85 : 0.19...0.79
        return vertical.contains(y)
            && abs(box.midX - bounds.midX) <= bounds.width * 0.31
            && (0.10...0.65).contains(box.height / bounds.height)
            && box.width <= bounds.width * 0.98
            && bounds.insetBy(dx: -bounds.width * 0.03, dy: -bounds.height * 0.03).contains(box)
    }

    static func isPlayer(_ image: CGImage, rect: CGRect, upperBodyOnly: Bool = false) -> Bool {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard rect.minX.isFinite, rect.minY.isFinite, rect.width > 0, rect.height > 0,
              rect.width <= 1, rect.height <= 1 else { return false }
        let box = rect.applying(CGAffineTransform(scaleX: w, y: h))
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        let aspect: ClosedRange<CGFloat> = upperBodyOnly ? 0.20...1.75 : 0.14...1.22
        guard box.width >= 8, box.height >= (upperBodyOnly ? 15 : 20),
              aspect.contains(box.width / box.height),
              let crop = image.cropping(to: box.integral) else { return false }

        // Look outside the text area. On a dark LED panel the number may be
        // very bright, but its surrounding field usually continues to every
        // edge. A helmet or skates break that field, even on a dark jersey.
        let width = 20, height = 32
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
                                        | CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return false }
        context.interpolationQuality = .medium
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rgb = data.assumingMemoryBound(to: UInt8.self)
        var contours = 0, litSides = 0
        var edges = [Int: Int]()
        for row in 0..<height {
            var low = 255, high = 0, bright = 0
            var left = width, right = -1, whiteLeft = width, whiteRight = -1
            for x in 0..<width {
                let i = (row * width + x) * 4
                let r = Int(rgb[i]), g = Int(rgb[i+1]), b = Int(rgb[i+2])
                let light = (r + 2*g + b) / 4
                low = min(low, light)
                high = max(high, light)
                if light < 76 {
                    left = min(left, x)
                    right = x
                } else if light > 220 {
                    whiteLeft = min(whiteLeft, x)
                    whiteRight = x
                }
                if (x < 4 || x >= width - 4), light >= 86, max(r,g,b) - min(r,g,b) < 62 {
                    bright += 1
                }
            }
            // Even with a light margin around a display, the two vertical
            // edges stay in the same place through helmet, chest and legs.
            if repeatedEdges(left, right, base: 0) ||
                repeatedEdges(whiteLeft, whiteRight, base: width * width) { return false }
            if upperBodyOnly ? row >= 10 : (6..<22).contains(row) { continue }
            if bright >= 2 { litSides += 1 }
            if high - low >= 27 { contours += 1 }
        }
        return contours >= (upperBodyOnly ? 2 : 4) && litSides >= (upperBodyOnly ? 1 : 3)

        func repeatedEdges(_ left: Int, _ right: Int, base: Int) -> Bool {
            guard right - left >= 8, left > 0 || right < width - 1 else { return false }
            let pair = base + left * width + right
            edges[pair, default: 0] += 1
            return edges[pair] == 27
        }
    }
}
