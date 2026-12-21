import Foundation
import CoreGraphics

/// Very small, block-printed uniform digits are often rejected by document
/// text detection. Independently inspect connected strokes after isolating
/// coloured ink. These produce *review candidates*, never confirmed players.
enum JerseyGlyphs {
    struct Glyph {
        var points:[CGPoint]
        var frame:CGRect
        var aspect:Double { frame.width / frame.height }
        // A border around a varsity digit creates two bright lines per
        // stroke. Use the silhouette of each row before scoring segments.
        private var outlineSymbol: Character? {
            let height = Int(frame.height) + 1
            var left = [Double](repeating: 1, count: height)
            var right = [Double](repeating: 0, count: height)
            for point in points {
                let y = Int(point.y - frame.minY)
                let x = (point.x - frame.minX) / frame.width
                left[y] = min(left[y], x)
                right[y] = max(right[y], x)
            }
            func rows(_ a: Double, _ b: Double, _ test: (Double, Double) -> Bool) -> Int {
                let start = Int(a * Double(height)), stop = Int(b * Double(height))
                return (start..<stop).filter { test(left[$0], right[$0]) }.count
            }
            // A serif and a wide base can make a 1 almost half as wide
            // as it is high. Its stem remains narrow and uninterrupted.
            if (0.16...0.54).contains(aspect),
               rows(0.32,0.73,{ $1-$0 <= 0.72 && $0 <= 0.58 && $1 >= 0.43 }) >= Int(Double(height)*0.32),
               rows(0.02,0.29,{ $0 < 0.18 && $1 > 0.5 }) >= 2,
               rows(0.74,1,{ $1 > 0.83 }) >= 2 {
                return "1"
            }
            guard (0.46...0.91).contains(aspect) else { return nil }
            let wide: (Double,Double) -> Bool = { $1-$0 > 0.61 }
            guard rows(0,0.22,wide) >= 2, rows(0.40,0.61,wide) >= 2,
                  rows(0.78,1,wide) >= 2 else { return nil }
            // The two openings of 2 and 5 face opposite directions.
            let openLeft: (Double,Double) -> Bool = { $0 > 0.37 && $1 > 0.73 }
            let openRight: (Double,Double) -> Bool = { $1 < 0.63 && $0 < 0.27 }
            let n = max(2, height / 19)
            if rows(0.21,0.41,openLeft) >= n && rows(0.57,0.80,openRight) >= n { return "2" }
            if rows(0.21,0.41,openRight) >= n && rows(0.57,0.80,openLeft) >= n { return "5" }
            return nil
        }

        var symbol:Character? {
            if let outlineSymbol { return outlineSymbol }
            // Estimate the slant from top and bottom quarters, then measure
            // the three horizontal and four vertical strokes of a varsity digit.
            let cx = frame.midX, cy = frame.midY, h = frame.height
            let upper = points.filter { $0.y < cy - 0.24*h }
            let lower = points.filter { $0.y > cy + 0.24*h }
            guard !upper.isEmpty,!lower.isEmpty else { return nil }
            func mean(_ a:[CGPoint])->Double { a.reduce(0){$0+$1.x}/Double(a.count) }
            let shear = min(0.46,max(-0.46,(mean(lower)-mean(upper))/(h*0.74)))
            let xs = points.map { ($0.x-cx)-shear*($0.y-cy) }
            guard let left = xs.min(), let right = xs.max(), right > left else { return nil }
            let width = right-left
            let ratio = width/h
            guard (0.14...0.91).contains(ratio) else { return nil }
            let density = Double(points.count) / ((width+1)*(h+1))
            if ratio < 0.30 && density > 0.48 { return "1" }
            guard (0.23...0.90).contains(density) else { return nil }
            var counts = Array(repeating:0.0,count:9)
            for (i,p) in points.enumerated() {
                let x = (xs[i]-left)/width, y = (p.y-frame.minY)/h
                if x > 0.26, x < 0.74 {
                    if y < 0.20 { counts[0] += 1 }
                    if abs(y-0.5) < 0.105 { counts[3] += 1 }
                    if y > 0.8 { counts[6] += 1 }
                    if abs(x-0.50) < 0.105 {
                        if abs(y-0.265) < 0.072 { counts[7] += 1 }
                        if abs(y-0.735) < 0.072 { counts[8] += 1 }
                    }
                }
                if abs(y-0.26)<0.108 {
                    if x < 0.35 { counts[1] += 1 }
                    if x > 0.65 { counts[2] += 1 }
                }
                if abs(y-0.74)<0.108 {
                    if x < 0.35 { counts[4] += 1 }
                    if x > 0.65 { counts[5] += 1 }
                }
            }
            let a = width*h
            let strengths = counts.enumerated().map { j,n in min(1,n / (a * (j >= 7 ? 0.030 : (j % 3 == 0 ? 0.095 : 0.075)))) }
            let templates = ["1110111","0010010","1011101","1011011","0111010","1101011","1101111","1010010","1111111","1111011"]
            let scores = templates.enumerated().map { i,mask -> (Int,Double) in
                let error = mask.enumerated().reduce(0.0) { sum,item in
                    let v = strengths[item.offset], target = item.element == "1" ? 0.80 : 0.06
                    return sum + (v-target)*(v-target)
                }
                return (i,error)
            }.sorted { $0.1 < $1.1 }
            guard scores[0].1 < 0.88, scores[1].1-scores[0].1 > 0.025 else {return nil}
            if scores[0].0 == 8 && max(strengths[7],strengths[8]) > 0.74 { return nil }
            return Character(String(scores[0].0))
        }
    }

    static func read(_ image:CGImage) -> String? {
        let h = 120, w = min(220,max(20,Int(Double(image.width)*120/Double(image.height))))
        guard let c = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,
                                 space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0), let data = c.data else {return nil}
        c.interpolationQuality = .high
        c.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        let bytes = data.assumingMemoryBound(to:UInt8.self)
        var glyphs:[Glyph] = []
        for i in 0..<(w*h) where bytes[i] < 121 {
            var todo = [i], points:[CGPoint] = []
            var x0 = w,y0=h,x1=0,y1=0
            bytes[i] = 255
            while let j = todo.popLast() {
                let x=j%w,y=j/w
                x0=min(x,x0);y0=min(y0,y);x1=max(x1,x);y1=max(y1,y)
                points.append(CGPoint(x:x,y:y))
                for k in [j-1,j+1,j-w,j+w] where k >= 0 && k < w*h && abs(k%w-x) <= 1 && bytes[k]<121 {
                    bytes[k]=255; todo.append(k)
                }
            }
            guard points.count >= 32, (15...56).contains(y1-y0), x1-x0 > 2, y0 > 4, y1 < 105,
                  x0>0,x1<w-1, (31...86).contains((y0+y1)/2) else {continue}
            let g = Glyph(points:points,frame:CGRect(x:x0,y:y0,width:x1-x0,height:y1-y0))
            if g.aspect < 1.05 {glyphs.append(g)}
        }
        glyphs.sort { $0.frame.minX < $1.frame.minX }
        guard (2...3).contains(glyphs.count),let first = glyphs.first else {return nil}
        var answer = ""
        for (i,g) in glyphs.enumerated() {
            let a = g.frame
            guard (0.72...1.35).contains(a.height/first.frame.height),
                  abs(a.midY-first.frame.midY)<first.frame.height*0.35 else { return nil }
            if i>0 {
                let gap = (a.minX-glyphs[i-1].frame.maxX) / first.frame.height
                guard (-0.14...0.42).contains(gap) else { return nil }
            }
            guard let digit = g.symbol else { return nil }
            answer.append(digit)
        }
        return answer
    }
}
