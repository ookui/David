import CoreGraphics
import Testing
@testable import David

@Suite("框选必须对应球员")
struct ManualSelectionTests {
    let player = CGRect(x: 0.55, y: 0.50, width: 0.16, height: 0.40)
    let screen = CGRect(x: 0.28, y: 0.20, width: 0.30, height: 0.28)
    let drawing = CGRect(x: 0.20, y: 0.08, width: 0.54, height: 0.85)

    private func frame(anotherPlayer: Bool = false, stripes: Bool = false) throws -> CGImage {
        let c = try #require(CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8,
            bytesPerRow: 800, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(gray: 0.85, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        c.setFillColor(gray: 0.05, alpha: 1)
        c.fill(CGRect(x: 56, y: 104, width: 60, height: 56))
        for x in anotherPlayer ? [110, 72] : [110] {
            c.fillEllipse(in: CGRect(x: x + 8, y: 86, width: 16, height: 14))
            c.fill(CGRect(x: x, y: 52, width: 32, height: 34))
            for leg in [x + 5, x + 20] {
                c.fill(CGRect(x: leg, y: 20, width: 7, height: 32))
            }
        }
        if anotherPlayer {
            c.setFillColor(red: 0.80, green: 0.05, blue: 0.05, alpha: 1)
            c.fill(CGRect(x: 72, y: 52, width: 32, height: 34))
        }
        c.setFillColor(gray: 1, alpha: 1)
        if stripes {
            for x in stride(from: 115, to: 138, by: 5) {
                c.fill(CGRect(x: x, y: 52, width: 2, height: 34))
            }
        }
        c.fill(CGRect(x: 71, y: 121, width: 3, height: 22))
        for y in [121, 131, 141] {
            c.fill(CGRect(x: 84, y: y, width: 14, height: 3))
        }
        c.fill(CGRect(x: 95, y: 132, width: 3, height: 10))
        c.fill(CGRect(x: 84, y: 122, width: 3, height: 10))
        return try #require(c.makeImage())
    }

    @Test func anOfficialCannotBecomeTheSeed() throws {
        let image = try frame(stripes: true)
        let seed = PlayerBox(time: 1, rect: player)
        #expect(throws: ShiftDetector.SelectionError.referee) {
            try ShiftDetector.snappedSelection(seed, in: image, people: [player])
        }
    }

    @Test func onlyClearTeamContrastResolvesALooseDrag() throws {
        let image = try frame(anotherPlayer: true)
        let other = player.offsetBy(dx: -0.19, dy: 0)
        let seed = PlayerBox(time: 1, rect: player.union(other))
        #expect(throws: ShiftDetector.SelectionError.ambiguous) {
            try ShiftDetector.snappedSelection(seed, in: image, people: [player, other])
        }
        let resolved = try ShiftDetector.snappedSelection(seed, in: image, people: [player, other], color: .red)
        #expect(resolved.rect == other)
    }

    @Test func screenOrFailedDetectionNeverBecomesASeed() throws {
        let image = try frame()
        let seed = PlayerBox(time: 1, rect: drawing)
        for candidates in [[], [screen]] {
            #expect(throws: ShiftDetector.SelectionError.noPlayer) {
                try ShiftDetector.snappedSelection(seed, in: image, people: candidates)
            }
        }
        let result = try ShiftDetector.snappedSelection(seed, in: image, people: [screen, player])
        #expect(result == PlayerBox(time: 1, rect: player))
    }

    @Test func clickNeedsAPersonUnderThePointer() throws {
        let image = try frame()
        let tap = PlayerBox(time: 2, rect: CGRect(x: 0.60, y: 0.52, width: 0.06, height: 0.19), upperBodyOnly: true)
        let result = try ShiftDetector.snappedSelection(tap, in: image, people: [screen, player])
        #expect(result == PlayerBox(time: 2, rect: player))
        var missed = tap
        missed.rect.origin.x = 0.42
        #expect(throws: ShiftDetector.SelectionError.noPlayer) {
            try ShiftDetector.snappedSelection(missed, in: image, people: [screen, player])
        }
    }

    @Test func duplicateTilesCanAgreeButTwoPlayersCannotShareASelection() {
        let teammate = player.offsetBy(dx: -0.19, dy: 0)
        let duplicate = player.offsetBy(dx: 0.008, dy: -0.006)
        let both = player.union(teammate)
        #expect(ShiftDetector.bestPerson(for: both, tap: false, among: [teammate, player]) == nil)
        #expect(ShiftDetector.bestPerson(for: player, tap: false, among: [duplicate, player]) == player)
        let chest = CGRect(x: 0.58, y: 0.57, width: 0.09, height: 0.12)
        #expect(ShiftDetector.bestPerson(for: chest, tap: false, among: [player]) == player)
        let crossing = player.offsetBy(dx: -0.12, dy: 0)
        #expect(ShiftDetector.bestPerson(for: player.union(crossing), tap: true, among: [player, crossing]) == nil)
    }

    @Test func exactPointerBeatsAGroupBoxAndDoesNotFillTheGap() throws {
        let left = player.offsetBy(dx: -0.19, dy: 0)
        let both = player.union(left)
        let image = try frame(anotherPlayer: true)
        func tap(_ x: CGFloat) -> PlayerBox {
            let focus = CGPoint(x: x, y: 0.65)
            return PlayerBox(time: 2, rect: ReviewGeometry.selection(from: focus, to: focus,
                in: CGSize(width: 640, height: 360)), upperBodyOnly: true)
        }
        for people in [[both, left, player], [player, left, both]] {
            // The group centre is closer, but only one player is under the pointer.
            let seed = tap(0.56)
            let snapped = try ShiftDetector.snappedSelection(seed, in: image, people: people)
            #expect(snapped.rect == player && snapped.upperBodyOnly == nil)
            #expect(ShiftDetector.bestPerson(for: tap(0.535).rect, tap: true, among: people) == nil)
            #expect(ShiftDetector.bestPerson(for: tap(0.545).rect, tap: true, among: [player]) == nil)
        }
    }

    @Test func clickPrefersChestToACloserBodyCentreAtAnOverlap() {
        let other = player.offsetBy(dx: -0.05, dy: -0.19)
        let focus = CGRect(x: player.midX - 0.001, y: 0.645, width: 0.002, height: 0.002)
        #expect(ShiftDetector.bestPerson(for: focus, tap: true, among: [other, player]) == player)
        let duplicate = player.insetBy(dx: -0.03, dy: 0)
        #expect(ShiftDetector.bestPerson(for: focus, tap: true, among: [duplicate, player]) == player)
    }

    @Test func localWindowsDoNotTurnPartOfAClosePlayerIntoASmallerPerson() {
        let pixels = CGSize(width: 1920, height: 1080)
        let window = CGRect(x: 0.31, y: 0.28, width: 0.46, height: 0.56)
        let body = CGRect(x: 0.46, y: 0.35, width: 0.10, height: 0.34)
        #expect(ShiftDetector.completeBody(body, in: window, pixels: pixels))
        for offset in [window.minY - body.minY, window.maxY - body.maxY] {
            let cropped = body.offsetBy(dx: 0, dy: offset)
            #expect(!ShiftDetector.completeBody(cropped, in: window, pixels: pixels))
        }
        let left = body.offsetBy(dx: -body.minX, dy: 0)
        #expect(ShiftDetector.completeBody(left, in: ShiftDetector.unit, pixels: pixels))
    }
}
