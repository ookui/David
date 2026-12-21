import CoreGraphics
import Foundation
import Testing
@testable import David

@Suite("单场球员装备比对")
struct SkaterKitTests {
    private enum Colour {
        case red, yellow, blue, black, white
        var rgb: (CGFloat, CGFloat, CGFloat) {
            switch self {
            case .red: return (0.58, 0.14, 0.08)
            case .yellow: return (0.88, 0.65, 0.14)
            case .blue: return (0.07, 0.17, 0.51)
            case .black: return (0.04, 0.05, 0.07)
            case .white: return (0.90, 0.90, 0.88)
            }
        }
    }

    private func kit(_ helmet: Colour = .red, shirt: Colour = .black, shorts: Colour = .black,
                     stripes: [Int] = [44, 49], brightness: CGFloat = 1,
                     torso: Bool = false, scale: CGFloat = 1) throws -> SkaterKit {
        let image = try frame(helmet, shirt: shirt, shorts: shorts, stripes: stripes,
                              brightness: brightness, scale: scale)
        let person = CGRect(x: 0.25, y: 16.0/192, width: 48.0/128, height: (torso ? 72.0 : 128.0)/192)
        return try #require(SkaterKit.sample(image, rect: person, upperBodyOnly: torso))
    }

    private func frame(_ helmet: Colour, shirt: Colour = .black, shorts: Colour = .black,
                       stripes: [Int] = [44, 49], brightness: CGFloat = 1, scale: CGFloat = 1,
                       helmetX: CGFloat = 5, band: Colour = .yellow) throws -> CGImage {
        let w = Int(128 * scale), h = Int(192 * scale)
        let c = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(gray: 0.82, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: 32 * scale, y: 176 * scale)
        c.scaleBy(x: 2 * scale, y: -2 * scale)
        func fill(_ colour: Colour, _ rect: CGRect) {
            let (r,g,b) = colour.rgb
            c.setFillColor(red: r * brightness, green: g * brightness, blue: b * brightness, alpha: 1)
            c.fill(rect)
        }
        fill(helmet, CGRect(x: helmetX, y: 0, width: min(14, 24 - helmetX), height: 11))
        fill(shirt, CGRect(x: 2, y: 11, width: 20, height: 21))
        fill(shorts, CGRect(x: 4, y: 32, width: 16, height: 11))
        for x in [4, 14] {
            fill(.black, CGRect(x: x, y: 43, width: 6, height: 18))
            for y in stripes { fill(band, CGRect(x: x, y: y, width: 6, height: 2)) }
        }
        return try #require(c.makeImage())
    }

    @Test func recurringDifferentSocksOutweighFalseHelmetColourByTheNet() throws {
        let rect = CGRect(x: 0.25, y: 16.0/192, width: 48.0/128, height: 128.0/192)
        let correct = try kit()
        let wrongFrame = try frame(.red, stripes: [44,46,48,50,52], band: .blue)
        let teammate = try #require(SkaterKit.sample(wrongFrame, rect: rect))
        let profile = SkaterKitProfile([correct, correct, correct])
        #expect(profile.conflictingStripes([correct, teammate, teammate, teammate, teammate]))
        #expect(!profile.conflictingStripes([correct, correct, correct, teammate, teammate]))
        #expect(!profile.conflictingStripes([teammate, teammate]))
        #expect(!SkaterKitProfile([correct]).conflictingStripes([teammate, teammate, teammate]))
    }

    @Test func offCentreHelmetAndSockBandsTravelWithThePerson() throws {
        let box = CGRect(x: 0.25, y: 16.0/192, width: 48.0/128, height: 128.0/192)
        let bent = try frame(.red, helmetX: 18)
        let upright = try frame(.red)
        let teammate = try frame(.black, stripes: [])
        let seed = PlayerBox(time: 0, rect: box, selected: true)
        var tracker = SkaterTracker(seed: seed, color: .black)
        _ = tracker.process(bent, at: 0)
        #expect(tracker.kitEvidence(upright, at: box)?.equipment == true)
        #expect(!tracker.canCorrect(to: box, in: teammate))
        #expect(ShiftDetector.reacquire(tracker, near: seed, at: 0.5, in: teammate) { _,_,_ in [box] } == nil)
        var weak = SkaterTracker(seed: PlayerBox(time: 0, rect: box), color: .black,
                                 profile: SkaterKitProfile([try kit()]))
        #expect(weak.process(teammate, at: 0) == nil)
    }

    @Test func trustedAnchorOutranksPreviousHelmetDuringMotionAndRecovery() throws {
        let blue = try frame(.blue), red = try frame(.red)
        let rect = CGRect(x: 0.25, y: 16.0/192, width: 48.0/128, height: 128.0/192)
        for manual in [true, false] {
            let seed = PlayerBox(time: 1, rect: rect, numberSeen: !manual, selected: manual)
            let previous = SkaterKitProfile([try kit(.red)])
            var tracker = SkaterTracker(seed: seed, color: .black, profile: previous)
            let first = tracker.process(blue, at: 1)
            #expect(first == seed)
            let next = tracker.process(blue, at: 1.08)
            #expect(next != nil)
            #expect(tracker.canCorrect(to: rect, in: blue))
            #expect(!tracker.canCorrect(to: rect, in: red))
            let wrong = ShiftDetector.reacquire(tracker, near: seed, at: 1.8, in: red) { _,_,_ in [rect] }
            let right = ShiftDetector.reacquire(tracker, near: seed, at: 1.8, in: blue) { _,_,_ in [rect] }
            #expect(wrong == nil && right?.rect == rect)
        }
    }

    @Test func matchingSocksBreakCloseContestButIdenticalKitsDoNot() throws {
        let original = try frame(.red)
        let profile = SkaterKitProfile([try kit()])
        let a = CGRect(x: 144.0/384, y: 16.0/192, width: 48.0/384, height: 128.0/192)
        let b = a.offsetBy(dx: 56.0/384, dy: 0)
        let seed = PlayerBox(time: 0, rect: a, numberSeen: true)
        func pair(_ first: CGImage) throws -> CGImage {
            let c = try #require(CGContext(data: nil, width: 384, height: 192, bitsPerComponent: 8, bytesPerRow: 1536,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.setFillColor(gray: 0.82, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: 384, height: 192))
            let region = CGRect(x: 32, y: 16, width: 48, height: 128)
            c.draw(try #require(first.cropping(to: region)), in: CGRect(x: 144, y: 48, width: 48, height: 128))
            c.draw(try #require(original.cropping(to: region)), in: CGRect(x: 200, y: 48, width: 48, height: 128))
            return try #require(c.makeImage())
        }
        let twins = try pair(original)
        let opponents = try pair(frame(.red, stripes: []))
        var tracker = SkaterTracker(seed: seed, color: .black, profile: profile)
        _ = tracker.process(twins, at: 0)
        let tie = ShiftDetector.reacquire(tracker, near: seed, at: 1, in: twins) { _,_,_ in [a,b] }
        let resolved = ShiftDetector.reacquire(tracker, near: seed, at: 1, in: opponents) { _,_,_ in [a,b] }
        #expect(tie == nil)
        #expect(resolved?.rect == b)
    }

    @Test func trustedProfileSuppliesTheSockPatternMissingAtTheAnchor() throws {
        let blurred = try frame(.red, stripes: [])
        let sharp = try frame(.red)
        let rect = CGRect(x: 0.25, y: 16.0/192, width: 48.0/128, height: 128.0/192)
        let seed = PlayerBox(time: 0, rect: rect, numberSeen: true)
        var local = SkaterTracker(seed: seed, color: .black)
        var known = SkaterTracker(seed: seed, color: .black, profile: SkaterKitProfile([try kit()]))
        _ = local.process(blurred, at: 0)
        _ = known.process(blurred, at: 0)
        let localLook = try #require(local.kitEvidence(sharp, at: rect))
        let knownLook = try #require(known.kitEvidence(sharp, at: rect))
        #expect(!localLook.distinctive && knownLook.distinctive)
        #expect(knownLook.score > localLook.score)
    }

    @Test func exposureDistanceAndShiftedSockBands() throws {
        let source = try kit()
        let dim = try kit(stripes: [45,50], brightness: 0.71, scale: 0.5)
        let profile = SkaterKitProfile([source])
        let score = try #require(profile.similarity(to: dim))
        #expect(score >= 0.78 && score <= 1)
        #expect(profile.distinctiveMatch(to: dim))
        let encoded = try JSONEncoder().encode(source)
        #expect(try JSONDecoder().decode(SkaterKit.self, from: encoded) == source)
    }

    @Test func helmetAndSockDisagreementsLowerScores() throws {
        let source = try kit()
        let profile = SkaterKitProfile([source])
        for colour in [Colour.black, .blue, .white, .yellow] {
            let teammate = try kit(colour)
            let score = try #require(profile.similarity(to: teammate))
            #expect(score < 0.50)
            #expect(!profile.distinctiveMatch(to: teammate))
        }
        let wrongShorts = try kit(shorts: .red)
        #expect(!profile.distinctiveMatch(to: wrongShorts))
        let wrongTeam = try kit(shirt: .white)
        #expect(!profile.distinctiveMatch(to: wrongTeam))
        let plain = try kit(stripes: [])
        let wrongPattern = try kit(stripes: [54])
        let plainScore = try #require(source.similarity(to: plain))
        let stripeScore = try #require(source.similarity(to: wrongPattern))
        #expect(plainScore < 0.78)
        #expect(stripeScore < 0.78)
        #expect(!profile.distinctiveMatch(to: plain))
    }

    @Test func changedEquipmentRequiresItsOwnTrustedExample() throws {
        let original = try kit()
        let replacement = try kit(.blue, shorts: .red)
        let before = SkaterKitProfile([original])
        #expect(!before.distinctiveMatch(to: replacement))
        let after = SkaterKitProfile([original, replacement])
        #expect(after.distinctiveMatch(to: replacement))
        #expect(after.distinctiveMatch(to: original))
        let torso = try kit(torso: true)
        let torsoScore = try #require(after.similarity(to: torso))
        #expect(torsoScore > 0.78)
        #expect(!after.distinctiveMatch(to: torso))
        #expect(SkaterKitProfile([]).similarity(to: torso) == nil)
        #expect(SkaterKitProfile([]).isEmpty)
    }

    @Test func blankPatchCannotSupplyAnIdentity() throws {
        let c = try #require(CGContext(data: nil, width: 50, height: 80, bitsPerComponent: 8, bytesPerRow: 200,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(gray: 0.88, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 50, height: 80))
        let frame = try #require(c.makeImage())
        #expect(SkaterKit.sample(frame, rect: CGRect(x: 0, y: 0, width: 1, height: 1)) == nil)
        #expect(SkaterKit.sample(frame, rect: CGRect(x: 0, y: 0, width: 0.05, height: 0.3)) == nil)
    }
}
