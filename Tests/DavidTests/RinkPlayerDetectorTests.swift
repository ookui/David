import Foundation
import Testing
import CoreGraphics
@testable import David

@Suite("多人站位检测")
struct RinkPlayerDetectorTests {
    typealias Person = RinkPlayerDetector.Observation

    private func person(_ x: Double, role: RinkRole = .teammate, helmet: Double = 0.5) -> Person {
        let box = CGRect(x: x - 0.025, y: 0.32, width: 0.05, height: 0.16)
        return Person(rect: box, role: role,
                      shirt: SIMD3(repeating: role == .opponent ? 0.8 : 0.2), helmet: SIMD3(repeating: helmet))
    }

    @Test func rescanReusesIDsByPathAndNeverDuplicatesAnIdentity() throws {
        func route(_ positions: [Double], at start: Double = 0) -> RinkToken {
            var token = RinkToken(role: .teammate)
            for (i, x) in positions.enumerated() {
                token.samples.append(RinkSample(time: start + Double(i)/4,
                    point: CGPoint(x: x, y: 0.55), detected: true))
            }
            return token
        }
        let right = route([0.3, 0.4, 0.5, 0.6, 0.7])
        let left = route([0.7, 0.6, 0.5, 0.4, 0.3])
        let fresh = [route([0.601, 0.50, 0.401], at: 0.26),
                     route([0.30, 0.40, 0.50, 0.61, 0.70]),
                     route([0.30, 0.40]), route([0.15, 0.18, 0.5, 0.82])]
        let linked = RinkPlayerDetector.reusingIDs(fresh, from: [right, left])
        #expect(linked.map(\.id) == [left.id, right.id, fresh[2].id, fresh[3].id])
        #expect(linked.map(\.samples) == fresh.map(\.samples))
        #expect(RinkPlayerDetector.reusingIDs(fresh, from: []) == fresh)
        let crossingOnly = route([0.40, 0.50, 0.60], at: 0.25)
        #expect(RinkPlayerDetector.reusingIDs([crossingOnly], from: [left]) == [crossingOnly])
    }

    @Test func crossingTeammatesKeepDistinctPaths() throws {
        var linker = RinkPlayerDetector.Linker()
        for i in 0...8 {
            let dx = Double(i)*0.05
            let first = person(0.3 + dx, helmet: 0.15)
            let second = person(0.7 - dx, helmet: 0.9)
            // Only one skater can be seen in the middle frame.
            let visible = i == 4 ? [first] : (i.isMultiple(of: 2) ? [second,first] : [first,second])
            linker.add(visible, time: 3 + Double(i)/4)
        }
        let players = linker.tokens()
        try #require(players.count == 2)
        #expect(players[0].id != players[1].id)
        let right = try #require(players.first { ($0.samples.first?.point?.x ?? 0) < 0.5 })
        let left = try #require(players.first { $0.id != right.id })
        #expect(right.samples.count == 9)
        #expect(left.samples.count == 8)
        #expect((right.samples.last?.point?.x ?? 0) > 0.68)
        #expect((left.samples.last?.point?.x ?? 1) < 0.32)
        #expect(left.position(at: 4, proposed: false) == nil)
        #expect(left.position(at: 4.375, proposed: false)?.point != nil)
        #expect(left.trail(at: 4.25, proposed: false).count == 1)
    }

    @Test func cameraShiftsAndTeamChanges() throws {
        var linker = RinkPlayerDetector.Linker()
        linker.add([person(0.1),person(0.4,role:.opponent)], time: 0)
        linker.add([person(0.56,role:.opponent),person(0.26)],time: 0.25,drift:CGPoint(x:0.16,y:0))
        // A teammate replacing an opponent at the same spot must get their own identity.
        linker.add([person(0.56)],time: 0.5)
        linker.add([person(0.56)],time: 0.75)
        linker.add([person(0.9)],time: 2.0)
        let players = linker.tokens()
        #expect(players.count == 3)
        let away = try #require(players.first { $0.role == .opponent })
        #expect(away.samples.map(\.time) == [0,0.25])
        #expect(players.allSatisfy { $0.role != .focus && $0.samples.count == 2 })
        let archived = try JSONEncoder().encode(players)
        #expect(try JSONDecoder().decode([RinkToken].self, from: archived) == players)
    }

    @Test func conflictingShirtAndRefereeEvidenceCannotCreateATeammate() {
        var linker = RinkPlayerDetector.Linker()
        linker.add([person(0.3,role:.referee)],time:0)
        linker.add([person(0.3)],time:0.25)
        #expect(linker.tokens().map(\.role) == [.unknown])
    }

    @Test func cameraCutEndsPriorIdentities() throws {
        var linker = RinkPlayerDetector.Linker()
        for i in 0...3 {
            linker.add([person(0.25)], time: Double(i)/4, cut: i == 2)
        }
        let paths = linker.tokens()
        try #require(paths.count == 2)
        #expect(paths[0].id != paths[1].id)
        #expect(paths[0].samples.last?.time == 0.25)
        #expect(paths[1].samples.first?.time == 0.50)
    }

    @Test func removeFocusAndDuplicateTileWithoutRemovingNeighbor() {
        let focus = person(0.40).rect
        let other = person(0.46).rect
        let duplicate = other.offsetBy(dx: 0.004, dy: 0.001)
        let clipped = person(0.7).rect.offsetBy(dx: 0, dy: 0.52)
        let people = RinkPlayerDetector.skaterBoxes([focus,other,duplicate,clipped],
                                                     focus: focus,width: 1920,height: 1080)
        #expect(people.count == 1)
        #expect(abs((people.first?.midX ?? 0) - other.midX) < 0.005)
    }

    @Test func uniformsIncludingShadedWhite() throws {
        func uniform(red: CGFloat, green: CGFloat, blue: CGFloat, own: JerseyColor) throws -> RinkRole {
            let c = try #require(CGContext(data:nil,width:32,height:64,bitsPerComponent:8,bytesPerRow:32*4,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            c.setFillColor(red:red,green:green,blue:blue,alpha:1)
            c.fill(CGRect(x:0,y:0,width:32,height:64))
            let image = try #require(c.makeImage())
            let observation = try #require(Person(image,rect:person(0.3).rect,color:own))
            return observation.role
        }
        #expect(try uniform(red:0.09,green:0.12,blue:0.22,own:.blue) == .teammate)
        #expect(try uniform(red:0.57,green:0.55,blue:0.58,own:.blue) == .opponent)
        #expect(try uniform(red:0.57,green:0.55,blue:0.58,own:.white) == .teammate)
        #expect(try uniform(red:0.09,green:0.12,blue:0.22,own:.any) == .unknown)
    }
}
