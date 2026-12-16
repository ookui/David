import CoreGraphics
import Foundation
import Testing
@testable import David

@Suite("冰面地标识别")
struct IceZoneDetectorTests {
    /// Draw in the same top-left coordinates as decoded phone footage.
    private func frame(lines: [(Int, Int)], goals: [Int] = [], stripe: Bool = false) throws -> CGImage {
        let ctx = try #require(CGContext(data:nil,width:640,height:360,bitsPerComponent:8,bytesPerRow:640*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x:0,y:360)
        ctx.scaleBy(x:1,y:-1)
        ctx.setFillColor(red:0.75,green:0.72,blue:0.73,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:640,height:360))
        // A filled red advertisement should never count as a goal.
        ctx.setFillColor(red:0.67,green:0.22,blue:0.18,alpha:1)
        ctx.fill(CGRect(x:300,y:110,width:34,height:27))
        for x in goals {
            ctx.setStrokeColor(red:0.60,green:0.17,blue:0.18,alpha:1)
            ctx.setLineWidth(2)
            ctx.strokeLineSegments(between:[CGPoint(x:x-17,y:210),CGPoint(x:x-17,y:184),
                                            CGPoint(x:x-17,y:184),CGPoint(x:x+17,y:184),
                                            CGPoint(x:x+17,y:184),CGPoint(x:x+17,y:210)])
        }
        for (x1,x2) in lines {
            ctx.setStrokeColor(red:0.59,green:0.57,blue:0.62,alpha:1)
            ctx.setLineWidth(12)
            ctx.strokeLineSegments(between:[CGPoint(x:x1,y:156),CGPoint(x:x2,y:358)])
        }
        if stripe {
            ctx.setStrokeColor(red:0.72,green:0.53,blue:0.52,alpha:1)
            ctx.setLineWidth(10)
            ctx.strokeLineSegments(between:[CGPoint(x:320,y:156),CGPoint(x:320,y:358)])
        }
        return try #require(ctx.makeImage())
    }

    @Test func goalsAndBlueLinesMirrorWithTheCamera() throws {
        let left = IceZoneDetector.observation(try frame(lines:[(600,490)],goals:[194]),time:0)
        let right = IceZoneDetector.observation(try frame(lines:[(40,150)],goals:[446]),time:0)
        #expect(left.zone == .left)
        #expect(right.zone == .right)
        let a = try #require(left.goal), b = try #require(right.goal)
        #expect(abs(a.x-194/640.0) < 0.01 && abs(a.y-210/360.0) < 0.01)
        #expect(abs(a.x+b.x-1) < 0.01)
        let first = try #require(left.blue), second = try #require(right.blue)
        #expect(first.slope < -0.25 && second.slope > 0.25)
        #expect(abs(first.x(at:0.8)+second.x(at:0.8)-1) < 0.01)
    }

    @Test func centralViewFullRinkAndInconclusiveFootage() throws {
        let middle = IceZoneDetector.observation(try frame(lines:[(120,90),(520,550)],stripe:true),time:0)
        let full = IceZoneDetector.observation(try frame(lines:[(221,220),(419,420)],goals:[70,570],stripe:true),time:0)
        let empty = IceZoneDetector.observation(try frame(lines:[]),time:0)
        #expect(middle.zone == .center)
        #expect(full.zone == .full)
        #expect(empty.zone == .unknown)
        #expect(empty.goal == nil && empty.blue == nil)
    }

    @Test func interpolateOnlyWithinOneEndAndSuppressASingleWeakVote() throws {
        let a = IceZoneSample(time:1,zone:.left,goal:CGPoint(x:0.23,y:0.58),blue:IceBlueLine(slope:-0.40,intercept:1.18))
        let b = IceZoneSample(time:2,zone:.left,goal:CGPoint(x:0.29,y:0.58),blue:IceBlueLine(slope:-0.40,intercept:1.24))
        let weak = IceZoneSample(time:1.5,zone:.right,confidence:0.45)
        let central = try #require(IceZoneDetector.sample([a,b],at:1.5))
        let goal = try #require(central.goal)
        #expect(abs(goal.x-0.26) < 1e-5)
        #expect(IceZoneDetector.stabilized([a,weak,b])[1].zone == .left)
        let other = IceZoneSample(time:1.5,zone:.right,goal:CGPoint(x:0.72,y:0.6))
        #expect(IceZoneDetector.sample([a,other],at:1.4)?.goal == other.goal)
        #expect(IceZoneDetector.sample([a,b],at:4) == nil)
        #expect(IceZoneDetector.sample([],at:0) == nil)
    }
}
