import AVFoundation
import CoreGraphics
import Foundation

/// The camera's own movement through a passage. Following a rush by hand
/// pans, tilts, rolls and zooms a little in every frame, and over some seconds
/// that adds up to several bodies. A search between two sightings runs in
/// steadied coordinates, so that a pan does not look like a skater's sprint.
struct CameraPath: Sendable {
    /// x' = a·x − b·y + tx, y' = b·x + a·y + ty, in fractions of the picture height.
    struct Move: Sendable, Equatable {
        var a = 1.0, b = 0.0, tx = 0.0, ty = 0.0
        func apply(_ p: CGPoint) -> CGPoint { CGPoint(x: a*p.x - b*p.y + tx, y: b*p.x + a*p.y + ty) }
        /// This move after `first`.
        func after(_ first: Move) -> Move {
            Move(a: a*first.a - b*first.b, b: b*first.a + a*first.b,
                 tx: a*first.tx - b*first.ty + tx, ty: b*first.tx + a*first.ty + ty)
        }
        var inverse: Move {
            let n = a*a + b*b, p = a/n, q = -b/n
            return Move(a: p, b: q, tx: -(p*tx - q*ty), ty: -(q*tx + p*ty))
        }
        func mixed(_ o: Move, _ f: Double) -> Move {
            Move(a: a+(o.a-a)*f, b: b+(o.b-b)*f, tx: tx+(o.tx-tx)*f, ty: ty+(o.ty-ty)*f)
        }
    }
    private var steps: [(time: Double, move: Move, run: Int)] = []
    private var last: Stands?

    init() {}

    /// Returns the movement since the previous frame, nil if there is none to compare.
    @discardableResult
    mutating func add(_ image: CGImage, at time: Double) -> Move? {
        guard steps.last.map({ $0.time < time - 1e-6 }) ?? true, let now = Stands(image) else { return nil }
        defer { last = now }
        guard let old = last, let previous = steps.last else {
            steps.append((time, Move(), steps.count))
            return nil
        }
        guard let move = now.move(from: old) else {
            steps.append((time, Move(), steps.count))
            return nil
        }
        steps.append((time, move.after(previous.move), previous.run))
        return move
    }

    /// Where a fixed point of the first picture (fractions of its height) is
    /// in a later one; nil outside the passage or across a cut.
    func carry(_ point: CGPoint, from: Double, to: Double) -> CGPoint? {
        guard let a = move(at: from), let b = move(at: to), a.run == b.run else { return nil }
        return b.move.apply(a.move.inverse.apply(point))
    }

    private func move(at time: Double) -> (move: Move, run: Int)? {
        guard let i = steps.indices.min(by: { abs(steps[$0].time-time) < abs(steps[$1].time-time) }) else { return nil }
        let near = steps[i]
        if abs(near.time-time) < 0.02 { return (near.move, near.run) }
        let j = near.time < time ? i+1 : i-1
        guard steps.indices.contains(j) else { return abs(near.time-time) < 0.3 ? (near.move, near.run) : nil }
        let other = steps[j]
        guard near.run == other.run else { return nil }
        return (near.move.mixed(other.move, (time-near.time)/(other.time-near.time)), near.run)
    }

    /// Boards and stands at three sizes. The large shift comes from the whole
    /// background, the exact one from the agreement of many separate patches,
    /// so that people in front of the boards have no say.
    struct Stands: Sendable {
        private struct Level: Sendable { let width, height: Int; let gray: [UInt8] }
        private let levels: [Level]   // 80, 160 and 320 pixels wide

        init?(_ image: CGImage) {
            let w = 320, h = 180
            guard let px = RinkPlayerDetector.rgb(image, width: w, height: h) else { return nil }
            var gray = [UInt8](repeating: 0, count: w*h)
            for i in 0..<(w*h) { gray[i] = UInt8((Int(px[4*i]) + 2*Int(px[4*i+1]) + Int(px[4*i+2]))/4) }
            var all = [Level(width: w, height: h, gray: gray)]
            for _ in 0..<2 {
                let a = all[0], cw = a.width/2, ch = a.height/2
                var half = [UInt8](repeating: 0, count: cw*ch)
                for y in 0..<ch { for x in 0..<cw {
                    let k = 2*y*a.width+2*x
                    half[y*cw+x] = UInt8((Int(a.gray[k])+Int(a.gray[k+1])+Int(a.gray[k+a.width])+Int(a.gray[k+a.width+1])+2)/4)
                } }
                all.insert(Level(width: cw, height: ch, gray: half), at: 0)
            }
            levels = all
        }

        private static func loss(_ a: Level, _ b: Level, x: Int, y: Int, side: Int, dx: Int, dy: Int) -> Int? {
            guard x+dx >= 0, y+dy >= 0, x+dx+side <= b.width, y+dy+side <= b.height else { return nil }
            var total = 0
            for v in 0..<side {
                let p = (y+v)*a.width+x, q = (y+dy+v)*b.width+x+dx
                for u in 0..<side { total += abs(Int(a.gray[p+u])-Int(b.gray[q+u])) }
            }
            return total
        }

        /// How far the background moved from `old` to this frame; nil for a cut.
        func move(from old: Stands) -> Move? {
            let a = old.levels[0], b = levels[0]
            var best = Double.infinity, base = (0, 0)
            for dy in -8...8 { for dx in -26...26 {
                var total = 0, count = 0
                for y in stride(from: max(2, -dy), to: min(26, b.height-dy), by: 1) {
                    for x in stride(from: max(1, -dx) + y%2, to: min(79, 80-dx), by: 2) {
                        total += min(46, abs(Int(a.gray[y*80+x])-Int(b.gray[(y+dy)*80+x+dx])))
                        count += 1
                    }
                }
                guard count > 120 else { continue }
                let mean = Double(total)/Double(count)
                let score = mean + 0.02*Double(abs(dx)+abs(dy))
                if score < best { best = score; base = (dx, dy) }
            } }
            guard best < 30 else { return nil }
            // 160 wide: patches may leave the coarse estimate by three pixels.
            var shift = (x: Double(base.0)*2, y: Double(base.1)*2)
            var seen: [(at: CGPoint, to: CGPoint)] = []
            for (level, reach, side) in [(1, 3, 10), (2, 3, 16)] {
                let a = old.levels[level], b = levels[level]
                let cx = Int(shift.x.rounded()), cy = Int(shift.y.rounded())
                var found: [(x: Double, y: Double)] = []
                for y in stride(from: side/2, to: a.height*52/100, by: side) {
                    for x in stride(from: 2, to: a.width-side-1, by: side) {
                        var low = 255, high = 0
                        for v in stride(from: 0, to: side, by: 2) { for u in stride(from: 0, to: side, by: 2) {
                            let g = Int(a.gray[(y+v)*a.width+x+u]); low = min(low,g); high = max(high,g)
                        } }
                        guard high-low >= 34 else { continue }
                        var grid = [Int?](repeating: nil, count: (2*reach+1)*(2*reach+1)), least = Int.max, at = (0, 0)
                        for v in -reach...reach { for u in -reach...reach {
                            guard let l = Self.loss(a, b, x: x, y: y, side: side, dx: cx+u, dy: cy+v) else { continue }
                            grid[(v+reach)*(2*reach+1)+u+reach] = l
                            if l < least { least = l; at = (u, v) }
                        } }
                        // A minimum on the rim is no minimum.
                        guard abs(at.0) < reach, abs(at.1) < reach, least < side*side*20 else { continue }
                        func value(_ u: Int, _ v: Int) -> Double? { grid[(v+reach)*(2*reach+1)+u+reach].map(Double.init) }
                        func fine(_ l: Double?, _ r: Double?) -> Double {
                            guard let l, let r, l+r-2*Double(least) > 1 else { return 0 }
                            return max(-0.5, min(0.5, 0.5*(l-r)/(l+r-2*Double(least))))
                        }
                        let to = (Double(cx+at.0)+fine(value(at.0-1,at.1), value(at.0+1,at.1)),
                                      Double(cy+at.1)+fine(value(at.0,at.1-1), value(at.0,at.1+1)))
                        found.append(to)
                        if level == 2 {
                            let p = CGPoint(x: (Double(x)+Double(side)/2)/180, y: (Double(y)+Double(side)/2)/180)
                            seen.append((p, CGPoint(x: p.x+to.0/180, y: p.y+to.1/180)))
                        }
                    }
                }
                guard found.count >= 6 else {
                    if level == 1 { shift = (shift.x*2, shift.y*2) }
                    continue
                }
                let mx = found.map(\.x).sorted()[found.count/2], my = found.map(\.y).sorted()[found.count/2]
                shift = level == 1 ? (mx*2, my*2) : (mx, my)
            }
            let plain = Move(tx: shift.x/180, ty: shift.y/180)
            guard seen.count >= 10 else { return plain }
            // Least squares for shift, roll and zoom; patches that disagree
            // (people, reflections) lose their weight.
            var move = plain
            for round in 0..<8 {
                let width = round < 3 ? 0.016 : 0.007
                var n = 0.0, mx = 0.0, my = 0.0, ux = 0.0, uy = 0.0
                var weights = [Double](repeating: 0, count: seen.count)
                for (i, s) in seen.enumerated() {
                    let q = move.apply(s.at), e = hypot(q.x-s.to.x, q.y-s.to.y)/width
                    let w = e < 1 ? (1-e*e)*(1-e*e) : 0
                    weights[i] = w
                    n += w; mx += w*s.at.x; my += w*s.at.y; ux += w*s.to.x; uy += w*s.to.y
                }
                guard n > 4 else { return plain }
                mx /= n; my /= n; ux /= n; uy /= n
                var spread = 0.0, along = 0.0, across = 0.0
                for (i, s) in seen.enumerated() where weights[i] > 0 {
                    let x = s.at.x-mx, y = s.at.y-my, u = s.to.x-ux, v = s.to.y-uy
                    spread += weights[i]*(x*x+y*y)
                    along += weights[i]*(x*u+y*v)
                    across += weights[i]*(x*v-y*u)
                }
                // A small prior against zoom and roll when patches lie close together.
                let a = (along+0.02)/(spread+0.02), b = across/(spread+0.02)
                move = Move(a: a, b: b, tx: ux-(a*mx-b*my), ty: uy-(b*mx+a*my))
            }
            return abs(move.a-1) < 0.12 && abs(move.b) < 0.12 ? move : plain
        }
    }
}

/// Follow one skater from the last clear sighting to the next while somebody
/// else stands in the way.
///
/// A person detector needs a whole body. Behind another player usually only
/// the helmet and a shoulder remain. Both ends of the passage are known, so
/// every frame between them is scored for that remaining part and the single
/// best continuous path through all frames is taken. A frame in which nothing
/// fits is not filled unless the frames around it are sure.
final class CoveredSearch {
    struct Sighting { let time: Double; let rect: CGRect }
    struct Place { let time: Double; let rect: CGRect; let cost: Double }

    let left: [Sighting], right: [Sighting]
    private(set) var hue: Int?
    /// The helmet colour was given, not read from the two ends.
    private let certain: Bool
    private let camera: CameraPath
    private let aspect: Double          // picture width / height
    private var windows: [(time: Double, pixels: Pixels)] = []
    private var anchors: [(sighting: Sighting, pixels: Pixels)] = []

    var from: Double { left[left.count-1].time }
    var to: Double { right[0].time }
    /// First and last frame of interest, including the sightings outside the passage.
    var first: Double { left[0].time }
    var last: Double { right[right.count-1].time }

    /// A resampled part of the picture in which the skater is 62 pixels tall.
    private struct Pixels {
        let width, height: Int
        let rgb: [UInt8]
        /// Picture units (fractions of its height) of the first pixel and of one pixel.
        let origin: CGPoint
        let scale: Double

        init?(_ image: CGImage, centre: CGPoint, width: Int, height: Int, scale: Double) {
            guard width > 8, height > 8, width < 1200, height < 1200, scale > 0,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width*4,
                                    space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue),
                  let data = c.data else { return nil }
            self.width = width; self.height = height; self.scale = scale
            origin = CGPoint(x: centre.x - Double(width)/2*scale, y: centre.y - Double(height)/2*scale)
            let h = 1/scale, w = h*Double(image.width)/Double(image.height)
            // Neutral grey outside the picture never resembles a skater.
            c.setFillColor(CGColor(gray: 0.5, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: width, height: height))
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: -origin.x/scale, y: Double(height) - h + origin.y/scale, width: w, height: h))
            let p = data.assumingMemoryBound(to: UInt8.self)
            var out = [UInt8](repeating: 0, count: width*height*3)
            for i in 0..<(width*height) { out[3*i] = p[4*i]; out[3*i+1] = p[4*i+1]; out[3*i+2] = p[4*i+2] }
            rgb = out
        }
    }

    /// Sums over any rectangle of a window, per colour and for the helmet hue.
    private struct Sums {
        let width, height: Int
        private var table: [Int32]
        init(_ p: Pixels, hue: Int?) {
            width = p.width; height = p.height
            let w = p.width+1
            table = [Int32](repeating: 0, count: w*(p.height+1)*4)
            table.withUnsafeMutableBufferPointer { t in
                for y in 0..<p.height {
                    var r: Int32 = 0, g: Int32 = 0, b: Int32 = 0, n: Int32 = 0
                    for x in 0..<p.width {
                        let i = 3*(y*p.width+x)
                        let R = Int(p.rgb[i]), G = Int(p.rgb[i+1]), B = Int(p.rgb[i+2])
                        r += Int32(R); g += Int32(G); b += Int32(B)
                        if let hue, SkaterKit.accent(R, G, B) == hue { n += 1 }
                        let k = 4*((y+1)*w+x+1), up = k-4*w
                        t[k] = t[up]+r; t[k+1] = t[up+1]+g; t[k+2] = t[up+2]+b; t[k+3] = t[up+3]+n
                    }
                }
            }
        }
        /// Mean colour and share of the helmet hue.
        @inline(__always) func mean(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> SIMD4<Float>? {
            let a = max(0,x0), b = max(0,y0), c = min(width,x1), d = min(height,y1)
            guard c-a >= (x1-x0+1)/2, d-b >= (y1-y0+1)/2, c > a, d > b else { return nil }
            let w = width+1
            let i = 4*(b*w+a), j = 4*(b*w+c), k = 4*(d*w+a), l = 4*(d*w+c)
            let n = Float((c-a)*(d-b))
            return SIMD4(Float(table[l]-table[j]-table[k]+table[i]), Float(table[l+1]-table[j+1]-table[k+1]+table[i+1]),
                         Float(table[l+2]-table[j+2]-table[k+2]+table[i+2]), Float(table[l+3]-table[j+3]-table[k+3]+table[i+3])) / n
        }
    }

    private struct Block { let x0, y0, x1, y1: Int; let weight: Float; let ceiling: Float }
    /// Around the helmet centre: helmet, then collar and shoulders.
    private static let helmetBlocks: [Block] = [
        Block(x0: -6, y0: -6, x1: 0, y1: 0, weight: 1, ceiling: 70), Block(x0: 0, y0: -6, x1: 6, y1: 0, weight: 1, ceiling: 70),
        Block(x0: -6, y0: 0, x1: 0, y1: 6, weight: 1, ceiling: 70), Block(x0: 0, y0: 0, x1: 6, y1: 6, weight: 1, ceiling: 70),
        Block(x0: -6, y0: 7, x1: 0, y1: 17, weight: 0.5, ceiling: 60), Block(x0: 0, y0: 7, x1: 6, y1: 17, weight: 0.5, ceiling: 60)]
    /// Around the top centre of the body: the upper half in 5 × 5 pixels.
    private static let bodyBlocks: [Block] = {
        var all: [Block] = []
        for row in 0..<6 { for col in -3..<3 {
            all.append(Block(x0: col*5, y0: row*5, x1: col*5+5, y1: row*5+5, weight: row < 3 ? 1.2 : 0.8, ceiling: 62))
        } }
        return all
    }()
    private var blocks: [Block] { hue == nil ? Self.bodyBlocks : Self.helmetBlocks }

    /// - left, right: sightings on both sides in time order, nearest at the gap.
    /// - hue: helmet colour class of `SkaterKit`, nil for a black, white or grey helmet.
    init?(left: [Sighting], right: [Sighting], hue: Int?, camera: CameraPath, aspect: Double) {
        guard let a = left.last, let b = right.first, b.time > a.time, aspect > 0,
              left.allSatisfy({ $0.rect.height > 0.012 }), right.allSatisfy({ $0.rect.height > 0.012 }),
              camera.carry(.zero, from: a.time, to: b.time) != nil else { return nil }
        self.left = Array(left.suffix(4)); self.right = Array(right.prefix(4))
        self.hue = hue; certain = hue != nil; self.camera = camera; self.aspect = aspect
        func median(_ s: [Sighting]) -> Double { s.map { Double($0.rect.height) }.sorted()[s.count/2] }
        tall = (median(self.left), median(self.right))
        guard max(tall.0, tall.1) < 2.1*min(tall.0, tall.1) else { return nil }
    }
    private let tall: (Double, Double)

    // Picture units: x and y as fractions of the picture *height*.
    private func unit(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x*aspect, y: p.y) }
    private func height(at time: Double) -> Double {
        let f = min(1, max(0, (time-from)/(to-from)))
        return tall.0 + (tall.1-tall.0)*f
    }
    /// Top centre of the body on the straight, steadied line between the two ends.
    private func expected(at time: Double) -> CGPoint? {
        let a = left[left.count-1].rect, b = right[0].rect
        guard let end = camera.carry(unit(CGPoint(x: b.midX, y: b.minY)), from: to, to: from) else { return nil }
        let start = unit(CGPoint(x: a.midX, y: a.minY)), f = min(1, max(0, (time-from)/(to-from)))
        return camera.carry(CGPoint(x: start.x+(end.x-start.x)*f, y: start.y+(end.y-start.y)*f), from: from, to: time)
    }

    private static let body = 62.0
    /// Reach of the search in body heights, from the straight line.
    private var reach: (x: Double, y: Double) {
        let s = min(5, to-from)
        return (0.8 + 0.52*s, 0.24 + 0.05*s)
    }

    /// Pictures looked at between the two ends.
    var frames: Int { windows.count }

    func wants(_ time: Double) -> Bool { time > from + 0.02 && time < to - 0.02 }
    func anchors(at time: Double) -> Bool { (left+right).contains { abs($0.time-time) < 0.02 } }

    func add(_ image: CGImage, at time: Double) {
        if let s = (left+right).first(where: { abs($0.time-time) < 0.02 }) {
            let scale = Double(s.rect.height)/Self.body
            let centre = unit(CGPoint(x: s.rect.midX, y: s.rect.minY + s.rect.height*0.3))
            if let p = Pixels(image, centre: centre, width: certain ? 110 : 170, height: 80, scale: scale) { anchors.append((s, p)) }
        } else if wants(time), let top = expected(at: time) {
            let h = height(at: time), scale = h/Self.body
            let w = 2*Int((reach.x*Self.body).rounded(.up)) + 60, t = 2*Int((reach.y*Self.body).rounded(.up)) + 76
            if let p = Pixels(image, centre: CGPoint(x: top.x, y: top.y + 0.2*h), width: w, height: t, scale: scale) {
                windows.append((time, p))
            }
        }
    }

    /// The colour class of the helmet on one side of the passage, if there is
    /// a clear one. White, black and grey helmets have none.
    private func helmet(late: Bool) -> Int? {
        let side = anchors.filter { ($0.sighting.time >= to-0.001) == late }
        var votes: [Int: Int] = [:]
        for (s, p) in side {
            let c = unit(CGPoint(x: s.rect.midX, y: s.rect.minY))
            let x = Int(((c.x-p.origin.x)/p.scale).rounded()), y = Int(((c.y-p.origin.y)/p.scale).rounded())
            let half = min(16, Int(0.42*Double(s.rect.width)*aspect/p.scale))
            var best: (Float, Int) = (0, 0)
            for hue in 3...8 {
                let sums = Sums(p, hue: hue)
                for v in y...(y+10) { for u in stride(from: x-half, through: x+half, by: 2) {
                    guard let near = sums.mean(u-4, v-4, u+5, v+5)?.w, let wide = sums.mean(u-11, v-11, u+12, v+12)?.w else { continue }
                    let clear = near - max(0, wide-0.30)
                    if clear > best.0 { best = (clear, hue) }
                } }
            }
            if best.0 >= 0.5 { votes[best.1, default: 0] += 1 }
        }
        guard let top = votes.max(by: { $0.value < $1.value }), top.value*3 >= side.count*2 else { return nil }
        return top.key
    }

    private struct Look { let means: [SIMD3<Float>]; let weights: [Float] }

    @inline(__always) private static func difference(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        let d = a-b, light = (d.x+d.y+d.z)/3
        let c = d - SIMD3(repeating: light)
        return (abs(d.x)+abs(d.y)+abs(d.z)+abs(c.x)+abs(c.y)+abs(c.z))/3
    }

    /// Where the reference point sits in a sighting, in window pixels.
    private func reference(_ s: Sighting, _ p: Pixels, _ sums: Sums) -> (x: Int, y: Int)? {
        let c = unit(CGPoint(x: s.rect.midX, y: s.rect.minY))
        let x = Int(((c.x-p.origin.x)/p.scale).rounded()), y = Int(((c.y-p.origin.y)/p.scale).rounded())
        guard hue != nil else { return (x, y) }
        // The most solid patch of the helmet colour in the top quarter.
        let half = Int(0.55*Double(s.rect.width)*aspect/p.scale) + 3
        var best: (Float, Int, Int)?
        for v in (y-1)...(y+16) { for u in (x-half)...(x+half) {
            guard let m = sums.mean(u-5, v-5, u+5, v+5) else { continue }
            if m.w > (best?.0 ?? 0) + 0.001 { best = (m.w, u, v) }
        } }
        guard let best, best.0 >= 0.22 else { return nil }
        return (best.1, best.2)
    }

    private func look(_ sums: Sums, _ x: Int, _ y: Int, width: Int) -> Look? {
        var means: [SIMD3<Float>] = [], weights: [Float] = []
        for b in blocks {
            guard let m = sums.mean(x+b.x0, y+b.y0, x+b.x1, y+b.y1) else { return nil }
            let own = SIMD3(m.x, m.y, m.z)
            means.append(own)
            guard hue == nil else { weights.append(b.weight); continue }
            // Ice or boards beside the body say nothing about the skater.
            let sides = [sums.mean(x-width/2-13, y+b.y0, x-width/2-4, y+b.y1), sums.mean(x+width/2+4, y+b.y0, x+width/2+13, y+b.y1)]
                .compactMap { $0 }.map { Self.difference(own, SIMD3($0.x,$0.y,$0.z)) }
            let inside = abs((b.x0+b.x1)/2) <= width/2 + 1
            weights.append(inside ? b.weight * min(1, (sides.min() ?? 0)/34) : 0)
        }
        guard weights.reduce(0,+) > (hue == nil ? 5 : 1) else { return nil }
        return Look(means: means, weights: weights)
    }

    private func cost(_ sums: Sums, _ x: Int, _ y: Int, _ looks: [Look]) -> Float {
        var seen: [SIMD3<Float>?] = []
        seen.reserveCapacity(blocks.count)
        for b in blocks { seen.append(sums.mean(x+b.x0, y+b.y0, x+b.x1, y+b.y1).map { SIMD3($0.x,$0.y,$0.z) }) }
        var best = Float.infinity
        for look in looks {
            if hue != nil {
                var total: Float = 0, weight: Float = 0
                for (i,b) in blocks.enumerated() {
                    total += look.weights[i]*(seen[i].map { min(b.ceiling, Self.difference($0, look.means[i])) } ?? b.ceiling)
                    weight += look.weights[i]
                }
                best = min(best, total/weight)
            } else {
                // Part of the body is covered: judge by the better 55 %, and
                // by the whole head. White cloth alone also fits the boards.
                var parts: [(Float, Float)] = []
                var weight: Float = 0, head: Float = 0
                for (i,b) in blocks.enumerated() {
                    let d = seen[i].map { min(b.ceiling, Self.difference($0, look.means[i])) } ?? b.ceiling
                    if b.y0 < 15 && b.x0 >= -5 && b.x0 < 5 { head += d/6 }
                    guard look.weights[i] > 0.12 else { continue }
                    parts.append((d, look.weights[i]))
                    weight += look.weights[i]
                }
                parts.sort { $0.0 < $1.0 }
                var total: Float = 0, used: Float = 0
                for p in parts where used < 0.55*weight { total += p.0*p.1; used += p.1 }
                best = min(best, 0.6*total/max(0.01, used) + 0.4*head)
            }
        }
        if hue != nil {
            let near = sums.mean(x-4, y-4, x+5, y+5)?.w ?? 0, wide = sums.mean(x-11, y-11, x+12, y+12)?.w ?? 0
            // A red banner or red trousers are larger than a helmet.
            let solid = min(1, max(0, near - max(0, wide-0.30))/0.62)
            best = 0.45*best + 30*(1-solid)
        }
        return best
    }

    /// Highest cost of a frame that counts as seen.
    private var limit = 24.0
    private(set) var turned = false

    /// A yellow helmet is lost in front of a yellow kick plate. The rest of
    /// the body may still stand out.
    private func secondChoice() -> (looks: [Look], left: (dx: Double, dy: Double), right: (dx: Double, dy: Double))? {
        guard !certain, hue != nil else { return nil }
        hue = nil
        return prepare()
    }

    /// Appearance and position of the followed part at both ends, or nil when
    /// they do not show one person who can be told from the surroundings.
    private func prepare() -> (looks: [Look], left: (dx: Double, dy: Double), right: (dx: Double, dy: Double))? {
        var looks: [Look] = []
        var sides: [(late: Bool, sums: Sums, x: Int, y: Int, look: Look)] = []
        var ends: [Double: (dx: Double, dy: Double)] = [:]
        for (s, p) in anchors {
            let sums = Sums(p, hue: hue)
            guard let r = reference(s, p, sums) else { continue }
            let wide = Int(Double(s.rect.width)*aspect/p.scale)
            if let look = look(sums, r.x, r.y, width: wide) {
                looks.append(look)
                sides.append((s.time >= to-0.001, sums, r.x, r.y, look))
            }
            let c = unit(CGPoint(x: s.rect.midX, y: s.rect.minY))
            // Offset of the reference point from the top centre, in bodies.
            ends[s.time] = ((p.origin.x + Double(r.x)*p.scale - c.x)/Double(s.rect.height),
                            (p.origin.y + Double(r.y)*p.scale - c.y)/Double(s.rect.height))
        }
        guard !looks.isEmpty, let a = ends[from], let b = ends[to] else { return nil }
        guard !certain else { return (looks, a, b) }
        var same = Float.infinity, around: [Float] = []
        for s in sides {
            let others = sides.filter { $0.late != s.late }.map(\.look)
            guard !others.isEmpty else { return nil }
            for dy in stride(from: -4, through: 4, by: 2) { for dx in stride(from: -6, through: 6, by: 2) {
                same = min(same, cost(s.sums, s.x+dx, s.y+dy, others))
            } }
            for dy in stride(from: -4, through: 4, by: 4) {
                for dx in stride(from: 30, through: 66, by: 3) {
                    around.append(cost(s.sums, s.x+dx, s.y+dy, [s.look]))
                    around.append(cost(s.sums, s.x-dx, s.y+dy, [s.look]))
                }
            }
        }
        around.sort()
        let background = Double(around[around.count/12])
        limit = hue == nil ? min(17, 0.58*background) : 20
        guard background >= 22 else { return nil }
        // A skater who turns looks different at the other end. Over a moment
        // that is acceptable if every single frame in between fits closely.
        turned = Double(same) > (hue == nil ? 14 : 20)
        guard !turned || (to-from < 0.85 && Double(same) <= 26) else { return nil }
        return (looks, a, b)
    }

    /// The skater in each frame between the two sightings; empty when the
    /// passage as a whole gives no convincing path.
    func solve() -> [Place] {
        let frames = windows.sorted { $0.time < $1.time }
        guard frames.count >= 1 else { return [] }
        if !certain {
            let before = helmet(late: false), after = helmet(late: true)
            if let before, let after {
                guard before == after else { return [] }
                hue = before
            }
        }
        guard let ends = prepare() ?? secondChoice() else { return [] }
        let (looks, a, b) = ends
        let step = 2
        let rx = Int(reach.x*Self.body)/step, ry = Int(reach.y*Self.body)/step
        let columns = 2*rx+1, rows = 2*ry+1
        struct Map { let time: Double; let cost: [Float]; let x, y: Int; let pixels: Pixels }
        var maps: [Map] = []
        for (time, p) in frames {
            guard let top = expected(at: time) else { return [] }
            let f = (time-from)/(to-from), h = height(at: time)
            let line = CGPoint(x: top.x + (a.dx+(b.dx-a.dx)*f)*h, y: top.y + (a.dy+(b.dy-a.dy)*f)*h)
            let x = Int(((line.x-p.origin.x)/p.scale).rounded()), y = Int(((line.y-p.origin.y)/p.scale).rounded())
            let sums = Sums(p, hue: hue)
            var map = [Float](repeating: 60, count: rows*columns)
            for j in 0..<rows { for i in 0..<columns {
                let u = x+(i-rx)*step, v = y+(j-ry)*step
                guard u > 2, v > 2, u < p.width-2, v < p.height-2 else { continue }
                map[j*columns+i] = min(60, cost(sums, u, v, looks))
            } }
            maps.append(Map(time: time, cost: map, x: x, y: y, pixels: p))
        }
        // Best continuous path. Cells are relative to the straight line, so a
        // steady skater stays in one cell. Both ends are fixed in the middle.
        let centre = ry*columns+rx
        var score = [Float](repeating: .infinity, count: rows*columns)
        score[centre] = 0
        var back: [[Int32]] = []
        var before = from
        func advance(_ dt: Double, _ cost: [Float]?) -> [Int32] {
            // Skaters change speed by a few tenths of their height per step.
            let sx = Float(0.62*dt*Self.body/Double(step))+0.55, sy = Float(0.22*dt*Self.body/Double(step))+0.45
            let mx = min(12, Int((2.6*sx).rounded(.up))), my = min(6, Int((2.6*sy).rounded(.up)))
            var next = [Float](repeating: .infinity, count: rows*columns)
            var origin = [Int32](repeating: -1, count: rows*columns)
            for dy in -my...my { for dx in -mx...mx {
                let move = 3*((Float(dx)/(2*sx))*(Float(dx)/(2*sx)) + (Float(dy)/(2*sy))*(Float(dy)/(2*sy)))
                for j in max(0,dy)..<min(rows,rows+dy) {
                    let row = j*columns, old = (j-dy)*columns-dx
                    for i in max(0,dx)..<min(columns,columns+dx) {
                        let value = score[old+i]+move
                        if value < next[row+i] { next[row+i] = value; origin[row+i] = Int32(old+i) }
                    }
                }
            } }
            // One hidden frame may not outweigh the rest of the path.
            if let cost { for k in next.indices { next[k] += min(cost[k], 48) } }
            score = next
            return origin
        }
        for m in maps { back.append(advance(m.time-before, m.cost)); before = m.time }
        let close = advance(to-before, nil)
        guard score[centre].isFinite, close[centre] >= 0 else { return [] }
        var cells = [Int](repeating: 0, count: maps.count), k = Int(close[centre])
        for n in maps.indices.reversed() {
            guard k >= 0 else { return [] }
            cells[n] = k
            k = Int(back[n][k])
        }
        var places: [Place] = []
        for (n,m) in maps.enumerated() {
            let i = cells[n] % columns, j = cells[n] / columns
            let f = (m.time-from)/(to-from), h = height(at: m.time)
            // A box at the edge of a crossing may hang to one side of its head.
            // Away from the ends the body stands under the helmet.
            let hang = a.dx+(b.dx-a.dx)*f, settled = min(1, min(m.time-from, to-m.time)/0.35)
            let dx = hue == nil ? hang : hang + (min(0.14, max(-0.14, hang))-hang)*settled
            let x = m.pixels.origin.x + Double(m.x+(i-rx)*step)*m.pixels.scale - dx*h
            let y = m.pixels.origin.y + Double(m.y+(j-ry)*step)*m.pixels.scale - (a.dy+(b.dy-a.dy)*f)*h
            let wide = Double(left[left.count-1].rect.width)*(1-f) + Double(right[0].rect.width)*f
            places.append(Place(time: m.time, rect: CGRect(x: x/aspect-wide/2, y: y, width: wide, height: h), cost: Double(m.cost[cells[n]])))
        }
        return accepted(places)
    }

    /// Keep what was seen, and short hidden moments between two sure frames.
    /// Leaving the picture is not an occlusion.
    private func accepted(_ all: [Place]) -> [Place] {
        let longest = hue == nil ? 0.4 : 0.55
        func inside(_ p: Place) -> Bool { p.rect.midX > 0.004 && p.rect.midX < 0.996 && p.rect.minY > -0.01 && p.rect.minY+0.5*p.rect.height < 1 && p.rect.maxY < 1.16 }
        let sure = all.map { $0.cost <= limit && inside($0) }
        if turned {
            guard all.allSatisfy({ $0.cost <= 16 && inside($0) }), all.reduce(0, { $0+$1.cost }) <= 12*Double(all.count) else { return [] }
        }
        guard sure.filter({ $0 }).count*100 >= all.count*(hue == nil ? 60 : 45) else { return [] }
        var kept: [Place] = []
        for i in all.indices {
            if sure[i] { kept.append(all[i]); continue }
            guard inside(all[i]) else { continue }
            let a = (0..<i).last { sure[$0] }.map { all[$0].time } ?? from
            let b = ((i+1)..<all.count).first { sure[$0] }.map { all[$0].time } ?? to
            if b-a <= longest { kept.append(all[i]) }
        }
        return kept
    }
}

extension ShiftDetector {
    /// Raise to look once more at the covered passages of saved clips.
    static let coveredVersion = 1

    /// Frames at given times, in order, a few at a time.
    static func frames(of movie: AVAsset, at times: [Double], resolution: Int,
                       consume: (CGImage, Double) throws -> Void) async throws {
        let reader = AVAssetImageGenerator(asset: movie)
        reader.appliesPreferredTrackTransform = true
        reader.maximumSize = CGSize(width: resolution, height: resolution)
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        defer { reader.cancelAllCGImageGeneration() }
        for base in stride(from: 0, to: times.count, by: 6) {
            try Task.checkCancellation()
            let batch = Array(times[base..<min(times.count, base+6)])
            var found: [(Double, CGImage)] = []
            for await element in reader.images(for: batch.map(frameTime)) {
                // Report the requested time: it is the key of a sighting.
                if case let .success(requested, image, _) = element,
                   let time = batch.min(by: { abs($0-requested.seconds) < abs($1-requested.seconds) }) { found.append((time, image)) }
            }
            for (time, image) in found.sorted(by: { $0.0 < $1.0 }) {
                try autoreleasepool { try consume(image, time) }
            }
        }
    }

    /// Passages without a dependable position between two dependable runs. A
    /// handful of boxes in the middle of a crossing often sits between both
    /// players, and a box that changes size at once has jumped to somebody else.
    static func hiddenPassages(_ boxes: [PlayerBox], longest: Double = 8) -> [(left: [PlayerBox], right: [PlayerBox])] {
        func jumped(_ a: PlayerBox, _ b: PlayerBox) -> Bool {
            let h = max(a.rect.height, b.rect.height)
            return h > 1.3*min(a.rect.height, b.rect.height) &&
                hypot((a.rect.midX-b.rect.midX)*16/9, a.rect.midY-b.rect.midY) > 0.8*h
        }
        var runs: [(boxes: [PlayerBox], jump: Bool)] = []
        for box in boxes.sorted(by: { $0.time < $1.time }) where box.confidence >= 0.55 && !box.unresolvedClick {
            if let last = runs.last?.boxes.last, box.time-last.time <= 0.2, (last.upperBodyOnly == true) == (box.upperBodyOnly == true) {
                if jumped(last, box) { runs.append(([box], true)) } else { runs[runs.count-1].boxes.append(box) }
            } else { runs.append(([box], false)) }
        }
        let solid = runs.indices.filter { i in
            let run = runs[i].boxes, length = run[run.count-1].time-run[0].time
            guard run[0].upperBodyOnly != true else { return false }
            if run.contains(where: { $0.selected == true || $0.numberSeen }) { return true }
            let excursion = runs[i].jump && i+1 < runs.count && runs[i+1].jump
            return length >= (excursion ? 1.2 : 0.45)
        }.map { runs[$0].boxes }
        var passages = zip(solid, solid.dropFirst()).compactMap { a, b -> (left: [PlayerBox], right: [PlayerBox])? in
            let gap = b[0].time - a[a.count-1].time
            return gap > 0.2 && gap <= longest ? (Array(a.suffix(4)), Array(b.prefix(4))) : nil
        }
        // One missing position is enough to make the ring blink.
        for run in solid {
            for i in run.indices.dropFirst() where run[i].time-run[i-1].time > 0.145 {
                passages.append((Array(run[..<i].suffix(4)), Array(run[i...].prefix(4))))
            }
        }
        return passages.sorted { $0.right[0].time < $1.right[0].time }
    }

    /// Continue our player through every passage behind somebody else.
    /// The result replaces the boxes inside a passage only where a path was found.
    static func followCovered(in movie: AVAsset, boxes: [PlayerBox], profile: SkaterKitProfile,
                              progress: @escaping ProgressHandler = { _ in }) async throws -> [PlayerBox] {
        let passages = hiddenPassages(boxes)
        guard !passages.isEmpty else { return boxes }
        var result = boxes
        for (n, passage) in passages.enumerated() {
            try Task.checkCancellation()
            let found = try await covered(in: movie, left: passage.left, right: passage.right, hue: profile.helmetColour)
            progress(Double(n+1)/Double(passages.count))
            guard !found.isEmpty, let from = passage.left.last?.time, let to = passage.right.first?.time else { continue }
            result.removeAll { $0.time > from+0.001 && $0.time < to-0.001 && $0.selected != true && !$0.numberSeen }
            let fixed = result.filter { $0.time > from+0.001 && $0.time < to-0.001 }.map(\.time)
            result += found.filter { p in !fixed.contains { abs($0-p.time) < 0.05 } }
            result.sort { $0.time < $1.time }
            for i in result.indices.dropFirst() where result[i].time > from && result[i].time <= to+0.001 {
                result[i].breakBefore = result[i].time-result[i-1].time > 0.145 ? true : nil
            }
        }
        return result
    }

    static func covered(in movie: AVAsset, left: [PlayerBox], right: [PlayerBox], hue: Int?) async throws -> [PlayerBox] {
        guard let a = left.last, let b = right.first else { return [] }
        let count = max(1, Int(((b.time-a.time)*12).rounded()))
        let inner = (1..<max(2,count)).map { a.time + (b.time-a.time)*Double($0)/Double(count) }.filter { $0 < b.time-0.02 }
        let times = (left.map(\.time) + inner + right.map(\.time)).sorted()
        var camera = CameraPath(), aspect = 16.0/9
        try await frames(of: movie, at: times, resolution: 640) { image, time in
            aspect = Double(image.width)/Double(image.height)
            camera.add(image, at: time)
        }
        guard let search = CoveredSearch(left: left.map { .init(time: $0.time, rect: $0.rect) },
                                         right: right.map { .init(time: $0.time, rect: $0.rect) },
                                         hue: hue, camera: camera, aspect: aspect) else { return [] }
        try await frames(of: movie, at: times, resolution: 1920) { search.add($0, at: $1) }
        // Less certain than a whole body, but above the display threshold.
        return search.solve().map { PlayerBox(time: $0.time, rect: $0.rect, confidence: 0.6) }
    }
}
