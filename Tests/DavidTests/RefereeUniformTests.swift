import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import David

@Suite("裁判与球衣背号")
struct RefereeUniformTests {
    // Offset the person in a larger rink image to test the top-left crop.
    private let person = CGRect(x: 0.15, y: 0.1, width: 0.5, height: 0.75)

    private func frame(scale: CGFloat = 1, shirt: (CGContext) -> Void) throws -> CGImage {
        let width = Int(120 * scale), height = Int(200 * scale)
        let c = try #require(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width*4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.scaleBy(x: scale, y: scale)
        c.setFillColor(gray: 0.85, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 120, height: 200))
        c.translateBy(x: 18, y: 30)
        c.setFillColor(gray: 0.06, alpha: 1)
        c.fill(CGRect(x: 8, y: 0, width: 44, height: 150))
        shirt(c)
        return try #require(c.makeImage())
    }

    @Test func shadedSlantedStripesAtTwoResolutions() throws {
        for scale: CGFloat in [1, 0.5] {
            let img = try frame(scale: scale) { c in
                c.setStrokeColor(gray: 0.50, alpha: 1)
                c.setLineWidth(4)
                for x in stride(from: 9, through: 41, by: 8) {
                    c.move(to: CGPoint(x: x, y: 73))
                    c.addLine(to: CGPoint(x: x + 10, y: 124))
                }
                c.strokePath()
            }
            #expect(RefereeUniform.matches(img, rect: person))
            var torso = person
            torso.size.height *= 0.54
            #expect(RefereeUniform.matches(img, rect: torso, upperBodyOnly: true))
            #expect(!RefereeUniform.matches(img, rect: CGRect(x: 0.75, y: 0.1, width: 0.2, height: 0.8)))
        }
    }

    @Test func digitsAndColouredStripesAreNotOfficials() throws {
        for number in ["12", "88", "11"] {
            let img = try frame { c in
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: number, attributes: [
                    .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 36, nil),
                    .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0.98, alpha: 1)
                ]))
                c.textPosition = CGPoint(x: 10, y: 83)
                CTLineDraw(line, c)
            }
            #expect(!RefereeUniform.matches(img, rect: person))
        }
        let jersey = try frame { c in
            c.setFillColor(red: 0.1, green: 0.65, blue: 0.95, alpha: 1)
            for x in stride(from: 12, through: 44, by: 8) {
                c.fill(CGRect(x: x, y: 73, width: 4, height: 51))
            }
        }
        #expect(!RefereeUniform.matches(jersey, rect: person))
        #expect(!RefereeUniform.matches(jersey, rect: .zero))
    }
}
