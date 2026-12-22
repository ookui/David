import CoreGraphics
import CoreImage
import Foundation

/// Coordinates here are upright Core Image pixels (origin at bottom left).
/// Only the video rectangle, not any letterboxing, enters the projection.
enum SkateRing {
    static let bounds = CGRect(x: 0, y: 0, width: 400, height: 184)
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let context = CIContext(options: [.cacheIntermediates: false])

    struct Patch {
        let image: CGImage
        let extent: CGRect

        var layer: CIImage {
            CIImage(cgImage: image).transformed(by: CGAffineTransform(
                translationX: extent.minX, y: extent.minY))
        }
    }

    // Approximate the viewing elevation from depth in the picture. This is a
    // display aid; do not use the ellipse to infer physical rink coordinates.
    static func transform(center: CGPoint, playerHeight: CGFloat, video: CGSize) -> CGAffineTransform {
        let side = min(video.width, video.height)
        let diameter = max(28, side * 0.064, min(playerHeight * 0.80, side * 0.25))
        let depth = min(1, max(0, 1 - center.y / video.height))
        let tilt = 0.215 + 0.34 * depth
        let sideView = 0.40 * (0.5 - center.x / video.width)
        let horizontal = diameter / bounds.width
        let vertical = diameter * tilt / bounds.height
        return CGAffineTransform(a: horizontal, b: 0, c: sideView * vertical, d: vertical,
                                 tx: center.x, ty: center.y)
            .translatedBy(x: -bounds.midX, y: -bounds.midY)
    }

    // A narrow far edge and a broader, brighter near lip convey depth without
    // covering the inside of the ring. All layers get the same foreground mask.
    private static let texture: CGImage? = {
        guard let canvas = bitmap(width: Int(bounds.width), height: Int(bounds.height)) else { return nil }
        let outside = bounds.insetBy(dx: 18, dy: 19)
        let inside = bounds.insetBy(dx: 46, dy: 43).offsetBy(dx: 0, dy: 4)
        let band = CGMutablePath()
        band.addEllipse(in: outside)
        band.addEllipse(in: inside)
        canvas.saveGState()
        canvas.setShadow(offset: CGSize(width: 0, height: -4), blur: 7,
                         color: CGColor(red: 0.02, green: 0.09, blue: 0.16, alpha: 0.55))
        canvas.setFillColor(red: 0.02, green: 0.17, blue: 0.25, alpha: 0.95)
        canvas.addPath(band)
        canvas.drawPath(using: .eoFill)
        canvas.restoreGState()
        canvas.setStrokeColor(red: 0.02, green: 0.14, blue: 0.20, alpha: 0.84)
        canvas.setLineWidth(13)
        canvas.addPath(band)
        canvas.strokePath()
        canvas.addPath(band)
        canvas.clip(using: .evenOdd)
        let stops: [CGFloat] = [1.00, 0.89, 0.42, 1,
                                1.00, 0.76, 0.10, 1,
                                0.97, 0.66, 0.05, 0.95]
        guard let gradient = CGGradient(colorSpace: space, colorComponents: stops,
                                        locations: [0.12, 0.43, 0.87], count: 3) else { return nil }
        canvas.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: bounds.height),
                                  options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        canvas.setStrokeColor(red: 1, green: 0.97, blue: 0.82, alpha: 0.60)
        canvas.setLineWidth(5)
        canvas.strokeEllipse(in: outside.insetBy(dx: 1, dy: 1))
        return canvas.makeImage()
    }()

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    /// The player and the MP4 compositor both sample the actual source at the
    /// requested instant. The small readback is restricted to the area at the feet.
    static func patch(source: CIImage?, video: CGRect, marker: CGRect, foot: CGPoint) -> Patch? {
        patch(video: video, marker: marker, foot: foot) { area in
            guard let source else { return nil }
            return context.createCGImage(source, from: area, format: .RGBA8, colorSpace: space)
        }
    }

    static func patch(video: CGRect, marker: CGRect, foot: CGPoint,
                      sample: (CGRect) -> CGImage?) -> Patch? {
        guard !video.isEmpty, marker.height > 0, let texture else { return nil }
        let center = CGPoint(x: foot.x * video.width, y: (1 - foot.y) * video.height)
        let transform = transform(center: center, playerHeight: marker.height * video.height, video: video.size)
            .concatenating(CGAffineTransform(translationX: video.minX, y: video.minY))
        let projected = bounds.applying(transform)
        let area = projected.insetBy(dx: -projected.width * 0.15, dy: -projected.height * 0.40)
            .intersection(video).integral
        guard !area.isEmpty, area.width.isFinite, area.height.isFinite else { return nil }
        let width = Int(area.width), height = Int(area.height)
        guard let ring = bitmap(width: width, height: height), let bytes = ring.data else { return nil }
        ring.translateBy(x: -area.minX, y: -area.minY)
        ring.concatenate(transform)
        ring.interpolationQuality = .high
        ring.draw(texture, in: bounds)
        let ink = bytes.assumingMemoryBound(to: UInt8.self)
        let aligned = projected.offsetBy(dx: -area.minX, dy: -area.minY)
        if let sample = sample(area),
           let pixels = bitmap(width: width, height: height), let raw = pixels.data {
            pixels.draw(sample, in: CGRect(x: 0, y: 0, width: width, height: height))
            withExtendedLifetime(pixels) {
                mask(ink, using: raw.assumingMemoryBound(to: UInt8.self),
                     width: width, height: height, ellipse: aligned)
            }
        } else {
            hideRear(ink, width: width, height: height, ellipse: aligned)
        }
        guard let image = ring.makeImage() else { return nil }
        return Patch(image: image, extent: area)
    }

    /// Estimate the colour of nearby ice, not white in absolute terms. The
    /// dominant light, neutral cluster works in dim and tinted arenas as well.
    private static func mask(_ ink: UnsafeMutablePointer<UInt8>, using rgb: UnsafePointer<UInt8>,
                             width: Int, height: Int, ellipse: CGRect) {
        let count = width * height
        var bins = [Int](repeating: 0, count: 32)
        var tones = [SIMD3<Int>](repeating: .zero, count: 32)
        for i in stride(from: 0, to: 4 * count, by: 8) {
            let r = Int(rgb[i]), g = Int(rgb[i+1]), b = Int(rgb[i+2])
            let light = (r + 2*g + b) / 4
            guard light >= 84, max(r,g,b) - min(r,g,b) < max(30, light/5) else { continue }
            let bin = light / 8
            bins[bin] += 1
            tones[bin] &+= SIMD3(r, g, b)
        }
        guard let peak = bins.indices.max(by: { bins[$0] < bins[$1] }) else { return }
        let range = max(0, peak-1)...min(31, peak+1)
        let n = bins[range].reduce(0,+)
        guard n >= max(6, count / 24) else {
            // No convincing ice sample (e.g. the demo or a fully blocked view).
            hideRear(ink, width: width, height: height, ellipse: ellipse)
            return
        }
        let sum = tones[range].reduce(SIMD3<Int>.zero, &+)
        let red = sum.x/n, green = sum.y/n, blue = sum.z/n
        let threshold = max(12, green/11)
        var visibility = [UInt8](repeating: 0, count: count)
        for p in 0..<count {
            let i = 4*p
            let r = Int(rgb[i]) - red, g = Int(rgb[i+1]) - green, b = Int(rgb[i+2]) - blue
            let intensity = abs(r + 2*g + b)/4
            let chroma = max(r,g,b) - min(r,g,b)
            let delta = max(intensity, chroma)
            visibility[p] = UInt8(clamping: 255 * (2 * threshold - delta) / threshold)
        }
        // Expand the foreground one source pixel to cover blade edges and
        // motion blur. The bitmap is premultiplied, so attenuate all channels.
        for p in 0..<count where ink[p*4+3] != 0 {
            var alpha = visibility[p]
            if p >= width && p < count - width && p % width > 0 && p % width < width-1 {
                alpha = min(alpha, visibility[p-1], visibility[p+1], visibility[p-width], visibility[p+width])
            }
            if alpha < 255 {
                for i in p*4..<(p*4+4) {
                    ink[i] = UInt8(Int(ink[i]) * Int(alpha) / 255)
                }
            }
        }
    }

    // A fresh seek may not yet have a decoded frame. Keep only the unobstructed
    // front and sides in that case, never an old silhouette from a previous frame.
    private static func hideRear(_ ink: UnsafeMutablePointer<UInt8>, width: Int, height: Int, ellipse: CGRect) {
        let x0 = max(0, Int(ellipse.midX - ellipse.width * 0.28))
        let x1 = min(width, Int(ellipse.midX + ellipse.width * 0.28))
        guard x0 < x1 else { return }
        for row in 0..<max(0, min(height, Int(CGFloat(height) - ellipse.midY))) {
            for i in (row * width + x0) * 4..<(row * width + x1) * 4 { ink[i] = 0 }
        }
    }
}
