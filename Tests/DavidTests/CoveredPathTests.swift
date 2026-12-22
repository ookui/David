import CoreGraphics
import Foundation
import Testing
@testable import David

/// A small rink: patterned boards, white ice and simple skaters.
@Suite struct CoveredPathTests {
    struct Skater { var x: Double, y: Double, h: Double; var helmet, shirt: CGColor }
    static let red = CGColor(srgbRed: 0.75, green: 0.16, blue: 0.10, alpha: 1)
    static let blue = CGColor(srgbRed: 0.10, green: 0.25, blue: 0.75, alpha: 1)
    static let navy = CGColor(srgbRed: 0.07, green: 0.09, blue: 0.16, alpha: 1)
    static let white = CGColor(srgbRed: 0.93, green: 0.92, blue: 0.90, alpha: 1)
    static let W = 1280, H = 720

    /// `pan` moves the background; skaters are placed in picture pixels.
    static func frame(pan: Double, _ people: [Skater]) -> CGImage {
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.translateBy(x: 0, y: Double(H)); c.scaleBy(x: 1, y: -1)
        c.setFillColor(CGColor(gray: 0.86, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        var seed: UInt64 = 7
        func random() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 33)/Double(UInt32.max >> 1) }
        for _ in 0..<900 {
            let r = CGRect(x: random()*4000-1000+pan, y: random()*330, width: 14+random()*50, height: 10+random()*32)
            c.setFillColor(CGColor(gray: 0.2+0.6*random(), alpha: 1)); c.fill(r)
        }
        for p in people {
            let u = p.h/62
            c.setFillColor(navy); c.fill(CGRect(x: p.x-8*u, y: p.y+36*u, width: 16*u, height: 26*u))
            c.setFillColor(p.shirt); c.fill(CGRect(x: p.x-12*u, y: p.y+13*u, width: 24*u, height: 26*u))
            c.setFillColor(p.helmet); c.fillEllipse(in: CGRect(x: p.x-7*u, y: p.y, width: 14*u, height: 14*u))
        }
        return c.makeImage()!
    }
    static func rect(_ s: Skater) -> CGRect {
        CGRect(x: (s.x-13*s.h/62)/Double(W), y: s.y/Double(H), width: 26*s.h/62/Double(W), height: s.h/Double(H))
    }

    /// Our skater from 0 to 2 s, hidden up to the shoulders in the middle
    /// while the camera pans by more than half a picture.
    static func run(hue: Int?, last: CGColor = red, present: Bool = true) -> (found: [CoveredSearch.Place], truth: (Double) -> Skater) {
        func truth(_ t: Double) -> Skater { Skater(x: 420+170*t+26*sin(3*t), y: 380-12*t, h: 80, helmet: red, shirt: navy) }
        let times = (-3...27).map { Double($0)/12 }
        func image(_ t: Double) -> CGImage {
            var me = truth(t)
            if t > 1.99 { me.helmet = last }
            let other = Skater(x: me.x+90*(t-1), y: me.y+17, h: 84, helmet: blue, shirt: white)
            let mine = present || t < 0.01 || t > 1.99 ? [me] : []
            return frame(pan: -360*t, mine + [other])
        }
        var camera = CameraPath()
        for t in times { camera.add(image(t), at: t) }
        func sight(_ range: ClosedRange<Int>) -> [CoveredSearch.Sighting] {
            range.map { .init(time: Double($0)/12, rect: rect(truth(Double($0)/12))) }
        }
        guard let search = CoveredSearch(left: sight(-3...0), right: sight(24...27), hue: hue, camera: camera,
                                         aspect: Double(W)/Double(H)) else { return ([], truth) }
        for t in times { search.add(image(t), at: t) }
        return (search.solve(), truth)
    }

    @Test(arguments: [3, nil] as [Int?]) func followsHelmetBehindAnotherPlayer(hue: Int?) {
        let (found, truth) = Self.run(hue: hue)
        #expect(found.count == 23)
        for p in found {
            let r = Self.rect(truth(p.time))
            #expect(abs(p.rect.midX-r.midX)*16/9 < 0.2*r.height)
            #expect(abs(p.rect.maxY-r.maxY) < 0.15*r.height)
        }
    }

    @Test func nothingIsInventedForAnAbsentPlayer() {
        #expect(Self.run(hue: 3, present: false).found.isEmpty)
        #expect(Self.run(hue: nil, present: false).found.isEmpty)
    }

    @Test func differentHelmetsAreTwoPeople() {
        #expect(Self.run(hue: nil, last: Self.blue).found.isEmpty)
    }

    @Test func cameraMovesComposeAndInvert() {
        let a = CameraPath.Move(a: 1.02, b: 0.03, tx: 0.1, ty: -0.02), b = CameraPath.Move(a: 0.97, b: -0.01, tx: -0.3, ty: 0.05)
        let p = CGPoint(x: 0.8, y: 0.4), q = b.after(a).apply(p), r = b.apply(a.apply(p)), back = a.inverse.apply(a.apply(p))
        #expect(hypot(q.x-r.x, q.y-r.y) < 1e-9)
        #expect(hypot(back.x-p.x, back.y-p.y) < 1e-9)
    }

    @Test func cameraPanIsMeasured() throws {
        var camera = CameraPath()
        for i in 0...12 { camera.add(Self.frame(pan: -30*Double(i), []), at: Double(i)/12) }
        let p = try #require(camera.carry(CGPoint(x: 1, y: 0.5), from: 0, to: 1))
        #expect(abs(p.x-(1-360.0/720)) < 0.02)
        #expect(abs(p.y-0.5) < 0.02)
    }

    private func boxes(_ from: Double, _ to: Double, x: Double = 0.4, h: Double = 0.1) -> [PlayerBox] {
        stride(from: from, through: to, by: 1/12.0).map { PlayerBox(time: $0, rect: CGRect(x: x, y: 0.5, width: h*0.3, height: h), confidence: 0.8) }
    }

    @Test func fragmentsInACrossingBelongToTheGap() {
        let track = boxes(0, 2) + boxes(3, 3.2) + boxes(4, 6)
        let gaps = ShiftDetector.hiddenPassages(track)
        #expect(gaps.count == 1)
        #expect(abs((gaps.first?.left.last?.time ?? 0)-2) < 0.1)
        #expect(gaps.first?.right.first?.time == 4)
        #expect(ShiftDetector.hiddenPassages(boxes(0, 1) + boxes(1.18, 3)).count == 1)
        var chosen = track
        chosen[chosen.firstIndex { $0.time == 3 }!].selected = true
        #expect(ShiftDetector.hiddenPassages(chosen).count == 2)
        #expect(ShiftDetector.hiddenPassages(boxes(0, 2) + boxes(12, 14)).isEmpty)
    }

    @Test func aBoxOnSomebodyElseIsNotTrusted() {
        let track = boxes(0, 2) + boxes(2.08, 2.6, x: 0.6, h: 0.2) + boxes(2.7, 5)
        let gaps = ShiftDetector.hiddenPassages(track)
        #expect(gaps.count == 1)
        #expect(gaps.first?.right.first?.time == 2.7)
    }

    @Test func searchIsRememberedWithTheClip() throws {
        var clip = Highlight(sourceID: UUID(), start: 0, end: 5)
        #expect(clip.coveredPass == nil)
        clip.coveredPass = ShiftDetector.coveredVersion
        let copy = try JSONDecoder().decode(Highlight.self, from: JSONEncoder().encode(clip))
        #expect(copy.coveredPass == ShiftDetector.coveredVersion)
    }
}
