import AVFoundation
import CoreGraphics
import CoreText

/// Original schematic example. Its positions are supplied, never presented as Vision's output.
enum DemoMovie {
    static let width = 960, height = 540, fps = 24, length = 16
    static func generate(in dir:URL, progress:@escaping @Sendable(Double)->Void) async throws -> Match {
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let url = dir.appendingPathComponent("Demo-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL:url,fileType:.mp4)
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:width,AVVideoHeightKey:height
        ])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:[
            kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? LocalError("视频编码器启动失败。") }
        writer.startSession(atSourceTime:.zero)
        var complete = false
        defer { if !complete { writer.cancelWriting(); try? FileManager.default.removeItem(at:url) } }
        guard let pool = adapter.pixelBufferPool else { throw LocalError("无法创建视频缓冲区。") }
        for i in 0..<(length*fps) {
            try Task.checkCancellation()
            var retry = 0
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds:5_000_000)
                retry += 1
                if writer.status != .writing || retry > 1600 { throw writer.error ?? LocalError("示例视频编码超时。") }
            }
            let ok = autoreleasepool { () -> Bool in
                var b:CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&b) == kCVReturnSuccess,let b else { return false }
                CVPixelBufferLockBaseAddress(b,[])
                if let c = CGContext(data:CVPixelBufferGetBaseAddress(b),width:width,height:height,bitsPerComponent:8,
                                     bytesPerRow:CVPixelBufferGetBytesPerRow(b),space:CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo:CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                    draw(c,at:Double(i)/Double(fps))
                }
                CVPixelBufferUnlockBaseAddress(b,[])
                return adapter.append(b,withPresentationTime:CMTime(value:Int64(i),timescale:Int32(fps)))
            }
            guard ok else { throw writer.error ?? LocalError("示例视频写入失败。") }
            if i % 8 == 0 { progress(Double(i)/Double(length*fps)) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? LocalError("示例视频生成失败。") }
        complete = true
        let movie = try await MovieSource.load(url,label:"战术示意")
        var game = Match(name:"演示 · 无球接应",player:"示例球员",team:"红队",number:"88",color:.red,role:"左翼，寻找侧面接应机会",goal:Goal(topic:.support,criterion:"队友控稳球，先看传球线上有没有人。"),demo:true,movies:[movie])
        for i in 0...1 {
            let t = Double(i*8)
            var clip = Highlight(sourceID:movie.id,start:t,end:min(movie.duration,t+8),status:i==0 ? .kept : .pending,favorite:i==0)
            clip.decision = t+3
            clip.moments = [Moment(time:t+3,topic:.support,outcome:i==0 ? .done : .missed)]
            var tokens = [RinkToken(role:.focus),RinkToken(role:.teammate),RinkToken(role:.opponent),RinkToken(role:.opponent),RinkToken(role:.puck)]
            for k in 0..<80 {
                let seconds = t + Double(k) / 10
                let positions = locations(seconds)
                for j in tokens.indices {
                    tokens[j].insert(RinkSample(time:seconds,point:positions[j],knownNumber:j==0))
                }
                let p = display(positions[0])
                clip.boxes.append(PlayerBox(time:seconds,rect:CGRect(x:(p.x-21)/960,y:(p.y-21)/540,width:42/960.0,height:42/540.0),numberSeen:k%10 == 0))
            }
            clip.board.actual.tokens = tokens
            var alt = clip.board.actual.snapshot(at:t+3)
            alt.put(tokens[0],sample:RinkSample(time:t+5,point:CGPoint(x:0.66,y:i==0 ? 0.34 : 0.65),knownNumber:true))
            clip.board.plans = [RinkPlan(name:"另一条接应路线",time:t+3,play:alt)]
            game.clips.append(clip)
        }
        progress(1)
        return game
    }
    private static func locations(_ seconds:Double) -> [CGPoint] {
        let t = seconds.truncatingRemainder(dividingBy:8)
        let u = max(0,min(1,(t-3)/2.5))
        let hero = CGPoint(x:0.35 + 0.051*t,y:0.31 + sin(t*0.7)*0.06 + (seconds < 8 ? 0.36*u : 0))
        let mate = CGPoint(x:0.17 + 0.035*t,y:0.69 + 0.035*cos(t))
        let def = CGPoint(x:0.26 + 0.043*t,y:0.51 + 0.02*cos(t))
        let second = CGPoint(x:0.76+cos(t*0.6)*0.08,y:0.51+sin(t)*0.08)
        let pass = seconds < 8 ? max(0,min(1,(t-5.6)/1.0)) : 0
        let puck = CGPoint(x:mate.x + (hero.x-mate.x)*pass + 0.034,y:mate.y + (hero.y-mate.y)*pass)
        return [hero,mate,def,second,puck]
    }
    private static func display(_ p:CGPoint) -> CGPoint { CGPoint(x:40+880*p.x,y:55+440*p.y) }
    private static func draw(_ c:CGContext,at time:Double) {
        func rgb(_ s:Int) -> CGColor {
            CGColor(red:CGFloat((s>>16)&255)/255,green:CGFloat((s>>8)&255)/255,blue:CGFloat(s&255)/255,alpha:1)
        }
        c.translateBy(x:0,y:540); c.scaleBy(x:1,y:-1)
        c.setFillColor(rgb(0x0c2236)); c.fill(CGRect(x:0,y:0,width:960,height:540))
        c.addPath(CGPath(roundedRect:CGRect(x:40,y:55,width:880,height:440),cornerWidth:104,cornerHeight:104,transform:nil))
        c.setFillColor(rgb(0xE7F4FA)); c.fillPath()
        for x in [335.0,480,625] {
            c.setFillColor(rgb(x == 480 ? 0xF39BA6 : 0x79A8DE)); c.fill(CGRect(x:x-2,y:55,width:4,height:440))
        }
        func disk(_ p:CGPoint,_ r:Double,_ hex:Int,_ outline:Bool = false) {
            let box = CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r)
            if outline { c.setLineWidth(2); c.setStrokeColor(rgb(hex)); c.strokeEllipse(in:box) }
            else { c.setFillColor(rgb(hex)); c.fillEllipse(in:box) }
        }
        disk(CGPoint(x:480,y:275),67,0x79A8DE,true)
        for x in [192.0,768] {
            for y in [175.0,375] {
                disk(CGPoint(x:x,y:y),66,0xE9AAB3,true); disk(CGPoint(x:x,y:y),5,0xE17586)
            }
        }
        func label(_ text:String,_ p:CGPoint,_ size:Double) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[
                NSAttributedString.Key(kCTFontAttributeName as String):CTFontCreateWithName("HelveticaNeue-Bold" as CFString,size,nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):rgb(0xffffff)
            ]))
            c.saveGState()
            c.translateBy(x:p.x,y:p.y); c.scaleBy(x:1,y:-1)
            c.textMatrix = .identity
            c.textPosition = CGPoint(x:-CTLineGetTypographicBounds(line,nil,nil,nil)/2,y:-size*0.35)
            CTLineDraw(line,c); c.restoreGState()
        }
        label("DAVID     /     DEMO                                          OFF-PUCK SUPPORT     •     0\(time < 8 ? 1 : 2)",CGPoint(x:480,y:27),16)
        for (j,p) in locations(time).map(display).enumerated() {
            if j==4 { disk(p,7,0x111E2B); continue }
            disk(p,24,0xffffff); disk(p,21,j<2 ? 0xDF394D : 0x1365BC)
            label(["88","12","27","9"][j],p,19)
        }
    }
}
