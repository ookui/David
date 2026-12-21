import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import David

@Suite("球衣号码与计分屏")
struct JerseyRegionTests {
    private enum Subject { case skater, screen, sign }

    private func frame(_ subject: Subject, scale: CGFloat = 1) throws -> CGImage {
        let w = Int(160 * scale), h = Int(200 * scale)
        let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                       bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.scaleBy(x: scale, y: scale)
        c.setFillColor(gray: 0.77, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 160, height: 200))
        c.translateBy(x: 20, y: 32)
        c.setFillColor(gray: 0.07, alpha: 1)
        switch subject {
        case .skater:
            c.fill(CGRect(x: 0, y: 50, width: 60, height: 82))
            for x in [6, 36] { c.fill(CGRect(x: x, y: 0, width: 16, height: 50)) }
            c.setFillColor(red: 0.50, green: 0.10, blue: 0.06, alpha: 1)
            c.fillEllipse(in: CGRect(x: 15, y: 128, width: 30, height: 32))
        case .screen:
            c.fill(CGRect(x: 0, y: 0, width: 60, height: 160))
            c.setFillColor(red: 0.88, green: 0.06, blue: 0.03, alpha: 1)
            for x in stride(from: 5, to: 55, by: 8) {
                c.fill(CGRect(x: x, y: 137, width: 5, height: 9))
            }
        case .sign:
            c.setFillColor(gray: 0.97, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: 60, height: 160))
        }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "12", attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 36, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: subject == .sign ? 0.05 : 0.96, alpha: 1)
        ]))
        c.textPosition = CGPoint(x: 10, y: 90)
        CTLineDraw(line, c)
        return try #require(c.makeImage())
    }

    @Test func onlyTheSkaterSuppliesAnIdentity() throws {
        let full = CGRect(x: 0.125, y: 0.04, width: 0.375, height: 0.8)
        let upper = CGRect(x: 0.125, y: 0.04, width: 0.375, height: 0.44)
        for scale: CGFloat in [1, 0.25] {
            let skater = try frame(.skater, scale: scale)
            #expect(JerseyRegion.isPlayer(skater, rect: full))
            #expect(JerseyRegion.isPlayer(skater, rect: upper, upperBodyOnly: true))
            for subject in [Subject.screen, .sign] {
                let display = try frame(subject, scale: scale)
                #expect(!JerseyRegion.isPlayer(display, rect: full))
                #expect(!JerseyRegion.isPlayer(display, rect: upper, upperBodyOnly: true))
                let loose = full.insetBy(dx: -0.0625, dy: 0)
                #expect(!JerseyRegion.isPlayer(display, rect: loose))
            }
        }
    }

    @Test func constrainTextToIndividualTorso() {
        let bounds = CGRect(x: 270, y: 290, width: 130, height: 190)
        let number = CGRect(x: 295, y: 350, width: 80, height: 60)
        #expect(JerseyRegion.containsNumber(number, in: bounds))
        #expect(JerseyRegion.containsNumber(number, in: bounds, upperBodyOnly: true))
        #expect(!JerseyRegion.containsNumber(number.offsetBy(dx: -30, dy: 0), in: bounds))
        #expect(!JerseyRegion.containsNumber(number.offsetBy(dx: 0, dy: 72), in: bounds))
        #expect(!JerseyRegion.containsNumber(number.offsetBy(dx: 0, dy: -60), in: bounds))
        #expect(!JerseyRegion.containsNumber(CGRect(x: 320, y: 380, width: 30, height: 10), in: bounds))
    }

    @Test func scoreboardNeverEntersTheCandidateList() throws {
        let image = try frame(.screen)
        let full = CGRect(x: 0.125, y: 0.04, width: 0.375, height: 0.8)
        let torso = CGRect(x: 0.125, y: 0.04, width: 0.375, height: 0.44)
        var candidates = [PlayerBox]()
        let result = try ShiftDetector.recognizeJerseys(in: image, people: [full], at: 0,
                                                       number: "12", color: .any, torsos: [torso],
                                                       candidatesFound: { candidates = $0 })
        #expect(candidates.isEmpty)
        #expect(result == nil)
    }
}
