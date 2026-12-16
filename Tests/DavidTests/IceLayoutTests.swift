import Foundation
import Testing
@testable import David

@Suite("冰球场底图与画面坐标")
struct IceLayoutTests {
    private let size = CGSize(width: 670, height: 415)
    private let viewport = CGRect(x: 0.2, y: 0.48, width: 0.65, height: 0.21)

    @Test func cameraPositionsKeepTheStandardIceAndLandmarks() {
        let actual = IceLayout(size, .full)
        let relative = IceLayout(size, .full, viewport: viewport)
        #expect(actual.rink == relative.rink)
        #expect(actual.frame == relative.frame)
        #expect(abs(relative.rink.width / relative.rink.height - RinkGeometry.aspect) < 1e-8)
        for point in IceLayout.landmarks {
            #expect(relative.rinkPoint(point) == actual.display(point))
        }
        #expect(!relative.contour.contains(relative.frame.origin))
        #expect(relative.ice(relative.frame.origin) == nil)
        #expect(relative.display(CGPoint(x:0.5,y:0.5)) != actual.display(CGPoint(x:0.5,y:0.5)))
    }

    @Test func videoEditsAndAdviceBeyondTheCropRemainDistinctAndReversible() throws {
        for area in [viewport, CGRect(x:0,y:0,width:1,height:1), CGRect(x:0,y:0.7,width:0.4,height:0.3)] {
            let layout = IceLayout(size,.full,viewport:area)
            let xs: [CGFloat] = [0, 0.03, 0.19, 0.20, 0.35, 0.55, 0.85, 0.88, 0.99, 1]
            let ys: [CGFloat] = [0, 0.12, 0.47, 0.48, 0.61, 0.69, 0.70, 0.88, 1]
            for x in xs {
                for y in ys {
                    let point = CGPoint(x:x,y:y)
                    let drawn = layout.display(point)
                    #expect(layout.contour.contains(drawn))
                    let recovered = try #require(layout.ice(drawn))
                    #expect(hypot(recovered.x-x,recovered.y-y) < 1e-8)
                }
            }
            for (a,b) in zip(xs, xs.dropFirst()) {
                #expect(layout.display(CGPoint(x:a,y:0.55)).x < layout.display(CGPoint(x:b,y:0.55)).x)
            }
            for (a,b) in zip(ys, ys.dropFirst()) {
                #expect(layout.display(CGPoint(x:0.33,y:a)).y < layout.display(CGPoint(x:0.33,y:b)).y)
            }
        }
    }

    @Test func viewChangesOnlyCropTheSameProjectedIce() throws {
        let full = IceLayout(size,.full,viewport:viewport)
        let point = CGPoint(x:viewport.midX,y:viewport.midY)
        let observed = full.display(point)
        let relativeX = (observed.x-full.rink.minX)/full.rink.width
        let relativeY = (observed.y-full.rink.minY)/full.rink.height
        for region in RinkRegion.allCases {
            let layout = IceLayout(size,region,viewport:viewport)
            let drawn = layout.display(point)
            let expected = layout.rinkPoint(CGPoint(x:relativeX,y:relativeY))
            #expect(hypot(drawn.x-expected.x,drawn.y-expected.y) < 1e-8)
            let recovered = try #require(layout.ice(drawn))
            #expect(hypot(recovered.x-point.x,recovered.y-point.y) < 1e-8)
        }
    }

    @Test func onScreenMotionIsLinearWithinTheObservedWindow() {
        let layout = IceLayout(size,.full,viewport:viewport)
        let a = layout.display(CGPoint(x:viewport.minX,y:viewport.minY))
        let b = layout.display(CGPoint(x:viewport.maxX,y:viewport.maxY))
        let midpoint = layout.display(CGPoint(x:viewport.midX,y:viewport.midY))
        #expect(abs(midpoint.x - (a.x + b.x)/2) < 1e-8)
        #expect(abs(midpoint.y - (a.y + b.y)/2) < 1e-8)
        #expect(b.y - a.y > layout.rink.height * 0.6)
    }
}
