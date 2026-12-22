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
        // One missed sample beside the other skater is bridged for display
        // because the path resumes exactly where it was heading.
        let hidden = try #require(left.position(at: 4, proposed: false)?.point)
        #expect(abs(hidden.x - 0.5) < 0.01)
        #expect(left.position(at: 4.375, proposed: false)?.point != nil)
        // Tactical snapshots still never see a guessed position.
        #expect(left.position(at: 4.1, proposed: false, causal: true) == nil)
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

    @Test func shortLossKeepsIdentityAndBridgesTheDisplay() throws {
        var linker = RinkPlayerDetector.Linker()
        // Three detections in a row are missed with nobody nearby.
        for i in 0...8 {
            linker.add((3...5).contains(i) ? [] : [person(0.2 + Double(i)*0.01)], time: Double(i)/4)
        }
        let paths = linker.tokens()
        try #require(paths.count == 1)
        let path = try #require(paths.first)
        #expect(path.samples.count == 6)
        #expect(path.position(at: 1.0, proposed: false)?.point != nil)
    }

    @Test func fragmentsOfOnePathAreJoinedButNeverAcrossACutOrTeam() throws {
        var linker = RinkPlayerDetector.Linker()
        // Hidden for two seconds, then seen again further along the same line.
        for i in 0...13 {
            linker.add((4...10).contains(i) ? [] : [person(0.2 + Double(i)*0.01)], time: Double(i)/4)
        }
        #expect(linker.tokens().count == 1)
        #expect(linker.tokens().first?.samples.count == 7)
        #expect(linker.tokens().first?.samples.last?.time == 3.25)
        // The long gap is not drawn as a glide.
        #expect(linker.tokens().first?.position(at: 2.0, proposed: false) == nil)

        var cut = RinkPlayerDetector.Linker()
        for i in 0...12 { cut.add((4...9).contains(i) ? [] : [person(0.2)], time: Double(i)/4, cut: i == 10) }
        #expect(cut.tokens().count == 2)

        var teams = RinkPlayerDetector.Linker()
        for i in 0...12 {
            teams.add((4...9).contains(i) ? [] : [person(0.2, role: i < 4 ? .teammate : .opponent)], time: Double(i)/4)
        }
        #expect(Set(teams.tokens().map(\.role)) == [.teammate, .opponent])
    }

    @Test func hiddenSkatesContinueButNeverStartAPath() {
        var hidden = person(0.5)
        hidden.hasSkates = false
        var linker = RinkPlayerDetector.Linker()
        linker.add([person(0.3)], time: 0)
        linker.add([person(0.31)], time: 0.25)
        linker.add([person(0.32), hidden], time: 0.5)
        linker.add([{ var p = person(0.33); p.hasSkates = false; return p }(), hidden], time: 0.75)
        let paths = linker.tokens()
        #expect(paths.count == 1)
        #expect(paths.first?.samples.count == 4)
    }

    @Test func smoothingRemovesJitterWithoutBendingAStraightRun() {
        var samples: [RinkSample] = []
        for i in 0..<12 {
            let jitter = i.isMultiple(of: 2) ? 0.006 : -0.006
            samples.append(RinkSample(time: Double(i)/12, point: CGPoint(x: 0.2 + Double(i)*0.01, y: 0.5 + jitter),
                                      detected: true))
        }
        let smooth = TrackSmoothing.smoothed(samples, role: .focus)
        let inner = smooth[3..<9].compactMap(\.point)
        #expect(inner.allSatisfy { abs($0.y - 0.5) < 0.003 })
        // A straight line stays where it was, including at the ends.
        for (a, b) in zip(samples, smooth) { #expect(abs((a.point?.x ?? 0) - (b.point?.x ?? 1)) < 0.0005) }
        var broken = samples
        broken[6].breakBefore = true
        broken[6].point = CGPoint(x: 0.8, y: 0.2)
        let split = TrackSmoothing.smoothed(broken, role: .focus)
        #expect(abs((split[5].point?.x ?? 0) - 0.25) < 0.003)
    }

    @Test func aSprintSeenForTheFirstTimeIsOnePath() throws {
        // A body length and a half per quarter second, as on a breakaway.
        var linker = RinkPlayerDetector.Linker()
        let h = 0.065
        for i in 0...6 {
            let x = 0.75 - 0.055*Double(i)
            linker.add([RinkPlayerDetector.Observation(rect: CGRect(x: x-0.012, y: 0.55-h, width: 0.024, height: h), role: .opponent,
                                                       shirt: SIMD3(repeating: 0.8), helmet: SIMD3(0.7,0.6,0.1))], time: Double(i)/4)
        }
        let paths = linker.tokens()
        #expect(paths.count == 1)
        #expect(paths.first?.samples.count == 7)
    }

    @Test func perspectiveTellsTwoPeopleInOneBox() {
        var view = RinkPlayerDetector.Perspective()
        func body(_ x: Double, _ foot: Double, _ scale: Double = 1) -> CGRect {
            let h = 0.4*(foot-0.42)*scale
            return CGRect(x: x-0.1*h, y: foot-h, width: 0.24*h, height: h)
        }
        view.learn([body(0.2,0.56), body(0.3,0.62), body(0.5,0.66), body(0.8,0.93)])
        #expect(abs((view.height(skates: 0.66) ?? 0) - 0.096) < 0.01)
        // The box of both reaches from the far head to the near skates.
        let far = body(0.40,0.60), near = body(0.415,0.66), both = far.union(near)
        let kept = RinkPlayerDetector.separate([both, near], perspective: view, aspect: 16.0/9)
        #expect(kept == [near])
        // Legs cut out by a window edge are not a second person.
        let legs = CGRect(x: near.minX, y: near.midY, width: near.width, height: near.height/2)
        #expect(RinkPlayerDetector.separate([near, legs], perspective: view, aspect: 16.0/9) == [near])
        // Somebody whose skates are below the picture.
        let foot = view.skates(top: 0.82) ?? 0
        #expect(foot > 0.98 && foot < 1.06)
    }

    /// Skaters far enough apart that nobody is confused with a neighbour.
    private func followed(_ people: [(role: (Int) -> RinkRole, chest: Double, still: Bool)], darkest: Double = 0.05) -> [RinkToken] {
        var linker = RinkPlayerDetector.Linker()
        for i in 0..<12 {
            linker.add(people.enumerated().map { k, one in
                var p = person(0.08+0.15*Double(k)+(one.still ? 0 : 0.01*Double(i)), role: one.role(i))
                p = Person(rect: p.rect, role: p.role, shirt: SIMD3(repeating: one.chest), helmet: p.helmet)
                p.chest = one.chest
                p.darkest = darkest
                return p
            }, time: Double(i)/4)
        }
        return linker.tokens().sorted { ($0.samples[0].point?.x ?? 0) < ($1.samples[0].point?.x ?? 0) }
    }

    @Test func unclearShirtsAreDecidedByComparingWithBothTeams() {
        let paths = followed([({ _ in .teammate },0.17,false),({ _ in .teammate },0.2,false),
                              ({ _ in .opponent },0.58,false),({ _ in .opponent },0.62,false),
                              // White with a large black number: mostly read as ours.
                              ({ $0 % 3 == 0 ? .unknown : .teammate },0.5,false)])
        #expect(paths.map(\.role) == [.teammate,.teammate,.opponent,.opponent,.opponent])
        // Every single frame agrees and the shirt is only half as bright.
        let edge = followed([({ _ in .teammate },0.17,false),({ _ in .teammate },0.2,false),
                             ({ _ in .opponent },0.58,false),({ _ in .opponent },0.62,false),({ _ in .teammate },0.42,false)])
        #expect(edge.last?.role == .teammate)
        // Somebody no single frame could place is left open.
        let official = followed([({ _ in .teammate },0.17,false),({ _ in .teammate },0.2,false),
                                 ({ _ in .opponent },0.58,false),({ _ in .opponent },0.62,false),({ _ in .unknown },0.5,false)])
        #expect(official.last?.role == .unknown)
        // One team alone gives nothing to compare with.
        let alone = followed([({ _ in .teammate },0.17,false),({ _ in .teammate },0.2,false),({ _ in .unknown },0.6,false)])
        #expect(alone.count == 3 && alone.last?.role == .unknown)
    }

    @Test func aGoalPostIsNotASkater() {
        let teams: [(role: (Int) -> RinkRole, chest: Double, still: Bool)] = [
            ({ _ in .teammate },0.17,false),({ _ in .teammate },0.2,true),({ _ in .opponent },0.58,false),({ _ in .opponent },0.62,true)]
        // It never moves and no frame shows either team's shirt.
        #expect(followed(teams+[({ _ in .unknown },0.5,true)]).count == 4)
        // Players who stand still wear a shirt and stay.
        #expect(followed(teams).count == 4)
    }

    @Test func reflectionsInTheGlassAreNotPeople() {
        #expect(followed([({ _ in .opponent },0.5,false)],darkest:0.45).isEmpty)
        #expect(followed([({ _ in .opponent },0.5,false)],darkest:0.2).count == 1)
    }

    @Test func somebodyFoundBesideOurPlayerMustLast() {
        func beside(_ x: Double) -> RinkPlayerDetector.Observation {
            var p = person(x, role: .opponent)
            p.hasSkates = false
            p.beside = true
            return p
        }
        var short = RinkPlayerDetector.Linker(), long = RinkPlayerDetector.Linker()
        for i in 0..<3 { short.add([beside(0.4)], time: Double(i)/4) }
        for i in 0..<5 { long.add([beside(0.4)], time: Double(i)/4) }
        #expect(short.tokens().isEmpty)
        #expect(long.tokens().count == 1)
    }
}
