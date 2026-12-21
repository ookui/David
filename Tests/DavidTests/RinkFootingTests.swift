import Testing
import Foundation
import CoreGraphics
@testable import David

@Suite("冰面、队服与非目标球员连续性")
struct RinkFootingTests {
    private func makeImage(_ draw: (CGContext) -> Void) throws -> CGImage {
        let c = try #require(CGContext(data:nil,width:448,height:252,bitsPerComponent:8,bytesPerRow:448*4,
                                       space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        c.translateBy(x:0,y:252)
        c.scaleBy(x:1,y:-1)
        draw(c)
        return try #require(c.makeImage())
    }

    @Test func aCoachOrSpectatorMustHaveIceUnderTheirFeet() throws {
        let image = try makeImage { c in
            c.setFillColor(gray:0.90,alpha:1)
            c.fill(CGRect(x:0,y:0,width:448,height:252))
            c.setFillColor(red:0.97,green:0.78,blue:0.01,alpha:1)
            c.fill(CGRect(x:0,y:119,width:448,height:6))
            c.setFillColor(gray:0.16,alpha:1)
            c.fill(CGRect(x:0,y:214,width:448,height:38))
            c.fill(CGRect(x:100,y:54,width:21,height:52))
            c.fill(CGRect(x:210,y:97,width:21,height:52))
            c.fill(CGRect(x:310,y:150,width:52,height:70))
        }
        let surface = try #require(RinkPlayerDetector.Surface(image))
        func box(_ x:Double,_ y:Double,_ w:Double = 21,_ h:Double = 52) -> CGRect {
            CGRect(x:x/448,y:y/252,width:w/448,height:h/252)
        }
        #expect(abs((surface.farEdge(at:0.25) ?? 0)-125.0/252) < 0.01)
        #expect(!surface.supports(box(100,54),focus:nil))
        #expect(surface.supports(box(210,97),focus:nil))
        #expect(!surface.supports(box(310,150,52,70),focus:nil))
    }

    @Test func shirtNeedsBroadClothEvidenceAndAConfirmedSelectedColour() throws {
        let shirt = try makeImage { c in
            c.setFillColor(red:0.75,green:0.03,blue:0.07,alpha:1)
            c.fill(CGRect(x:0,y:0,width:448,height:252))
            c.setFillColor(red:0.04,green:0.12,blue:0.54,alpha:1)
            c.fill(CGRect(x:0,y:56,width:448,height:17))
        }
        var inferred = RinkPlayerDetector.TeamJersey(color:.any)
        inferred.observe(shirt,rect:ShiftDetector.unit)
        #expect(inferred.color == .any)
        inferred.observe(shirt,rect:ShiftDetector.unit)
        #expect(inferred.color == .red)
        let ref = try #require(inferred.reference)
        #expect(ref.x > ref.z)
        let same = try #require(RinkPlayerDetector.Observation(shirt,rect:ShiftDetector.unit,color:.red,reference:ref))
        let other = try #require(RinkPlayerDetector.Observation(shirt,rect:ShiftDetector.unit,color:.blue))
        #expect(same.role == .teammate && !same.hasSkates)
        #expect(other.role != .teammate)
        var explicit = RinkPlayerDetector.TeamJersey(color:.blue)
        explicit.observe(shirt,rect:ShiftDetector.unit)
        explicit.observe(shirt,rect:ShiftDetector.unit)
        #expect(explicit.color == .blue && explicit.reference == nil)
    }

    @Test func distantNavyAndNumberInkRequireEvidenceOfBothColours() throws {
        func jersey(_ redColumns: Int) throws -> CGImage {
            try makeImage { c in
                c.setFillColor(red:0.17,green:0.105,blue:0.17,alpha:1)
                c.fill(CGRect(x:0,y:0,width:448,height:252))
                c.setFillColor(red:0.43,green:0.18,blue:0.19,alpha:1)
                c.fill(CGRect(x:112,y:0,width:28*redColumns,height:252))
            }
        }
        let broad = try jersey(3)
        var jerseyModel = RinkPlayerDetector.TeamJersey(color:.blue)
        jerseyModel.observe(broad,rect:ShiftDetector.unit)
        jerseyModel.observe(broad,rect:ShiftDetector.unit)
        let reference = try #require(jerseyModel.reference)
        let accent = try #require(jerseyModel.accent)
        let numbered = try #require(RinkPlayerDetector.Observation(try jersey(6),rect:ShiftDetector.unit,
                                     color:.blue,reference:reference,accent:accent))
        let redOnly = try #require(RinkPlayerDetector.Observation(try jersey(8),rect:ShiftDetector.unit,
                                     color:.blue,reference:reference,accent:accent))
        #expect(numbered.role == .teammate)
        #expect(redOnly.role != .teammate)
        #expect(!RinkPlayerDetector.Observation.matches(SIMD3(0.33,0.31,0.36),color:.blue))
    }

    private func skater(_ x:Double,_ role:RinkRole = .teammate) -> RinkPlayerDetector.Observation {
        .init(rect:CGRect(x:x-0.025,y:0.45,width:0.05,height:0.16),role:role,
              shirt:SIMD3(repeating:0.2),helmet:SIMD3(repeating:0.44))
    }

    @Test func unambiguousMissBridgesDisplayButNotTacticalSnapshots() throws {
        var linker = RinkPlayerDetector.Linker()
        linker.add([skater(0.3)],time:0)
        linker.add([skater(0.32)],time:0.25)
        linker.add([],time:0.5)
        linker.add([skater(0.36)],time:0.75)
        linker.add([skater(0.38)],time:1)
        let player = try #require(linker.tokens().first)
        #expect(player.samples.map(\.time) == [0,0.25,0.75,1])
        let shown = try #require(player.position(at:0.5,proposed:false)?.point)
        #expect(abs(shown.x-0.34) < 0.0001)
        #expect(player.position(at:0.55,proposed:false,causal:true) == nil)
        #expect(player.trail(at:0.8,proposed:false).count >= 3)
    }

    @Test func noTeleportOnShortTimestampOrIdenticallyBrightOpponent() {
        var linker = RinkPlayerDetector.Linker()
        for (t,x) in [(0.0,0.30),(0.25,0.30),(0.32,0.397),(0.5,0.31),(0.75,0.32)] {
            linker.add([skater(x)],time:t)
        }
        #expect(linker.tokens().count == 1)
        #expect(linker.tokens().first?.samples.map(\.time) == [0,0.25,0.5,0.75])
        linker.add([skater(0.32,.opponent)],time:1)
        linker.add([skater(0.32,.opponent)],time:1.25)
        #expect(Set(linker.tokens().map(\.role)) == [.teammate,.opponent])
    }

    @Test func legacyDetectionsRequireRescanButRetainManualIdentity() throws {
        var token = RinkToken(role:.teammate)
        token.samples = [RinkSample(time:0,point:CGPoint(x:0.2,y:0.5)),RinkSample(time:0.25,point:CGPoint(x:0.22,y:0.5))]
        var cache = DetectedPlayers(start:0,end:1,color:.red,focus:[],tokens:[token])
        #expect(cache.matches(start:0,end:1,color:.red,boxes:[]))
        cache.version = nil
        let restored = try JSONDecoder().decode(DetectedPlayers.self,from:JSONEncoder().encode(cache))
        #expect(!restored.matches(start:0,end:1,color:.red,boxes:[]))
        var new = token
        new.id = UUID()
        #expect(RinkPlayerDetector.reusingIDs([new],from:restored.tokens).first?.id == token.id)
    }
}
