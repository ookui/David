import Foundation
import Testing
@testable import David

@Suite("冰面定位与场面判断")
struct PlayReadingTests {
    private let rig = RinkRig(x:0,y:25,z:3.3,lens:-0.11,length:61,width:26)

    /// Paint seen by a known camera, with a few stray marks.
    private func marks(_ pose: RinkPose) -> RinkMarks {
        let sight = RinkSight(rig:rig,pose:pose,shape:9.0/16)
        func seen(_ m: SIMD2<Double>) -> SIMD2<Double>? {
            guard let p = sight.picture(m), (0...1).contains(p.x), (0...1).contains(p.y) else { return nil }
            return SIMD2(Double(p.x)-0.5,(Double(p.y)-0.5)*9/16)
        }
        var out = RinkMarks()
        let hx = rig.length/2, r = RinkRig.corner
        for i in 0...240 {
            let x = -hx+r + (2*hx-2*r)*Double(i)/240
            if let p = seen(SIMD2(x,0)) { out.plate.append(p) }
        }
        for side in [-1.0,1] { for i in 0...60 {
            let a = Double(i)/60 * .pi/2
            if let p = seen(SIMD2(side*(hx-r+r*sin(a)),r-r*cos(a))) { out.plate.append(p) }
        } }
        for side in [-1.0,1] { for i in 0...160 {
            if let p = seen(SIMD2(side*RinkRig.blue,rig.width*Double(i)/160)) { out.blue.append(p) }
        } }
        for i in 0...80 { if let p = seen(SIMD2(0,rig.width*Double(i)/80)) { out.red.append(p) } }
        for i in 0..<12 { out.blue.append(SIMD2(Double(i%5)*0.12-0.3,0.02+Double(i)*0.015)) }
        return out
    }

    @Test func recoversPerspectiveWhileTheCameraTurns() throws {
        let frames = (0..<48).map { i -> (time: Double, marks: RinkMarks) in
            let pan = 0.85*sin(Double(i)/48 * .pi*2)
            return (Double(i)/4,marks(RinkPose(pan:pan,tilt:0.095,roll:0.01,focal:0.56)))
        }
        // The position search is slow without optimization; debug builds start
        // from a nearby rig and still solve every frame.
        #if DEBUG
        let start: RinkRig? = RinkRig(x:0.1,y:25.1,z:3.3,lens:-0.11,length:61,width:26.1)
        #else
        let start: RinkRig? = nil
        #endif
        let solved = try #require(RinkSolver.solve(frames,known:start))
        #expect(solved.poses.compactMap { $0 }.count >= 44)
        var worst = 0.0
        for (i,pose) in solved.poses.enumerated() {
            guard let pose else { continue }
            let truth = RinkSight(rig:rig,pose:RinkPose(pan:0.85*sin(Double(i)/48 * .pi*2),tilt:0.095,roll:0.01,focal:0.56),shape:9.0/16)
            let found = RinkSight(rig:solved.rig,pose:pose,shape:9.0/16)
            for m in [SIMD2(-15.0,8),SIMD2(0,13),SIMD2(16,9),SIMD2(-26,13)] {
                guard let p = truth.picture(m), (0.05...0.95).contains(p.x), (0.05...0.95).contains(p.y), let q = found.metres(p) else { continue }
                worst = max(worst,hypot(q.x-m.x,q.y-m.y))
            }
        }
        #expect(worst < 1.5,"\(worst) m")
        // A second clip from the same tripod reuses the position.
        let again = try #require(RinkSolver.solve(Array(frames.prefix(20)),known:solved.rig))
        #expect(again.rig == solved.rig)
    }

    /// One end filmed from the stands: the far boards, one blue line, the net
    /// and worn circles, as with a phone.
    private let phone = RinkRig(x:-4.8,y:33,z:4.1,lens:-0.04,length:60,width:28)
    private func half(_ pose: RinkPose, net shift: Double = 0) -> RinkMarks {
        let sight = RinkSight(rig:phone,pose:pose,shape:9.0/16)
        func seen(_ m: SIMD2<Double>) -> SIMD2<Double>? {
            guard let p = sight.picture(m), (0...1).contains(p.x), (0...1).contains(p.y) else { return nil }
            return SIMD2(Double(p.x)-0.5,(Double(p.y)-0.5)*9/16)
        }
        var out = RinkMarks()
        let hx = phone.length/2, hy = phone.width/2, r = RinkRig.corner
        for i in 0...160 { if let p = seen(SIMD2(-hx+r+(2*hx-2*r)*Double(i)/160,0)) { out.plate.append(p) } }
        for i in 0...50 {
            let a = Double(i)/50 * .pi/2
            if let p = seen(SIMD2(-hx+r-r*sin(a),r-r*cos(a))) { out.plate.append(p) }
            if let p = seen(SIMD2(-hx,r+(phone.width-2*r)*Double(i)/50)) { out.plate.append(p) }
        }
        for i in 0...160 { if let p = seen(SIMD2(-RinkRig.blue,phone.width*Double(i)/160)) { out.blue.append(p) } }
        for side in [-1.0,1] { for i in 0..<90 where i % 3 != 0 {
            let a = Double(i)/45 * .pi
            if let p = seen(SIMD2(-hx+10+4.5*cos(a),hy+7*side+4.5*sin(a))) { out.faint.append(p) }
        } }
        out.goal = seen(SIMD2(-hx+4,hy)).map { SIMD2($0.x+shift,$0.y) }
        return out
    }
    private func filmed(net shift: Double = 0) -> [(time: Double, marks: RinkMarks)] {
        (0..<12).map { (Double($0)/4,half(RinkPose(pan:-0.62+0.004*Double($0),tilt:0.1,focal:0.82),net:shift)) }
    }

    #if !DEBUG
    @Test func oneEndIsPlacedByItsNetAndCircles() throws {
        let frames = filmed()
        let solved = try #require(RinkSolver.solve(frames))
        #expect(solved.poses.compactMap { $0 }.count >= 11)
        let pose = try #require(solved.poses[6])
        let truth = RinkSight(rig:phone,pose:RinkPose(pan:-0.62+0.024,tilt:0.1,focal:0.82),shape:9.0/16)
        let found = RinkSight(rig:solved.rig,pose:pose,shape:9.0/16)
        for m in [SIMD2(-20.0,8),SIMD2(-26,14),SIMD2(-12,15),SIMD2(-20,21)] {
            let p = try #require(truth.picture(m)), q = try #require(found.metres(p))
            #expect(hypot(q.x-m.x,q.y-m.y) < 1,"\(m) \(q)")
        }
    }

    @Test func aNetInTheWrongPlaceIsNotBelieved() {
        #expect(RinkSolver.solve(filmed(net:0.3)) == nil)
    }
    #endif

    @Test func emptyIceIsNotLocated() {
        let frames = (0..<20).map { (time:Double($0)/4,marks:RinkMarks()) }
        #expect(RinkSolver.solve(frames) == nil)
        var board = RinkBoard()
        board.coverage = IceCoverage(start:0,end:5,samples:(0..<20).map { IceZoneSample(time:Double($0)/4,zone:.unknown) })
        #expect(!IceTimeline(board:board).hasReliableGeometry(at:2))
    }

    @Test func boardAndPictureRoundTripAndGapsStayUnlocated() throws {
        let pose = RinkPose(pan:-0.5,tilt:0.1,focal:0.6)
        var samples = (0..<12).map { IceZoneSample(time:Double($0)/4,zone:.unknown,pose:pose) }
        for i in 5...8 { samples[i].pose = nil }
        var board = RinkBoard()
        board.coverage = IceCoverage(start:0,end:2.75,samples:samples,rig:rig,shape:9.0/16)
        let timeline = IceTimeline(board:board)
        #expect(timeline.hasReliableGeometry(at:0.6))
        #expect(!timeline.hasReliableGeometry(at:1.6))
        let map = timeline.map(at:0.6)
        let ice = CGPoint(x:0.25,y:0.4)
        let p = try #require(map.image(ice)), back = try #require(map.projectOnIce(p))
        #expect(hypot(back.x-ice.x,back.y-ice.y) < 1e-6)
        // The bench in front of the near boards is not on the ice.
        let bench = try #require(RinkSight(rig:rig,pose:RinkPose(pan:0.4,tilt:0.3,focal:0.5),shape:9.0/16).project(CGPoint(x:0.5,y:0.99)))
        #expect(bench.y < 1)
        let restored = try JSONDecoder().decode(IceCoverage.self,from:JSONEncoder().encode(board.coverage))
        #expect(restored == board.coverage)
    }

    @Test func substitutesBehindTheNearBoardsAreNotOnTheIce() throws {
        let pose = RinkPose(pan:0.1,tilt:0.3,focal:0.5)
        var board = RinkBoard()
        board.coverage = IceCoverage(start:0,end:3,samples:(0...12).map { IceZoneSample(time:Double($0)/4,zone:.unknown,pose:pose) },rig:phone,shape:9.0/16)
        let line = IceTimeline(board:board), sight = RinkSight(rig:phone,pose:pose,shape:9.0/16)
        // Filmed from the stands, five metres behind the near boards.
        func standing(_ role: RinkRole, _ y: @escaping (Int) -> Double) throws -> RinkToken {
            var token = RinkToken(role:role)
            token.samples = try (0...12).map { i in
                RinkSample(time:Double(i)/4,point:try #require(sight.picture(SIMD2(-4+0.1*Double(i),y(i)))),detected:true)
            }
            return token
        }
        let bench = try standing(.teammate) { _ in 28.24 }, atBoards = try standing(.opponent) { _ in 26.7 }
        let far = try standing(.referee) { _ in -0.3 }
        let leaving = try standing(.teammate) { $0 < 9 ? 24+0.3*Double($0) : 28.6 }
        let mine = try standing(.focus) { _ in 28.24 }
        let kept = line.withoutBench(RinkPlay(tokens:[bench,atBoards,far,leaving,mine]))
        #expect(kept.tokens.map(\.id) == [atBoards.id,far.id,leaving.id,mine.id])
        #expect(kept.tokens[1].samples.count == 13)
        #expect(kept.tokens[2].samples.last?.time == 2)
        // A position confirmed by hand is never taken away.
        #expect(line.withoutBench(RinkPlay(tokens:[bench]),keeping:[bench.id]).tokens.count == 1)
        // Without a calibrated camera nothing is known about the boards.
        #expect(IceTimeline().withoutBench(RinkPlay(tokens:[bench])).tokens.count == 1)
    }

    private func token(_ role: RinkRole, _ place: (Int) -> CGPoint, count: Int = 40) -> RinkToken {
        var t = RinkToken(role:role)
        if role != .focus { t.id = UUID() }
        for i in 0..<count { t.samples.append(RinkSample(time:Double(i)/4,point:place(i),detected:true)) }
        return t
    }

    @Test func goalkeeperLeavesTheFormationAndShowsOurEnd() throws {
        let keeper = token(.teammate) { CGPoint(x:0.935+0.002*Double($0%3),y:0.5) }
        let wing = token(.teammate) { CGPoint(x:0.3+0.01*Double($0),y:0.3) }
        let forward = token(.teammate) { CGPoint(x:0.55-0.005*Double($0),y:0.7) }
        let focus = token(.focus) { CGPoint(x:0.5-0.005*Double($0),y:0.5) }
        let rival = token(.opponent) { _ in CGPoint(x:0.075,y:0.52) }
        let play = RinkPlay(tokens:[focus,keeper,wing,forward,rival])
        let finder = KeeperFinder(play:play,attack:.right) { _ in true }
        #expect(finder.ownNet == .right)
        #expect(finder.attack == .left)
        #expect(finder.keepers == [keeper.id,rival.id])
        let marked = finder.marking(play)
        let size = CGSize(width:1000,height:500)
        let links = try #require(TeammateLinks.video(play:marked,image:marked,time:1,map:IceMap(sample:nil),size:size))
        #expect(links.targets.count == 2)
        #expect(!links.order.contains(keeper.id))
        // A correction by hand wins over the reading.
        var fixed = play
        fixed.tokens[1].keeper = false
        #expect(finder.marking(fixed).tokens[1].keeper == false)
        #expect(KeeperFinder(play:play) { _ in false }.keepers.isEmpty)
    }

    @Test func lineupIsNotPlayAndShortCrowdsAre() {
        #expect(SceneJudge.scene([Int](repeating:22,count:20)) == .other)
        #expect(SceneJudge.scene([Int](repeating:9,count:20)) == .play)
        #expect(SceneJudge.scene([Int](repeating:9,count:14)+[Int](repeating:15,count:6)) == .play)
        #expect(SceneJudge.scene([20,20]) == nil)
        var clip = Highlight(sourceID:UUID(),start:0,end:10)
        clip.autoScene = .other
        #expect(!clip.isPlay)
        clip.scene = .play
        #expect(clip.isPlay)
    }

    @Test func zonesFollowTheAttackAndSkipUnlocatedTime() {
        let focus = token(.focus,{ $0 < 20 ? CGPoint(x:0.2,y:0.3) : CGPoint(x:0.8,y:0.3) },count:40)
        let right = ShiftStats(clipID:UUID(),start:0,end:10,focus:focus,attack:.right) { _ in true }
        #expect(abs(right.located-9.75) < 1e-6)
        #expect(right.zones[0] == 4.75 && right.zones[2] == 4.75)
        let left = ShiftStats(clipID:UUID(),start:0,end:10,focus:focus,attack:.left) { $0 < 4.6 }
        #expect(left.zones[2] > 4 && left.zones[0] == 0)
        #expect(left.located < 5)
        #expect(abs(left.heat.reduce(0,+)-left.located) < 1e-6)
    }

    private func path(_ role: RinkRole, _ range: ClosedRange<Int>, _ place: (Int) -> CGPoint) -> RinkToken {
        var t = RinkToken(role:role)
        t.id = UUID()
        for i in range { t.samples.append(RinkSample(time:Double(i)/4,point:place(i),detected:true)) }
        return t
    }

    @Test func aLostSkaterIsJoinedAndNotShownAsSomebodyNew() throws {
        // One skater, 4 m/s, unseen for a second and then found as a new identity.
        func skate(_ i: Int) -> CGPoint { CGPoint(x:0.2+Double(i)/60,y:0.4) }
        let a = path(.teammate,0...12,skate), b = path(.teammate,17...30,skate)
        // The other team at the same spot, and a blink.
        let rival = path(.opponent,13...30) { CGPoint(x:0.2+Double($0)/60,y:0.45) }
        let blink = path(.opponent,8...9) { _ in CGPoint(x:0.8,y:0.8) }
        let steady = SteadyPlay(play:RinkPlay(tokens:[a,b,rival,blink])) { _ in true }
        #expect(steady.play.tokens.count == 2)
        let mate = try #require(steady.play.tokens.first { $0.role == .teammate })
        #expect(Set(steady.ids(for:mate.id)) == [a.id,b.id])
        let p = try #require(mate.position(at:3.6,proposed:false)?.point)
        #expect(abs(p.x-(0.2+3.6*4/60)) < 0.01)
        #expect(steady.presence(mate.id,at:0) == 1)
        #expect(steady.presence(mate.id,at:2) == 1)
        #expect(steady.presence(mate.id,at:3.6) < 0.6)
        // Gone at the end: fades out, then nothing.
        #expect(steady.presence(mate.id,at:7.8) > 0 && steady.presence(mate.id,at:7.8) < 1)
        #expect(steady.presence(mate.id,at:9) == 0)
    }

    @Test func aPathIsNotJoinedAcrossTheRinkOrAHiddenPlayer() {
        let a = path(.teammate,0...8) { _ in CGPoint(x:0.2,y:0.4) }
        let far = path(.teammate,10...20) { _ in CGPoint(x:0.6,y:0.4) }
        #expect(SteadyPlay(play:RinkPlay(tokens:[a,far])) { _ in true }.play.tokens.count == 2)
        var hidden = a
        hidden.samples.append(RinkSample(time:2.1,point:nil))
        let near = path(.teammate,10...20) { _ in CGPoint(x:0.2,y:0.4) }
        #expect(SteadyPlay(play:RinkPlay(tokens:[hidden,near])) { _ in true }.play.tokens.count == 2)
        #expect(SteadyPlay(play:RinkPlay(tokens:[a,near])) { _ in true }.play.tokens.count == 1)
    }

    @Test func theKeeperIsWhoeverTendsTheNetNow() {
        // One identity guards the net first and skates out later; another takes over.
        let first = path(.teammate,0...80) { $0 < 24 ? CGPoint(x:0.08,y:0.5) : CGPoint(x:0.4,y:0.3) }
        let second = path(.teammate,30...80) { _ in CGPoint(x:0.08,y:0.5) }
        let play = RinkPlay(tokens:[first,second])
        let finder = KeeperFinder(play:play,attack:.right) { _ in true }
        func keeper(_ t: Double) -> [UUID] { finder.marking(play,at:t).tokens.filter { $0.keeper == true }.map(\.id) }
        #expect(keeper(3) == [first.id])
        #expect(keeper(15) == [second.id])
        // Skating in from mid-ice is not goalkeeping until the crease is near.
        let late = path(.teammate,0...80) { CGPoint(x:$0 < 40 ? 0.08+0.01*Double(40-$0) : 0.08,y:0.5) }
        let arriving = KeeperFinder(play:RinkPlay(tokens:[late]),attack:.right) { _ in true }
        func shown(_ t: Double) -> Bool { arriving.marking(RinkPlay(tokens:[late]),at:t).tokens[0].keeper == true }
        #expect(!shown(7.5))
        #expect(shown(12))
    }

    @Test func theFormationStaysWhileOurPlayerIsHiddenForAMoment() throws {
        var focus = path(.focus,0...8) { _ in CGPoint(x:0.5,y:0.5) }
        focus.id = RinkToken.hero
        focus.samples.append(RinkSample(time:2.5,point:CGPoint(x:0.52,y:0.5),detected:true,breakBefore:true))
        let mates = [0.3,0.7].map { x in path(.teammate,0...12) { _ in CGPoint(x:x,y:0.7) } }
        let play = RinkPlay(tokens:[focus]+mates)
        func links(_ p: RinkPlay,_ t: Double) -> TeammateLinks? {
            TeammateLinks.video(play:p,image:p,time:t,map:IceMap(sample:nil),size:CGSize(width:1000,height:500))
        }
        #expect(links(play,2.3) == nil)
        #expect(try #require(links(play.keepingFocus(at:2.3),2.3)).targets.count == 2)
        #expect(play.keepingFocus(at:1) == play)
    }

    @Test func aStrayClickDoesNotMoveOurPlayer() throws {
        let boxes = (0..<20).map { PlayerBox(time:Double($0)/10,rect:CGRect(x:0.5,y:0.45,width:0.03,height:0.1),confidence:0.9) }
        let pose = RinkPose(pan:0,tilt:0.1,focal:0.6)
        var board = RinkBoard()
        board.coverage = IceCoverage(start:0,end:2,samples:(0..<9).map { IceZoneSample(time:Double($0)/4,zone:.unknown,pose:pose) },rig:rig,shape:9.0/16)
        let line = IceTimeline(board:board)
        func focus(_ board: RinkBoard) -> CGPoint? {
            board.onIce(boxes:boxes,start:0,end:1.9,color:.black,timeline:line,demo:false)
                .tokens.first { $0.role == .focus }?.position(at:1.02,proposed:false)?.point
        }
        let real = try #require(focus(board))
        var stray = RinkToken(role:.focus)
        stray.samples = [RinkSample(time:1,point:CGPoint(x:real.x+0.3,y:real.y))]
        board.actual = RinkPlay(tokens:[stray])
        let shown = try #require(focus(board))
        #expect(abs(shown.x-real.x) < 0.02)
        // A small correction by hand still counts.
        stray.samples = [RinkSample(time:1,point:CGPoint(x:real.x+0.02,y:real.y))]
        board.actual = RinkPlay(tokens:[stray])
        #expect(abs(try #require(focus(board)).x-real.x-0.02) < 0.002)
    }

    @Test func playersStandOutFromThePaintOnTheBoard() {
        for paint in [BoardInk.blueLine,BoardInk.redLine] {
            #expect(BoardInk.contrast(paint,BoardInk.ice) < 1.8)
            for person in [BoardInk.teammate,BoardInk.opponent,BoardInk.unknown,BoardInk.referee] {
                #expect(BoardInk.contrast(person,paint) > 3)
                #expect(BoardInk.contrast(person,BoardInk.ice) > 4.5)
            }
        }
        // Sides differ in shape too, for anyone who cannot tell red from blue.
        let c = CGPoint(x:50,y:50), corner = CGPoint(x:56.5,y:56.5)
        #expect(PlayerMark.outline(.teammate,at:c,radius:10).contains(corner))
        #expect(!PlayerMark.outline(.opponent,at:c,radius:10).contains(corner))
        // The goalkeeper is a figure of its own; our own player never is.
        let figure = PlayerMark.keeperOutline(at:c,radius:10).boundingRect
        #expect(figure.width > 22 && figure.height > 22 && figure.contains(c))
        var one = RinkToken(role:.teammate)
        #expect(!PlayerMark.isKeeper(one))
        one.keeper = true
        #expect(PlayerMark.isKeeper(one))
        one.role = .focus
        #expect(!PlayerMark.isKeeper(one))
    }

    @Test func childSeesOnlyJudgedMoments() {
        var clip = Highlight(sourceID:UUID(),start:0,end:60)
        var done = Moment(time:5), missed = Moment(time:20), open = Moment(time:30)
        done.outcome = .done; done.topic = .support
        missed.outcome = .missed; missed.conclusion = "先抬头"
        open.topic = .turn
        clip.moments = [done,missed,open]
        var game = Match()
        game.clips = [clip]
        #expect(game.kidItems(good:true).map(\.time) == [5])
        #expect(game.kidItems(good:false).map(\.time) == [20])
        #expect(game.kidItems(good:false).first?.advice == "先抬头")
        game.clips[0].scene = .other
        #expect(game.kidItems(good:true).isEmpty)
    }
}
