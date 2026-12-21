import CoreGraphics
import Foundation
import Testing
@testable import David

@Suite("分段滑行复盘")
struct StageReviewTests {
    private func skater(_ role: RinkRole, ticks: Int = 60,
                        path: (Int) -> CGPoint) -> RinkToken {
        var token = RinkToken(role: role)
        token.samples = (0...ticks).map {
            RinkSample(time: Double($0) / 10, point: path($0), detected: true)
        }
        return token
    }

    @Test func leftZoneAlternativesPreserveTimingIdentityAndVisibility() throws {
        let hero = skater(.focus, ticks: 160) { CGPoint(x: 0.14 + Double($0) / 1000, y: 0.64) }
        let other = skater(.unknown, ticks: 160) { _ in CGPoint(x: 0.18, y: 0.53) }
        let mate = skater(.teammate, ticks:160) { CGPoint(x:0.10 + Double($0)/1000, y:0.64) }
        let play = RinkPlay(tokens: [other, hero, mate])
        let crop = CGRect(x: 0.03, y: 0.10, width: 0.29, height: 0.80)
        let stages = StageReview.analyze(play: play, start: 0, end: 16, possession:.gained, direction:.right, visible: crop,
                                         tasks:Dictionary(uniqueKeysWithValues:(1...6).map { ($0, .support) }))
        #expect((2...6).contains(stages.count))
        #expect(stages.map(\.id) == Array(1...stages.count))
        #expect(stages.first?.start == 0 && stages.last?.end == 16)
        for stage in stages {
            #expect(stage.start == stage.times.first && stage.end == stage.times.last)
            #expect(stage.actual.count == stage.times.count)
            #expect((2...3).contains(stage.options.count))
            #expect(stage.suggested == stage.candidates.first)
            #expect(!stage.observation.contains("对手"))
            #expect(!stage.reason.contains("我方控球"))
            for (i, t) in stage.times.enumerated() {
                #expect(stage.actual[i] == hero.samples[Int((10*t).rounded())].point)
            }
            let ends = stage.options.compactMap { $0.path.last }
            for (i, option) in stage.options.enumerated() {
                #expect(option.path.count == stage.times.count)
                #expect(option.path.first == stage.actual.first)
                #expect(option.path.allSatisfy { crop.contains($0) && RinkBoard.onSurface($0) })
                #expect(ends.filter { $0 == ends[i] }.count == 1)
                #expect(!option.title.isEmpty && !option.reason.isEmpty && !option.comparison.isEmpty)
            }
        }
        let first = try #require(stages.first)
        let alternate = first.select(1)
        #expect(alternate.suggested != first.suggested)
        #expect(alternate.actual == first.actual && alternate.times == first.times)
        #expect(alternate.selectedIndex == 1 && alternate.select(-2) == alternate)
        #expect(try JSONDecoder().decode(ReviewStage.self, from: JSONEncoder().encode(alternate)) == alternate)
    }

    @Test func interruptionsAndNewCameraCalibrationsSplitTheReplay() {
        var hero = skater(.focus, ticks: 80) { CGPoint(x: 0.2 + Double($0) * 0.001, y: 0.6) }
        hero.samples[15].breakBefore = true
        hero.samples[31].point = nil
        let id = UUID()
        for i in 50...80 { hero.samples[i].registration = id }
        hero.samples.removeSubrange(65...70)
        let stages = StageReview.analyze(play: RinkPlay(tokens: [hero]), start: 0, end: 8)
        // 7.1–8.0 lasts 0.9 s, shorter than a stage.
        #expect(stages.map(\.start) == [0, 1.5, 3.2, 5])
        #expect(stages.map(\.end) == [1.4, 3, 4.9, 6.4])
        #expect(stages.allSatisfy { !$0.times.contains(3.1) })
        #expect(StageReview.analyze(play: RinkPlay(), start: 0, end: 8).isEmpty)
        #expect(StageReview.analyze(play: RinkPlay(tokens: [hero]), start: 6.4, end: 7.1).isEmpty)
    }

    @Test func changingPossessionDoesNotChangeTheFacts() throws {
        let hero = skater(.focus) { _ in CGPoint(x: 0.5, y: 0.60) }
        let danger = skater(.opponent) { _ in CGPoint(x:0.65,y:0.31) }
        let mate = skater(.teammate) { _ in CGPoint(x:0.54,y:0.60) }
        let play = RinkPlay(tokens: [hero, danger, mate])
        let base = StageReview.analyze(play: play, start: 0, end: 6, possession: .away, direction: .left)
        let changed = StageReview.analyze(play: play, start: 0, end: 6, possession: .away,
                                          direction: .left, possessions: [2: .home], tasks:[2:.support])
        #expect(base.map(\.times) == changed.map(\.times))
        #expect(base.map(\.actual) == changed.map(\.actual))
        #expect(base.first == changed.first)
        let retreat = try #require(base.last?.suggested.last)
        let attack = try #require(changed.last?.suggested.last)
        #expect(retreat.x > 0.5 && attack.x < 0.5)
    }

    @Test func noEarlyEntryAndNoStraightLineThroughAPlayer() throws {
        let line = 1 - RinkGeometry.blueLine
        let hero = skater(.focus, ticks: 14) { _ in CGPoint(x: line - 0.025, y: 0.50) }
        let rival = skater(.opponent, ticks: 14) { i in CGPoint(x: line - 0.005, y: 0.39 + 0.015 * Double(i)) }
        let mate = skater(.teammate,ticks:14) { _ in CGPoint(x:line-0.076,y:0.50) }
        let stage = try #require(StageReview.analyze(play: RinkPlay(tokens: [hero, rival, mate]),
            start: 0, end: 1.4, possession: .home, direction: .right, tasks:[1:.support]).first)
        #expect(!stage.options.isEmpty)
        for path in stage.candidates {
            for (i, point) in path.enumerated() {
                #expect(point.x <= line)
                let other = try #require(rival.samples[i].point)
                #expect(hypot(RinkGeometry.aspect * (point.x - other.x), point.y - other.y) >= 0.032 - 1e-6)
            }
        }
    }

    @Test func canSkateBehindTheNetButNotThroughIt() throws {
        for x in [0.0407, 0.9593] {
            let hero = skater(.focus, ticks: 15) { _ in CGPoint(x: x, y: 0.51) }
            let mate = skater(.teammate,ticks:15) { _ in CGPoint(x:x,y:0.60) }
            let stage = try #require(StageReview.analyze(play: RinkPlay(tokens: [hero,mate]),
                                                        start: 0, end: 1.5, possession:.home,
                                                        direction:x < 0.5 ? .right : .left, tasks:[1:.support]).first)
            #expect(!stage.suggested.isEmpty)
            for path in stage.candidates {
                for p in path where abs(p.y - 0.5) <= RinkGeometry.netWidth / 2 {
                    #expect(min(p.x, 1 - p.x) < RinkGeometry.goalLine - RinkGeometry.netDepth / RinkGeometry.aspect)
                }
            }
        }
    }

    @Test func adviceRemainsVisibleWhenAProjectedCameraEdgeIsOblique() throws {
        let hero = skater(.focus, ticks: 14) { _ in CGPoint(x: 0.25, y: 0.5) }
        func inView(_ t: Double, _ p: CGPoint) -> Bool { p.x + p.y * 0.1 < 0.33 - 0.01 * t }
        let mate = skater(.teammate,ticks:14) { _ in CGPoint(x:0.20,y:0.50) }
        let stages = StageReview.analyze(play: RinkPlay(tokens: [hero,mate]), start: 0, end: 1.4,
                                         possession: .home, direction: .right, tasks:[1:.support], canDisplay: inView)
        let stage = try #require(stages.first)
        #expect(!stage.options.isEmpty)
        for route in stage.candidates {
            for i in route.indices {
                #expect(inView(stage.start, route[i]))
                #expect(inView(stage.times[i], route[i]))
            }
        }
    }

    @Test func fullyBlockedStartOffersNoInventedArrow() throws {
        let hero = skater(.focus) { _ in CGPoint(x: 0.22, y: 0.6) }
        let other = skater(.opponent) { _ in CGPoint(x: 0.22, y: 0.6) }
        let stage = try #require(StageReview.analyze(play: RinkPlay(tokens: [hero, other]),
                                                    start: 0, end: 6, possession:.lost, direction:.right).first)
        #expect(stage.suggested.isEmpty && stage.selectedIndex == nil)
        #expect(!stage.actual.isEmpty && !stage.reason.isEmpty)
    }
}
