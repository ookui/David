import Foundation
import CoreGraphics
import Testing
@testable import David

struct GlyphTests {
    @Test func jerseyFigures() throws {
        let ctx = try #require(CGContext(data:nil,width:100,height:120,bitsPerComponent:8,bytesPerRow:100,
                                         space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0))
        ctx.setFillColor(gray:1,alpha:1); ctx.fill(CGRect(x:0,y:0,width:100,height:120))
        func digit(_ x:Int) {
            ctx.setFillColor(gray:0,alpha:1)
            ctx.fill(CGRect(x:x,y:40,width:20,height:36))
            ctx.setFillColor(gray:1,alpha:1)
            for y in [45,61] { ctx.fill(CGRect(x:x+5,y:y,width:10,height:10)) }
        }
        digit(25); digit(50)
        let both = try #require(ctx.makeImage())
        #expect(JerseyGlyphs.read(both) == "88")
        ctx.fill(CGRect(x:24,y:45,width:8,height:10))
        let changed = try #require(ctx.makeImage())
        #expect(JerseyGlyphs.read(changed) != "88")
        #expect(JerseyColor.blue.matches(red:0.14,green:0.15,blue:0.19))
        #expect(!JerseyColor.blue.matches(red:0.16,green:0.16,blue:0.16))
    }
}
