import Foundation
import Testing
@testable import David

@Suite("战术复盘 · 队友连线")
struct TeammateLinksTests {
    let size = CGSize(width: 1000, height: 500)
    let map = IceMap(sample: nil)

    private func player(_ role: RinkRole, x: CGFloat) -> RinkToken {
        var token = RinkToken(role: role)
        token.insert(RinkSample(time: 1, point: CGPoint(x: x, y: 0.6), detected: true))
        return token
    }

    @Test func boardExcludesOtherRolesAndOffscreenPlayers() throws {
        let focus = player(.focus, x: 0.3)
        let a = player(.teammate, x: 0.25), b = player(.teammate, x: 0.50)
        let tokens = [focus, a, b, b, player(.teammate, x: 0.301), player(.teammate, x: 0.8),
                      player(.opponent, x: 0.32), player(.referee, x: 0.23),
                      player(.unknown, x: 0.18), player(.puck, x: 0.4)]
        let placements = tokens.map { RinkPlacement(token: $0, sample: $0.samples[0]) }
        let layout = IceLayout(size, .left)
        let links = try #require(TeammateLinks(placements: placements, bounds: layout.frame) {
            $0.sample.point.map(layout.display)
        })
        #expect(links.origin == layout.display(CGPoint(x: 0.3, y: 0.6)))
        #expect(links.targets == [0.25, 0.50].map { layout.display(CGPoint(x: $0, y: 0.6)) })
    }

    private func team(_ points: [CGPoint]) -> [RinkToken] {
        points.enumerated().map { i, point in
            var token = RinkToken(role:i == 0 ? .focus : .teammate)
            token.insert(RinkSample(time:1, point:point, detected:true))
            return token
        }
    }

    private func formation(_ tokens: [RinkToken], previous: [UUID] = []) throws -> TeammateLinks {
        let play = RinkPlay(tokens:tokens)
        return try #require(TeammateLinks.video(play:play, image:play, time:1, map:map,
                                               size:size, previous:previous))
    }

    @Test func polygonIncludesInsideSkaterAndRetainsNeighboursAcrossSmallMovements() throws {
        var tokens = team([CGPoint(x:0.50,y:0.50),CGPoint(x:0.25,y:0.30),CGPoint(x:0.75,y:0.30),
                           CGPoint(x:0.75,y:0.70),CGPoint(x:0.25,y:0.70)])
        let loop = try formation(tokens)
        #expect(loop.edges.count == 5)
        #expect(loop.order.first == loop.order.last)
        #expect(Set(loop.order) == Set(tokens.map(\.id)))
        #expect(loop.edges.filter { $0.from == loop.origin || $0.to == loop.origin }.count == 2)
        for (a,b) in zip(loop.edges,loop.edges.dropFirst()) { #expect(a.to == b.from) }
        #expect(loop.edges.last?.to == loop.edges.first?.from)
        // The detector may enumerate the same skaters in a different order.
        tokens[0].samples[0].point = CGPoint(x:0.498,y:0.502)
        let next = try formation(Array(tokens.reversed()),previous:loop.order)
        #expect(next.order == loop.order)
        #expect(next.origin != loop.origin)
        let afterLoss = try formation(Array(tokens.dropLast()),previous:loop.order)
        #expect(afterLoss.edges.count == 4)
        #expect(!afterLoss.order.contains(tokens[4].id))
    }

    @Test func crossingIsRemovedEvenWhenThePreviousOrderWouldPreferIt() throws {
        let tokens = team([CGPoint(x:0.22,y:0.3),CGPoint(x:0.76,y:0.74),
                           CGPoint(x:0.76,y:0.3),CGPoint(x:0.22,y:0.74)])
        let previous = tokens.map(\.id) + [tokens[0].id]
        let loop = try formation(tokens,previous:previous)
        #expect(loop.edges.count == 4)
        #expect(loop.edges.allSatisfy { $0.from.x == $0.to.x || $0.from.y == $0.to.y })
    }

    @Test func twoPlayersGetOneEdgeAndStraightLineDoesNotDoubleBack() throws {
        let tokens = team([CGPoint(x:0.5,y:0.5),CGPoint(x:0.25,y:0.5),CGPoint(x:0.75,y:0.5),
                           CGPoint(x:0.751,y:0.50),CGPoint(x:0.01,y:0.01)])
        let pair = try formation(Array(tokens.prefix(2)))
        #expect(pair.edges.count == 1)
        let line = try formation(tokens)
        #expect(line.edges.count == 2)
        #expect(line.targets.count == 2)
        #expect(line.edges.allSatisfy { abs($0.from.x-$0.to.x) == 250 })
    }

    @Test func cachedTeammateAboveLiveBoardsIsExcluded() throws {
        let tokens = team([CGPoint(x:0.3,y:0.6),CGPoint(x:0.5,y:0.33),CGPoint(x:0.7,y:0.65)])
        let play = RinkPlay(tokens:tokens)
        var sample = IceZoneSample(time:1,zone:.left,goal:nil,blue:nil,confidence:0.8)
        sample.boards = [0.37,0.4,0.39]
        let links = try #require(TeammateLinks.video(play:play,image:play,time:1,map:IceMap(sample:sample),size:size))
        #expect(links.edges.count == 1)
        #expect(links.targets == [CGPoint(x:700,y:325)])
    }

    @Test func movieUsesRawSkatesAndRespectsBoardCorrections() throws {
        let focus = player(.focus, x: 0.3)
        let mate = player(.teammate, x: 0.7)
        let rival = player(.opponent, x: 0.85)
        let image = RinkPlay(tokens: [focus, mate, rival])
        var play = image
        // A moving camera can make the projected positions differ.
        play.tokens[0].samples[0].point = CGPoint(x: 0.45, y: 0.5)
        play.tokens[1].samples[0].point = CGPoint(x: 0.65, y: 0.5)
        func links() -> TeammateLinks? {
            TeammateLinks.video(play: play, image: image, time: 1, map: map, size: size)
        }
        #expect(links()?.origin == CGPoint(x: 300, y: 300))
        #expect(links()?.targets == [CGPoint(x: 700, y: 300)])
        play.tokens[1].role = .unknown
        #expect(links() == nil)
        play.tokens[2].role = .teammate
        #expect(links()?.targets == [CGPoint(x: 850, y: 300)])
        let correction = try #require(map.project(CGPoint(x: 0.55, y: 0.60)))
        play.tokens[2].insert(RinkSample(time: 1, point: correction))
        let point = try #require(links()?.targets.first)
        #expect(abs(point.x - 550) < 0.001 && abs(point.y - 300) < 0.001)
        play.tokens[2].insert(RinkSample(time: 1, point: nil))
        #expect(links() == nil)
    }

    @Test func noLinkOverFocusLossOrWhenRawMateIsMissing() {
        var focus = player(.focus, x: 0.3)
        focus.insert(RinkSample(time: 1.12, point: CGPoint(x: 0.32, y: 0.6),
                                detected: true, breakBefore: true))
        let mate = player(.teammate, x: 0.7)
        let play = RinkPlay(tokens: [focus, mate])
        #expect(focus.lastKnownDuringGap(at: 1.06) != nil)
        #expect(TeammateLinks.video(play: play, image: play, time: 1.06, map: map, size: size) == nil)
        #expect(TeammateLinks.video(play: play, image: RinkPlay(tokens: [focus]),
                                    time: 1, map: map, size: size) == nil)
        #expect(TeammateLinks.video(play: play, image: play, time: 1.12, map: map, size: size) != nil)
    }

    @Test func hullIsConvexAndKeepsOnlyOuterSkaters() {
        let points = [CGPoint(x:0,y:0),CGPoint(x:10,y:0),CGPoint(x:10,y:10),CGPoint(x:0,y:10),CGPoint(x:5,y:5)]
        let hull = TeammateLinks.hull(points)
        #expect(hull.count == 4)
        #expect(!hull.contains(CGPoint(x:5,y:5)))
        #expect(TeammateLinks.hull(Array(points.prefix(2))).count == 2)
    }
}
