import Foundation
import CoreGraphics

extension RinkPlayerDetector {
    /// Vision also returns people behind the glass and on the bench. Require
    /// a patch of ice under the blades in the *same frame* as the detection.
    /// A valid helmet or team jersey alone never places a person on the ice.
    struct Surface {
        let width: Int
        let height: Int
        private let pixels: [UInt8]
        private let rim: [Double?]

        init?(_ image: CGImage) {
            let scale = min(1, 448.0 / Double(max(image.width,image.height)))
            let w = Int(Double(image.width)*scale), h = Int(Double(image.height)*scale)
            guard w >= 64, h >= 64, let rgba = rgb(image,width:w,height:h) else { return nil }
            width = w
            height = h
            pixels = rgba
            // Look for the yellow strip immediately above the ice. Small
            // colour patches on shirts and advertising do not span columns.
            var support = [[Int]](repeating:[],count:24)
            for x in stride(from:0,to:w,by:2) {
                var run = 0
                for y in (h/6)..<(h-5) {
                    let k = (y*w+x)*4
                    let r = Int(rgba[k]), g = Int(rgba[k+1]), b = Int(rgba[k+2])
                    if r > 82, g > 60, r-b > 32, g-b > 17, r-g < 66, g-r < 12 {
                        run += 1
                        continue
                    }
                    guard run > 0 else { continue }
                    defer { run = 0 }
                    if run <= max(3,h/24), Self.ice(rgba,k+4*w), Self.ice(rgba,k+4*w*3) {
                        support[x*24/w].append(y)
                    }
                }
            }
            let candidates: [Double?] = support.map { rows in
                guard rows.count >= max(2,w/144) else { return nil }
                let mid = rows.sorted()[rows.count/2]
                guard rows.filter({abs($0-mid) <= max(2,h/56)}).count >= max(2,w/144) else { return nil }
                return Double(mid)/Double(h)
            }
            rim = candidates.indices.map { i in
                guard let y = candidates[i] else { return nil }
                // A short continuous wall suffices, including at a corner.
                let region = max(0,i-3)...min(23,i+3)
                let hits = region.filter { j in
                    guard let other = candidates[j] else { return false }
                    return abs(y-other) <= 0.016 + 0.030*Double(abs(i-j))
                }
                return hits.count >= 3 ? y : nil
            }
        }

        private static func ice(_ rgba: [UInt8],_ i: Int) -> Bool {
            let r = Int(rgba[i]), g = Int(rgba[i+1]), b = Int(rgba[i+2])
            // Ice in shadow may be grey or tinted by the arena lighting.
            return (r+2*g+b) >= 4*103 && max(r,g,b)-min(r,g,b) <= max(36,g/4)
        }

        func farEdge(at x: Double) -> Double? {
            let q = x*24 - 0.5
            var lower: Int?, upper: Int?
            for i in rim.indices where rim[i] != nil && abs(Double(i)-q) <= 3 {
                if Double(i) <= q { lower = i }
                if Double(i) >= q && upper == nil { upper = i }
            }
            if let left = lower, let right = upper, left != right,
               let a = rim[left], let b = rim[right], abs(a-b) < 0.12 {
                return a + (b-a)*(q-Double(left))/Double(right-left)
            }
            if let i = lower ?? upper, abs(Double(i)-q) < 1.6 { return rim[i] }
            return nil
        }

        func supports(_ box: CGRect, focus: CGRect?) -> Bool {
            guard !box.isEmpty, ShiftDetector.unit.contains(box),
                  box.maxY > 0.12, box.maxY < 0.995 else { return false }
            if let edge = farEdge(at:box.midX), box.maxY < edge - 0.003 { return false }
            if let focus, focus.height > 0.035 {
                // A foreground adult at the same depth as a distant skater
                // often has a box reaching the near boards. Allow for stance,
                // perspective and the goalie's larger equipment.
                let depth = max(0,box.maxY-focus.maxY)
                if box.height > 2.25*focus.height + 0.88*depth + 0.02 { return false }
            }
            let cx = Int(box.midX*CGFloat(width))
            let base = Int(box.maxY*CGFloat(height))
            let broad = max(4,Int(box.width*CGFloat(width)*0.91))
            let depth = max(3,Int(box.height*CGFloat(height)*0.16))
            let left = max(0,cx-broad), right = min(width-1,cx+broad)
            let bottom = min(height,base+depth+1)
            guard left < right, bottom-base >= 2 else { return false }
            var ice = 0, under = 0, total = 0, central = 0, sides = 0, margin = 0
            for y in base..<bottom {
                for x in left...right {
                    let onIce = Self.ice(pixels,4*(y*width+x))
                    total += 1
                    if onIce { ice += 1 }
                    if abs(cx-x)*2 <= broad {
                        central += 1
                        if onIce { under += 1 }
                    }
                }
            }
            // Perform a second check alongside the ankles. A flat light
            // panel below a cropped torso must not be mistaken for ice.
            for y in max(0,base-depth)..<base {
                for x in left...right where abs(cx-x)*5 >= broad*3 {
                    margin += 1
                    if Self.ice(pixels,4*(y*width+x)) { sides += 1 }
                }
            }
            guard ice*100 >= total*36, under*100 >= central*20 else { return false }
            return sides*100 >= margin*17 || ice*100 >= total*68
        }
    }
}
