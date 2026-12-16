import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
let folder = URL(fileURLWithPath:CommandLine.arguments[1], isDirectory:true)
try FileManager.default.createDirectory(at: folder,withIntermediateDirectories:true)
func color(_ s:Int) -> CGColor {
    CGColor(red:CGFloat((s>>16)&255)/255,green:CGFloat((s>>8)&255)/255,blue:CGFloat(s&255)/255,alpha:1)
}
// The artwork in scripts/AppIcon.png (1024 × 1024, tile and shadow included)
// is the icon. The drawn mark below is only a fallback when it is missing.
let artwork: CGImage? = {
    let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("scripts/AppIcon.png")
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}()
for side in [16,32,128,256,512] {
    for scale in 1...2 {
        let size = side * scale
        let c = CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x:CGFloat(size)/1024,y:CGFloat(size)/1024)
        if let artwork {
            c.interpolationQuality = .high
            c.draw(artwork, in: CGRect(x:0,y:0,width:1024,height:1024))
        } else {
        let outer = CGPath(roundedRect:CGRect(x:91,y:91,width:842,height:842),cornerWidth:197,cornerHeight:197,transform:nil)
        c.saveGState()
        c.setShadow(offset:CGSize(width:0,height:-15),blur:22,color:CGColor(gray:0,alpha:0.32))
        c.addPath(outer); c.setFillColor(color(0x0A2038)); c.fillPath(); c.restoreGState()
        c.addPath(outer); c.clip()
        let gradient = CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:[color(0x185473),color(0x081C38)] as CFArray,locations:nil)!
        c.drawLinearGradient(gradient,start:CGPoint(x:290,y:938),end:CGPoint(x:620,y:135),options:[.drawsAfterEndLocation,.drawsBeforeStartLocation])
        c.setLineWidth(5); c.setStrokeColor(CGColor(gray:1,alpha:0.22)); c.addPath(outer); c.strokePath()
        c.translateBy(x:512,y:512); c.rotate(by:0.16)
        let edge = CGPath(roundedRect:CGRect(x:-342,y:-224,width:684,height:448),cornerWidth:145,cornerHeight:145,transform:nil)
        c.addPath(edge); c.setStrokeColor(color(0xCCF9FF)); c.setLineWidth(32); c.strokePath()
        c.setLineWidth(16); c.setStrokeColor(color(0x3A8BAB))
        for x in [-113,113] { c.move(to:CGPoint(x:x,y:-212)); c.addLine(to:CGPoint(x:x,y:212)); c.strokePath() }
        c.setStrokeColor(color(0x45EFCD)); c.setLineWidth(43); c.setLineCap(.round)
        c.move(to:CGPoint(x:-238,y:-85))
        c.addCurve(to:CGPoint(x:225,y:74),control1:CGPoint(x:-60,y:206),control2:CGPoint(x:82,y:-144))
        c.strokePath()
        c.setFillColor(color(0xFFFFFF)); c.fillEllipse(in:CGRect(x:145,y:5,width:144,height:144))
        c.setFillColor(color(0x143955)); c.move(to:CGPoint(x:199,y:40)); c.addLine(to:CGPoint(x:199,y:114)); c.addLine(to:CGPoint(x:254,y:77)); c.fillPath()
        }
        let name = "icon_\(side)x\(side)" + (scale == 2 ? "@2x" : "") + ".png"
        let out = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(out,c.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(out))
    }
}
// Encode the ten standard PNG representations directly into an ICNS container.
let codes = [("icp4",16,1),("ic11",16,2),("icp5",32,1),("ic12",32,2),
             ("ic07",128,1),("ic13",128,2),("ic08",256,1),("ic14",256,2),
             ("ic09",512,1),("ic10",512,2)]
func block(_ tag:String,_ payload:Data) -> Data {
    var size = UInt32(payload.count+8).bigEndian
    var b = Data(tag.utf8)
    withUnsafeBytes(of:&size) { b.append(contentsOf:$0) }
    b.append(payload)
    return b
}
if CommandLine.arguments.count > 2 {
    var items = Data()
    for (tag,side,scale) in codes {
        let name = "icon_\(side)x\(side)" + (scale == 2 ? "@2x" : "") + ".png"
        let data = try Data(contentsOf:folder.appendingPathComponent(name))
        items.append(block(tag,data))
    }
    try block("icns",items).write(to:URL(fileURLWithPath:CommandLine.arguments[2]),options:.atomic)
}
