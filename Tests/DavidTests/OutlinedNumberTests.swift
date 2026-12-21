import CoreGraphics
import Testing
@testable import David

struct OutlinedNumberTests {
    @Test func dimBlueOutlineOnBlack() throws {
        for scale: CGFloat in [1, 0.5] {
            let image = try jersey(.twelve, scale: scale)
            let luminance = try #require(ShiftDetector.contrast(image, color: .black))
            #expect(JerseyGlyphs.read(luminance) == nil)
            #expect(ShiftDetector.printedNumber(image, color: .black) == "12")
            #expect(ShiftDetector.printedNumber(image, color: .blue) == "12")
        }
    }

    @Test func similarOutlinesStayDistinct() throws {
        for scale: CGFloat in [1, 0.5] {
            let fifteen = try jersey(.fifteen, scale: scale)
            let ten = try jersey(.ten, scale: scale)
            #expect(ShiftDetector.printedNumber(fifteen, color: .black) == "15")
            #expect(ShiftDetector.printedNumber(ten, color: .black) != "12")
        }
    }

    private enum Number { case ten, twelve, fifteen }

    // Stroke the perimeter of each block numeral, leaving its interior dark.
    // The smaller crop gives the number only 20 pixels of height.
    private func jersey(_ number: Number, scale: CGFloat) throws -> CGImage {
        let width = Int(90 * scale), height = Int(120 * scale)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 20, y: 80)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setStrokeColor(red: 0.08, green: 0.18, blue: 0.45, alpha: 1)
        ctx.setLineWidth(3)

        func outline(_ points: [(Int, Int)]) {
            ctx.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            ctx.closePath()
            ctx.strokePath()
        }
        outline([(0, 4), (9, 0), (14, 0), (14, 33), (18, 33), (18, 40),
                 (0, 40), (0, 33), (5, 33), (5, 9), (0, 11)])
        ctx.translateBy(x: 24, y: 0)
        switch number {
        case .ten:
            ctx.stroke(CGRect(x: 0, y: 0, width: 26, height: 40))
            ctx.stroke(CGRect(x: 8, y: 8, width: 10, height: 24))
        case .twelve, .fifteen:
            // Mirroring the two reverses both openings to form a five.
            if number == .fifteen {
                ctx.translateBy(x: 26, y: 0)
                ctx.scaleBy(x: -1, y: 1)
            }
            outline([(0, 0), (22, 0), (26, 4), (26, 20), (22, 24), (8, 24),
                     (8, 32), (26, 32), (26, 40), (0, 40), (0, 20), (4, 16),
                     (18, 16), (18, 8), (0, 8)])
        }
        return try #require(ctx.makeImage())
    }
}
