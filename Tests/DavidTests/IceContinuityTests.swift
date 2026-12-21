import Foundation
import Testing
@testable import David

@Suite("冰场投影与镜头切换")
struct IceContinuityTests {
    private let corners = [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
    private func view(_ time: Double, shift: Double = 0) -> IceZoneSample {
        IceZoneSample(time: time, zone: .left, goal: CGPoint(x: 0.2 + shift, y: 0.55),
                      blue: IceBlueLine(slope: -0.2, intercept: 0.91 + shift), confidence: 0.92)
    }
    private func track(_ times: [Double], x: Double = 0.4) -> RinkPlay {
        var token = RinkToken(role: .focus)
        token.samples = times.map { RinkSample(time: $0, point: CGPoint(x: x, y: 0.62), detected: true) }
        return RinkPlay(tokens: [token])
    }
    private func timeline(_ samples: [IceZoneSample], area: IceZone? = nil,
                          setups: [RinkRegistration] = []) -> IceTimeline {
        let coverage = IceCoverage(start: 0, end: 5, samples: samples)
        return IceTimeline(board: RinkBoard(calibrations: setups, coverage: coverage, area: area))
    }

    @Test func adviceRequiresCorroboratedLandmarks() {
        let anchored = timeline([view(0), view(0.5, shift: 0.04)])
        for t in [0.0, 0.1, 0.49, 0.5] { #expect(anchored.hasReliableGeometry(at: t)) }
        for t in [-0.1, 0.7, 10, Double.nan] { #expect(!anchored.hasReliableGeometry(at: t)) }
        #expect(!timeline([], area: .left).hasReliableGeometry(at: 0.2))
        #expect(!timeline([view(0)]).hasReliableGeometry(at: 0))
        #expect(!timeline([view(0), view(0.5)], area: .right).hasReliableGeometry(at: 0.2))
        #expect(!timeline([view(0), view(2)]).hasReliableGeometry(at: 0.2))
        var weak = view(0.5)
        weak.confidence = 0.52
        #expect(!timeline([view(0), weak]).hasReliableGeometry(at: 0.2))
    }

    @Test func clipEdgesMayDifferFromDecodedFramesButNotExtendBeyondCoverage() {
        let samples = [view(0.035),view(0.5),view(0.96)]
        let good = IceTimeline(board:RinkBoard(coverage:IceCoverage(start:0,end:1,samples:samples)))
        for t in [0.0, 0.02, 0.98, 1.0] { #expect(good.hasReliableGeometry(at:t)) }
        for t in [-0.01,1.01] { #expect(!good.hasReliableGeometry(at:t)) }
        #expect(!timeline(samples).hasReliableGeometry(at:1.0))
    }

    @Test func panWithCorrespondingSkateMotionKeepsThePlayerInPlace() throws {
        let camera = timeline([view(0), view(0.5, shift: 0.04)])
        var image = track([0, 0.1, 0.2, 0.3, 0.4, 0.5])
        for i in image.tokens[0].samples.indices {
            image.tokens[0].samples[i].point?.x += 0.008 * Double(i)
        }
        let projected = camera.project(image).tokens[0]
        let initial = try #require(projected.samples.first?.point)
        for sample in projected.samples {
            let p = try #require(sample.point)
            #expect(sample.breakBefore != true)
            #expect(hypot(p.x - initial.x, p.y - initial.y) < 1e-6)
        }
    }

    @Test func losingOrReplacingAnAnchorBreaksTheTrailWithinOneZone() {
        var lostGoal = view(0.5), lostLine = view(0.5), zoom = view(0.5)
        lostGoal.goal = nil
        lostLine.blue = nil
        zoom.blue = IceBlueLine(slope: -0.2, intercept: 0.74)
        for after in [lostGoal, lostLine, view(0.5, shift: 0.26), zoom] {
            let camera = timeline([view(0), after])
            let projected = camera.project(track([0.20, 0.30])).tokens[0]
            #expect(projected.samples[1].breakBefore == true)
            #expect(projected.position(at: 0.25, proposed: false) == nil)
            #expect(projected.trail(at: 0.30, proposed: false).count == 1)
            #expect(!camera.hasReliableGeometry(at: 0.25))
        }
    }

    @Test func fixedCalibrationWinsUntilChangedAndCannotBeReplacedByASingleFrame() {
        let fixed = RinkRegistration(time: 0, image: corners, ice: corners, fixed: true)
        let single = RinkRegistration(time: 0.35, image: corners, ice: corners, fixed: false)
        let camera = timeline([view(0), view(0.5, shift: 0.26)], setups: [fixed, single])
        #expect(camera.hasReliableGeometry(at: 0.25))
        #expect(!camera.hasReliableGeometry(at: 0.35))
        #expect(!camera.hasReliableGeometry(at: 0.40))
        let projected = camera.project(track([0.20, 0.30, 0.40])).tokens[0]
        #expect(projected.samples[1].breakBefore != true)
        #expect(projected.samples[2].breakBefore == true)
        #expect(projected.samples[1].registration == fixed.id)
        #expect(projected.samples[2].registration == nil)
        let last = camera.project(track([0.30])).tokens[0]
        #expect(last.position(at: 0.36, proposed: false) == nil)
    }

    @Test func skatesAboveTheBoardsCannotAppearOnIce() {
        var a = view(0), b = view(0.5)
        a.boards = [0.42, 0.47, 0.53]
        b.boards = a.boards
        let camera = timeline([a,b])
        var image = track([0.1, 0.2, 0.3])
        image.tokens[0].samples[1].point?.y = 0.40
        let projected = camera.project(image).tokens[0]
        #expect(projected.samples[1].point == nil)
        #expect(projected.trail(at: 0.3, proposed: false).count == 1)
        let legacy = camera.project(image, frozenAt: 0.2).tokens[0]
        #expect(legacy.samples[1].point != nil)
    }

    @Test func weakAreaFlipsAndMissingPlateDoNotMoveAStationaryTeam() throws {
        let a = IceZoneSample(time:0,zone:.unknown,confidence:0,boards:[0.37,0.37,0.37])
        let b = IceZoneSample(time:0.5,zone:.left,goal:CGPoint(x:0.32,y:0.6),
                              confidence:0.63,cameraShift:CGPoint(x:0.08,y:0.04))
        let c = IceZoneSample(time:1,zone:.right,confidence:0.52,boards:[0.39,0.39,0.39],
                              cameraShift:CGPoint(x:-0.04,y:-0.02))
        let camera = timeline([a,b,c])
        let times = (0...10).map { Double($0)/10 }
        var image = track(times)
        let speeds = CameraMotion(samples:[a,b,c])
        for i in times.indices {
            let shift = try #require(speeds.shift(from:0,to:times[i]))
            image.tokens[0].samples[i].point = CGPoint(x:0.35+shift.x,y:0.61+shift.y)
        }
        var partner = RinkToken(role:.teammate)
        partner.samples = image.tokens[0].samples.map { s in
            var moved = s
            moved.point?.x += 0.25
            return moved
        }
        image.tokens.append(partner)
        let output = camera.project(image)
        for (n, token) in output.tokens.enumerated() {
            let start = try #require(token.samples.first?.point)
            for (i, s) in token.samples.enumerated() {
                let p = try #require(s.point)
                #expect(hypot(p.x-start.x,p.y-start.y) < 0.000001)
                #expect(s.breakBefore != true && !camera.hasReliableGeometry(at:s.time))
                let map = camera.map(at:s.time)
                let restored = try JSONDecoder().decode(IceMap.self,from:JSONEncoder().encode(map))
                let back = try #require(restored.image(p))
                let raw = try #require(image.tokens[n].samples[i].point)
                #expect(hypot(back.x-raw.x,back.y-raw.y) < 0.000001)
            }
        }
        #expect(camera.map(at:0.5).projectOnIce(CGPoint(x:0.5,y:0.30)) == nil)
    }

    @Test func corroboratedBackgroundBridgesOneMissingLandmark() throws {
        let first = view(0)
        let missed = IceZoneSample(time:0.5,zone:.unknown,confidence:0,cameraShift:CGPoint(x:0.03,y:0))
        var end = view(1,shift:0.06)
        end.cameraShift = CGPoint(x:0.03,y:0)
        let camera = timeline([first,missed,end])
        let initial = try #require(camera.map(at:0).projectOnIce(CGPoint(x:0.4,y:0.60)))
        let middle = try #require(camera.map(at:0.5).projectOnIce(CGPoint(x:0.43,y:0.60)))
        #expect(hypot(initial.x-middle.x,initial.y-middle.y) < 1e-6)
        #expect(!timeline([first,missed]).hasReliableGeometry(at:0.45))
    }

    @Test func teammateCannotTeleportAndReturnOrHangAcrossCut() throws {
        var mate = RinkToken(role:.teammate)
        mate.samples = track([0,0.1,0.2,0.3]).tokens[0].samples
        mate.samples[1].point?.x = 0.98
        let output = IceTimeline().project(RinkPlay(tokens:[mate])).tokens[0]
        #expect(output.samples[1].point == nil)
        #expect(output.position(at:0.08,proposed:false) == nil)
        #expect(output.position(at:0.13,proposed:false) == nil)
        let start = try #require(output.samples[0].point)
        #expect(output.position(at:0.2,proposed:false)?.point == start)
        var cut = RinkToken(role:.teammate)
        cut.samples = track([0.2,0.3]).tokens[0].samples
        let camera = timeline([view(0),view(0.5,shift:0.30)])
        let next = camera.project(RinkPlay(tokens:[cut])).tokens[0]
        #expect(next.position(at:0.25,proposed:false) == nil)
        #expect(next.samples[1].breakBefore == true)
    }

    @Test func changingRegionsBeforeReliableAnchorsDoesNotTeleportTheTeam() throws {
        let first = IceZoneSample(time:0,zone:.left,confidence:0.52)
        let second = IceZoneSample(time:0.5,zone:.right,confidence:0.54)
        let camera = timeline([first,second,view(1),view(1.5)])
        let p = CGPoint(x:0.51,y:0.64)
        #expect(camera.map(at:0).projectOnIce(p) == camera.map(at:0.5).projectOnIce(p))
        #expect(!camera.hasReliableGeometry(at:0.5))
        #expect(camera.hasReliableGeometry(at:1.2))
        #expect(camera.map(at:1.2).goal != nil)
    }

    @Test func weakAreaVotingKeepsTheActualBoardBoundary() throws {
        let plate = [0.46,0.48,0.50]
        let weak = IceZoneSample(time:0.5,zone:.right,confidence:0.4,boards:plate)
        let samples = IceZoneDetector.stabilized([view(0),weak,view(1)])
        #expect(samples[1].zone == .left)
        #expect(samples[1].boards == plate)
        let camera = IceMap(sample:samples[1])
        #expect(camera.projectOnIce(CGPoint(x:0.8,y:0.40)) == nil)
    }
}
