import CoreGraphics
import Foundation

/// Where the camera stands and the size of this rink, in metres. A match is
/// normally filmed from one tripod, so every frame of it shares these values.
/// x runs along the rink from the centre line, y from the far boards towards
/// the camera and z upwards. The blue lines set the scale.
struct RinkRig: Codable, Equatable, Sendable {
    var x, y, z: Double
    /// Radial lens distortion.
    var lens: Double
    var length, width: Double
    static let blue = 30 - 22.86
    static let corner = 8.5
    static let goalLine = 4.0, circle = 4.5, spotY = 7.0

    fileprivate var values: [Double] { [x, y, z, lens, length, width] }
    fileprivate init(_ v: [Double]) { x = v[0]; y = v[1]; z = v[2]; lens = v[3]; length = v[4]; width = v[5] }
    init(x: Double, y: Double, z: Double, lens: Double = 0, length: Double = 60, width: Double = 28) {
        self.x = x; self.y = y; self.z = z; self.lens = lens; self.length = length; self.width = width
    }
}

/// How the camera is turned in one frame. Focal length is in picture widths.
struct RinkPose: Codable, Equatable, Sendable {
    var pan, tilt, roll, focal: Double
    fileprivate var values: [Double] { [pan, tilt, roll, focal] }
    fileprivate init(_ v: [Double]) { pan = v[0]; tilt = v[1]; roll = v[2]; focal = v[3] }
    init(pan: Double, tilt: Double, roll: Double = 0, focal: Double) {
        self.pan = pan; self.tilt = tilt; self.roll = roll; self.focal = focal
    }
    func mixed(_ b: RinkPose, _ f: Double) -> RinkPose {
        RinkPose(zip(values, b.values).map { $0 + ($1 - $0) * f })
    }
    func near(_ b: RinkPose) -> Bool {
        abs(pan - b.pan) < 0.40 && abs(tilt - b.tilt) < 0.12 && abs(focal / b.focal - 1) < 0.45
    }
}

/// A calibrated view: the exact perspective between the picture and the ice.
struct RinkSight: Codable, Equatable, Sendable {
    let rig: RinkRig
    let pose: RinkPose
    /// Picture height divided by its width.
    let shape: Double

    /// Metres on the ice, or nil above the horizon.
    func metres(_ p: CGPoint) -> SIMD2<Double>? {
        let hit = RinkOptics(rig, pose).ground(Double(p.x) - 0.5, (Double(p.y) - 0.5) * shape)
        return hit.x.isFinite && abs(hit.x) < 80 && abs(hit.y) < 80 ? hit : nil
    }
    func picture(_ m: SIMD2<Double>) -> CGPoint? {
        guard let n = RinkOptics(rig, pose).picture(m) else { return nil }
        return CGPoint(x: n.x + 0.5, y: n.y / shape + 0.5)
    }

    /// Board coordinates keep the blue lines where the diagram draws them and
    /// stretch each end zone and the width to this rink's own size.
    static func board(_ m: SIMD2<Double>, rig: RinkRig) -> CGPoint {
        let side = abs(m.x), b = RinkRig.blue
        let x = side <= b ? side : b + (side - b) * (30 - b) / (rig.length / 2 - b)
        return CGPoint(x: 0.5 + (m.x < 0 ? -x : x) / 60, y: m.y / rig.width)
    }
    static func metres(board p: CGPoint, rig: RinkRig) -> SIMD2<Double> {
        let d = (Double(p.x) - 0.5) * 60, side = abs(d), b = RinkRig.blue
        let x = side <= b ? side : b + (side - b) * (rig.length / 2 - b) / (30 - b)
        return SIMD2(d < 0 ? -x : x, Double(p.y) * rig.width)
    }
    func project(_ p: CGPoint) -> CGPoint? { metres(p).map { Self.board($0, rig: rig) } }
    func image(_ p: CGPoint) -> CGPoint? { picture(Self.metres(board: p, rig: rig)) }
}

private struct RinkOptics {
    let g: RinkRig, f: Double
    let sp, cp, st, ct, sr, cr: Double
    init(_ rig: RinkRig, _ pose: RinkPose) {
        g = rig; f = pose.focal
        sp = sin(pose.pan); cp = cos(pose.pan)
        st = sin(pose.tilt); ct = cos(pose.tilt)
        sr = sin(pose.roll); cr = cos(pose.roll)
    }
    func ground(_ u: Double, _ v: Double) -> SIMD2<Double> {
        let q = 1 + g.lens * (u*u + v*v), x = u*q, y = v*q
        let a = (cr*x + sr*y) / f, b = (-sr*x + cr*y) / f
        let dz = -st - b*ct
        let t = dz < -1e-4 ? -g.z / dz : 1e4
        return SIMD2(g.x + t * (sp*ct + a*cp - b*sp*st), g.y + t * (-cp*ct + a*sp + b*cp*st))
    }
    func picture(_ m: SIMD2<Double>) -> SIMD2<Double>? {
        let dx = m.x - g.x, dy = m.y - g.y, dz = -g.z
        let depth = dx*sp*ct - dy*cp*ct - dz*st
        guard depth > 0.4 else { return nil }
        let a = f * (dx*cp + dy*sp) / depth, b = -f * (dx*sp*st - dy*cp*st + dz*ct) / depth
        let x = cr*a - sr*b, y = sr*a + cr*b
        // The lens model only holds near the picture. Reject points far outside.
        guard hypot(x, y) < 1.6 else { return nil }
        var u = x, v = y
        for _ in 0..<8 {
            let q = 1 + g.lens * (u*u + v*v)
            guard q > 0.35 else { return nil }
            u = x / q; v = y / q
        }
        return SIMD2(u, v)
    }
}

/// Painted marks and the foot of the far boards in one frame, in picture
/// widths from the centre.
struct RinkMarks: Sendable {
    var plate: [SIMD2<Double>] = []
    var blue: [SIMD2<Double>] = []
    var red: [SIMD2<Double>] = []
    /// Thin or worn red paint: face-off circles and spots, goal lines.
    var faint: [SIMD2<Double>] = []
    /// The foot of a goal frame.
    var goal: SIMD2<Double>? = nil
    var shape = 9.0 / 16

    init() {}

    /// Compare each stripe with the ice on both sides, down the columns as well
    /// as along the rows. A blue line seen from the bench is nearly horizontal
    /// and far wider along a row than any row-only window.
    init(width w: Int, height h: Int, rgba: [UInt8]) {
        guard w >= 320, h >= 160, rgba.count >= w*h*4 else { return }
        shape = Double(h) / Double(w)
        let n = w*h
        var green = [Int16](repeating: 0, count: n), hue = green
        var ice = [Bool](repeating: false, count: n), yellow = ice
        for i in 0..<n {
            let r = Int(rgba[4*i]), g = Int(rgba[4*i+1]), b = Int(rgba[4*i+2])
            green[i] = Int16(g); hue[i] = Int16(b - r)
            ice[i] = g > 85 && abs(r-b) < 34 && abs(g-b) < 34
            yellow[i] = r > 82 && g > 60 && r-b > 30 && g-b > 17 && r-g < 66 && g-r < 12
        }
        let unit = Double(w) / 960
        func px(_ v: Double) -> Int { max(1, Int((v*unit).rounded())) }
        func point(_ x: Double, _ y: Double) -> SIMD2<Double> {
            SIMD2((x - Double(w)/2) / Double(w), (y - Double(h)/2) / Double(w))
        }
        var edge: [(x: Int, y: Int)] = []
        for x in stride(from: 0, to: w, by: px(6)) {
            var run = 0
            for y in (h/5)..<(h*4/5) {
                let i = y*w + x
                if yellow[i] { run += 1; continue }
                if run >= 2, run < h/22, y + px(8) < h, ice[i + px(3)*w], ice[i + px(8)*w] { edge.append((x, y)) }
                run = 0
            }
        }
        // Keep the dense band. Stray warm pixels on the ice have no neighbours.
        let reach = px(40), slack = px(8)
        let band = edge.filter { p in
            edge.reduce(0) { $0 + (abs($1.x-p.x) < reach && abs($1.y-p.y) < slack ? 1 : 0) } >= 5
        }
        guard band.count >= 20 else { return }
        var floor = [Int: [Int]]()
        for p in band { floor[p.x, default: []].append(p.y) }
        let columns = floor.map { (x: $0.key, y: $0.value.sorted()[$0.value.count/2]) }.sorted { $0.x < $1.x }
        var limit = [Int](repeating: 0, count: w)
        var k = 0
        for x in 0..<w {
            while k + 1 < columns.count && columns[k+1].x <= x { k += 1 }
            let a = columns[k], b = columns[min(k+1, columns.count-1)]
            limit[x] = (b.x > a.x && x >= a.x ? a.y + (b.y-a.y)*(x-a.x)/(b.x-a.x) : a.y) + px(6)
        }
        plate = band.map { point(Double($0.x), Double($0.y) - 0.5) }

        var seenBlue = Set<Int>(), seenRed = Set<Int>()
        func scan(_ d: Int, down: Bool) {
            let step = down ? w : 1, lines = down ? w : h, length = down ? h : w, off = d*step
            for line in stride(from: 0, to: lines, by: px(6)) {
                var kind = 0, first = 0
                for s in d..<(length-d) {
                    let i = down ? s*w + line : line*w + s
                    var now = 0
                    if (down ? s > limit[line] : line > limit[s]), ice[i-off], ice[i+off] {
                        let a = green[i-off], b = green[i+off], g = green[i], low = min(a, b)
                        if low >= 90, low - g >= 6, g >= 36, abs(a-b) < 26 {
                            if hue[i] - max(hue[i-off], hue[i+off]) >= 4 { now = 1 }
                            else if min(hue[i-off], hue[i+off]) - hue[i] >= 7 { now = -1 }
                        }
                    }
                    guard now != kind else { continue }
                    if kind != 0, s-first >= 2, s-first <= 2*d {
                        let mid = Double(first+s-1)/2
                        let p = down ? (Double(line), mid) : (mid, Double(line))
                        let key = Int(p.1)/px(3)*10_000 + Int(p.0)/px(3)
                        if kind > 0 { if seenBlue.insert(key).inserted { blue.append(point(p.0, p.1)) } }
                        else if seenRed.insert(key).inserted { red.append(point(p.0, p.1)) }
                    }
                    kind = now
                    first = s
                }
            }
        }
        for d in [10.0, 18] { scan(px(d), down: true) }
        for d in [16.0, 34] { scan(px(d), down: false) }
        faint = Self.thinRed(rgba, w: w, h: h, ice: ice, limit: limit, unit: unit).map { point($0.x, $0.y) }
    }

    /// Circles wear down to a tint of a few levels, far below the contrast of
    /// a line. Compare redness with the mean of the clean ice around it, and
    /// keep narrow ridges that have plain ice on both sides.
    private static func thinRed(_ rgba: [UInt8], w: Int, h: Int, ice: [Bool], limit: [Int], unit: Double) -> [SIMD2<Double>] {
        let n = w*h
        func blur(_ a: [Float], _ r: Int) -> [Float] {
            var t = [Float](repeating: 0, count: n), out = t
            let k = 1/Float(2*r+1)
            a.withUnsafeBufferPointer { a in t.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    var sum: Float = 0
                    for x in -r...r { sum += a[y*w+min(w-1,max(0,x))] }
                    for x in 0..<w {
                        t[y*w+x] = sum*k
                        sum += a[y*w+min(w-1,x+r+1)] - a[y*w+max(0,x-r)]
                    }
                }
            } }
            t.withUnsafeBufferPointer { t in out.withUnsafeMutableBufferPointer { out in
                var sum = [Float](repeating: 0, count: w)
                for y in -r...r { let row = min(h-1,max(0,y))*w; for x in 0..<w { sum[x] += t[row+x] } }
                for y in 0..<h {
                    let next = min(h-1,y+r+1)*w, old = max(0,y-r)*w
                    for x in 0..<w { out[y*w+x] = sum[x]*k; sum[x] += t[next+x] - t[old+x] }
                }
            } }
            return out
        }
        func px(_ v: Double) -> Int { max(1, Int((v*unit).rounded())) }
        var mask = [Float](repeating: 0, count: n), tint = mask, weighted = mask
        for y in 0..<h { for x in 0..<w {
            let i = y*w+x
            tint[i] = Float(rgba[4*i]) - (Float(rgba[4*i+1]) + Float(rgba[4*i+2]))/2
            if ice[i] && y > limit[x] { mask[i] = 1; weighted[i] = tint[i] }
        } }
        let near = blur(mask, px(2)), wide = blur(mask, px(14)), mean = blur(weighted, px(14)), smooth = blur(blur(tint, 1), 1)
        var ridge = mask
        for i in 0..<n { ridge[i] = near[i] > 0.97 ? smooth[i] - mean[i]/max(wide[i],1e-3) : 0 }
        var out: [SIMD2<Double>] = []
        let side = px(9)
        for down in [true, false] {
            let step = down ? w : 1, length = down ? h : w
            for line in stride(from: 0, to: down ? w : h, by: px(4)) {
                for s in side..<(length-side) {
                    let i = down ? s*w+line : line*w+s, v = ridge[i]
                    guard v > 1.6, v >= ridge[i-step], v > ridge[i+step] else { continue }
                    let a = i-side*step, b = i+side*step
                    guard ridge[a] < v*0.45, ridge[b] < v*0.45, near[a] > 0.97, near[b] > 0.97 else { continue }
                    out.append(down ? SIMD2(Double(line),Double(s)) : SIMD2(Double(s),Double(line)))
                }
            }
        }
        return out
    }
}

/// Fit the perspective to the marks. Distances are measured in the picture
/// (thousandths of its width), so a mark far away counts as much as a near one.
enum RinkSolver {
    private enum Kind { case plate, blue, red, faint, goal }
    private static let cap = 6.0, gridUnit = 960.0

    private static func distance(_ kind: Kind, _ p: SIMD2<Double>, _ g: RinkRig) -> Double {
        switch kind {
        case .blue: return abs(p.x) - RinkRig.blue
        case .red: return p.x
        case .goal:
            // The nets stand on the goal lines, 4 m from the end boards.
            return hypot(abs(p.x) - (g.length/2 - RinkRig.goalLine), p.y - g.width/2)
        case .faint:
            // Five circles, their spots and the two goal lines.
            let x = abs(p.x), y = p.y - g.width/2
            let centre = abs(hypot(x, y) - RinkRig.circle)
            let end = hypot(x - (g.length/2 - RinkRig.goalLine - 6), abs(y) - RinkRig.spotY)
            let line = abs(x - (g.length/2 - RinkRig.goalLine))
            return min(centre, abs(end - RinkRig.circle), max(0, end - 0.25), line)
        case .plate:
            let hy = g.width/2, r = RinkRig.corner
            let qx = abs(p.x) - (g.length/2 - r), qy = abs(p.y-hy) - (hy - r)
            return hypot(max(qx,0), max(qy,0)) + min(max(qx,qy),0) - r
        }
    }

    private static func residual(_ kind: Kind, _ n: SIMD2<Double>, _ o: RinkOptics) -> Double {
        let e = 1e-4
        let d = distance(kind, o.ground(n.x, n.y), o.g)
        let du = (distance(kind, o.ground(n.x+e, n.y), o.g) - d) / e
        let dv = (distance(kind, o.ground(n.x, n.y+e), o.g) - d) / e
        let e2 = d / max(hypot(du,dv),1e-3) * gridUnit
        // The lowest point of a net seen at an angle is one post, not its middle.
        return kind == .goal ? min(60, e2/4) : min(60, max(-60, e2))
    }

    private struct Sample { let kind: Kind; let p: SIMD2<Double>; let weight: Double }
    private static func samples(_ m: RinkMarks) -> [Sample] {
        // Thin dense marks: 220 per kind fix four numbers with plenty to spare.
        func pick(_ list: [SIMD2<Double>], _ kind: Kind, _ w: Double) -> [Sample] {
            let n = max(1, (list.count + 219) / 220)
            return stride(from: 0, to: list.count, by: n).map { Sample(kind: kind, p: list[$0], weight: w*Double(n)) }
        }
        return pick(m.plate, .plate, 1) + pick(m.blue, .blue, 1.2) + pick(m.red, .red, 0.6) + pick(m.faint, .faint, 0.8)
            + (m.goal.map { [Sample(kind: .goal, p: $0, weight: 30)] } ?? [])
    }

    private static func cost(_ s: [Sample], _ g: RinkRig, _ v: RinkPose) -> Double {
        let o = RinkOptics(g, v)
        return s.reduce(0) { sum, item in
            let e = residual(item.kind, item.p, o)
            return sum + item.weight * min(e*e, cap*cap) / (cap*cap)
        }
    }

    private static func bounded(_ v: [Double]) -> RinkPose {
        RinkPose([v[0], min(0.8,max(-0.1,v[1])), min(0.2,max(-0.2,v[2])), min(3,max(0.35,v[3]))])
    }

    private static func fit(_ s: [Sample], _ g: RinkRig, _ start: RinkPose, rounds: Int = 12,
                            scale: Double = 20, prior: RinkPose? = nil) -> RinkPose {
        var v = start, width = scale
        for _ in 0..<rounds {
            width = max(2, width*0.75)
            var a = [[Double]](repeating: [Double](repeating: 0, count: 4), count: 4), b = [Double](repeating: 0, count: 4)
            let base = RinkOptics(g, v)
            let shifted = (0..<4).map { j -> RinkOptics in
                var q = v.values; q[j] += 1e-4
                return RinkOptics(g, RinkPose(q))
            }
            for item in s {
                let r = residual(item.kind, item.p, base)
                let w = item.weight / pow(1 + r*r/(width*width), 2)
                guard w > 1e-3 else { continue }
                let j = shifted.map { (residual(item.kind, item.p, $0) - r) / 1e-4 }
                for x in 0..<4 { b[x] += w*j[x]*r; for y in 0..<4 { a[x][y] += w*j[x]*j[y] } }
            }
            a[2][2] += 1e4; b[2] += 1e4*v.roll
            if let prior {
                // Between frames the head turns; it hardly tips, and it zooms slowly.
                for (j, sigma) in [0.10, 0.012, 0.012, 0.05].enumerated() {
                    let w = 9 / (sigma*sigma)
                    a[j][j] += w; b[j] += w * (v.values[j] - prior.values[j])
                }
            }
            for j in 0..<4 { a[j][j] += a[j][j]*1e-3 + 1e-6 }
            guard let d = solve(a, b.map { -$0 }) else { break }
            v = bounded(zip(v.values, d).map { $0 + min(0.2, max(-0.2, $1)) })
            if d.allSatisfy({ abs($0) < 1e-6 }) { break }
        }
        return v
    }

    private static func solve(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        let n = rhs.count
        var m = zip(matrix, rhs).map { $0 + [$1] }
        for i in 0..<n {
            guard let best = (i..<n).max(by: { abs(m[$0][i]) < abs(m[$1][i]) }), abs(m[best][i]) > 1e-12 else { return nil }
            m.swapAt(i, best)
            for k in 0..<n where k != i {
                let f = m[k][i]/m[i][i]
                if f != 0 { for j in i...n { m[k][j] -= f*m[i][j] } }
            }
        }
        let x = (0..<n).map { m[$0][n]/m[$0][$0] }
        return x.allSatisfy(\.isFinite) ? x : nil
    }

    private static func search(_ s: [Sample], _ g: RinkRig, keep: Int = 10) -> (cost: Double, pose: RinkPose) {
        var list: [(Double, RinkPose)] = []
        for degrees in stride(from: -72.0, through: 72, by: 12) {
            for focal in [0.55, 0.8, 1.15] { for tilt in [0.08, 0.2, 0.34] {
                let v = RinkPose(pan: degrees * .pi/180, tilt: tilt, focal: focal)
                list.append((cost(s, g, v), v))
            } }
        }
        list.sort { $0.0 < $1.0 }
        var best = (cost: Double.infinity, pose: list[0].1)
        for (_, v) in list.prefix(keep) {
            let p = fit(s, g, v), c = cost(s, g, p)
            if c < best.cost { best = (c, p) }
        }
        return best
    }

    /// Refine the camera position together with every frame's direction.
    private static func joint(_ sets: [[Sample]], _ g0: RinkRig, _ v0: [RinkPose], rounds: Int = 15,
                              scale: Double = 8) -> (RinkRig, [RinkPose]) {
        var G = g0.values, V = v0
        let mean = [0, 32, 4, 0, 60, 28.0], sigma = [20, 8, 4, 0.15, 1.2, 2.0]
        for i in 0..<rounds {
            let width = max(2, scale*pow(scale > 8 ? 0.85 : 0.7, Double(i)))
            var H = [[Double]](repeating: [Double](repeating: 0, count: 6), count: 6), B = [Double](repeating: 0, count: 6)
            var local: [(inv: [[Double]], cross: [[Double]], b: [Double])] = []
            let g = RinkRig(G)
            let rigs = (0..<6).map { j -> (RinkRig, Double) in
                let h = j == 3 ? 1e-4 : 1e-3
                var q = G; q[j] += h
                return (RinkRig(q), h)
            }
            for (s, v) in zip(sets, V) {
                let base = RinkOptics(g, v)
                let turn = (0..<4).map { j -> RinkOptics in var q = v.values; q[j] += 1e-4; return RinkOptics(g, RinkPose(q)) }
                let move = rigs.map { (RinkOptics($0.0, v), $0.1) }
                var A = [[Double]](repeating: [Double](repeating: 0, count: 10), count: 10), b = [Double](repeating: 0, count: 10)
                for item in s {
                    let r = residual(item.kind, item.p, base)
                    let w = item.weight / pow(1 + r*r/(width*width), 2)
                    guard w > 1e-3 else { continue }
                    let J = move.map { (residual(item.kind, item.p, $0.0) - r)/$0.1 } + turn.map { (residual(item.kind, item.p, $0) - r)/1e-4 }
                    for x in 0..<10 { b[x] += w*J[x]*r; for y in x..<10 { A[x][y] += w*J[x]*J[y] } }
                }
                for x in 0..<10 { for y in 0..<x { A[x][y] = A[y][x] } }
                A[8][8] += 1e4; b[8] += 1e4*v.roll
                for x in 6..<10 { A[x][x] += A[x][x]*1e-3 + 1e-6 }
                let own = (6..<10).map { x in Array(A[x][6..<10]) }
                let columns = (0..<4).map { k in solve(own, (0..<4).map { $0 == k ? 1 : 0 }) ?? [0,0,0,0] }
                let cross = (0..<6).map { x in Array(A[x][6..<10]) }, bv = Array(b[6..<10])
                for x in 0..<6 {
                    let row = (0..<4).map { k in (0..<4).reduce(0.0) { $0 + cross[x][$1]*columns[k][$1] } }
                    B[x] += b[x] - zip(row, bv).reduce(0) { $0 + $1.0*$1.1 }
                    for y in 0..<6 { H[x][y] += A[x][y] - zip(row, cross[y]).reduce(0) { $0 + $1.0*$1.1 } }
                }
                local.append((columns, cross, bv))
            }
            for x in 0..<6 {
                let w = 5/(sigma[x]*sigma[x])
                H[x][x] += w; B[x] += w*(G[x]-mean[x]); H[x][x] += H[x][x]*1e-3
            }
            guard let raw = solve(H, B.map { -$0 }) else { break }
            let d = raw.map { min(1.5, max(-1.5, $0)) }
            for x in 0..<6 { G[x] += d[x] }
            G[2] = min(18, max(1.2, G[2])); G[3] = min(0.6, max(-0.3, G[3]))
            G[4] = min(63, max(55, G[4])); G[5] = min(31, max(24, G[5]))
            for (i, item) in local.enumerated() {
                let rhs = (0..<4).map { k in item.b[k] + (0..<6).reduce(0.0) { $0 + item.cross[$1][k]*d[$1] } }
                let step = (0..<4).map { k in -(0..<4).reduce(0.0) { $0 + item.inv[$1][k]*rhs[$1] } }
                V[i] = bounded(zip(V[i].values, step).map { $0 + min(0.1, max(-0.1, $1)) })
            }
        }
        return (RinkRig(G), V)
    }

    /// Turn a camera at `g` so that a net it can see lands where it was found.
    private static func aimed(_ g: RinkRig, at n: SIMD2<Double>, left: Bool, focal: Double) -> RinkPose? {
        let net = SIMD2((left ? -1 : 1) * (g.length/2 - RinkRig.goalLine), g.width/2)
        let dx = net.x - g.x, dy = net.y - g.y
        guard dy < -1 else { return nil }
        var v = RinkPose(pan: atan2(dx, -dy) - atan(n.x/focal), tilt: atan2(g.z, hypot(dx, dy)) - atan(n.y/focal), focal: focal)
        for _ in 0..<12 {
            guard let q = RinkOptics(g, v).picture(net) else { return nil }
            v.pan += (q.x - n.x)/focal
            v.tilt += (q.y - n.y)/focal
        }
        guard v.tilt > -0.1, v.tilt < 0.8, let q = RinkOptics(g, v).picture(net), hypot(q.x-n.x, q.y-n.y) < 0.01 else { return nil }
        return v
    }

    /// Footage of one end: a net, one blue line and a face-off circle. Their
    /// distances are fixed by the rules, so a single frame already limits where
    /// the camera can stand. Start from the net, refine that frame with every
    /// other mark, then carry the position to the rest of the clip.
    private static func fromNet(_ marks: [RinkMarks], _ sets: [[Sample]]) -> [(RinkRig, [RinkPose])] {
        guard let key = marks.indices.filter({ marks[$0].goal != nil && (marks[$0].blue.count >= 25 || marks[$0].faint.count >= 40) })
            .max(by: { marks[$0].faint.count + marks[$0].blue.count < marks[$1].faint.count + marks[$1].blue.count }),
              let net = marks[key].goal else { return [] }
        var starts: [(cost: Double, rig: RinkRig, pose: RinkPose)] = []
        for x in stride(from: -28.0, through: 28, by: 7) { for y in [28.0, 33, 40] { for z in [2.5, 4.5, 7, 11] {
            let g = RinkRig(x: x, y: y, z: z)
            for left in [true, false] { for focal in [0.55, 0.72, 0.95, 1.3] {
                if let v = aimed(g, at: net, left: left, focal: focal) { starts.append((cost(sets[key], g, v), g, v)) }
            } }
        } } }
        starts.sort { $0.cost < $1.cost }
        let tried = Array(starts.prefix(64))
        var single = [(cost: Double, rig: RinkRig, pose: RinkPose)?](repeating: nil, count: tried.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: tried.count) { i in
            let (g, v) = joint([sets[key]], tried[i].rig, [tried[i].pose], rounds: 28, scale: 30)
            let value = (cost(sets[key], g, v[0]), g, v[0])
            lock.lock(); single[i] = value; lock.unlock()
        }
        var kept: [(cost: Double, rig: RinkRig, pose: RinkPose)] = []
        for one in single.compactMap({ $0 }).sorted(by: { $0.cost < $1.cost }) where kept.count < 8 {
            if !kept.contains(where: { hypot($0.rig.x-one.rig.x, $0.rig.y-one.rig.y) < 1.5 }) { kept.append(one) }
        }
        return kept.map { one in
            var poses = [RinkPose](repeating: one.pose, count: sets.count)
            let left = RinkSight(rig: one.rig, pose: one.pose, shape: 1).metres(CGPoint(x: net.x+0.5, y: net.y+0.5)).map { $0.x < 0 } ?? true
            func carry(_ order: [Int]) {
                var last = one.pose
                for i in order {
                    var options = [fit(sets[i], one.rig, last, rounds: 14, scale: 40)]
                    if let n = marks[i].goal, let v = aimed(one.rig, at: n, left: left, focal: last.focal) {
                        options.append(fit(sets[i], one.rig, v, rounds: 14, scale: 20))
                    }
                    last = options.min { cost(sets[i], one.rig, $0) < cost(sets[i], one.rig, $1) }!
                    poses[i] = last
                }
            }
            carry(Array(sets.indices.dropFirst(key+1)))
            carry(sets.indices.prefix(key).reversed())
            return joint(sets, one.rig, poses, scale: 10)
        }
    }

    /// Require the predicted paint to be there. A good fit of the marks alone
    /// could still place a blue line where the picture shows bare ice.
    static func verified(_ m: RinkMarks, _ g: RinkRig, _ v: RinkPose, relaxed: Bool = false) -> Bool {
        let o = RinkOptics(g, v)
        guard m.plate.count >= 25 else { return false }
        let close = m.plate.filter { abs(residual(.plate, $0, o)) < 4 }.count
        guard close * 100 >= m.plate.count * 55 else { return false }
        let half = m.shape/2
        func support(_ x: Double, _ marks: [SIMD2<Double>]) -> (Int, Int) {
            var seen = 0, hit = 0
            for i in 1..<40 {
                guard let p = o.picture(SIMD2(x, g.width*Double(i)/40)), abs(p.x) < 0.48, p.y < half-0.02, p.y > -half else { continue }
                seen += 1
                if marks.contains(where: { hypot($0.x-p.x, $0.y-p.y) < 0.011 }) { hit += 1 }
            }
            return (seen, hit)
        }
        let lines = [support(-RinkRig.blue, m.blue), support(RinkRig.blue, m.blue)]
        // Each line on its own: bare ice where a whole line should be means the
        // other blue line, or the wrong end, was matched.
        if lines.contains(where: { $0.0 >= 14 && $0.1 * 100 < $0.0 * 15 }) { return false }
        let circle = (0..<32).compactMap { k -> SIMD2<Double>? in
            let a = Double(k) / 16 * .pi
            guard let p = o.picture(SIMD2(4.5*cos(a), g.width/2 + 4.5*sin(a))), abs(p.x) < 0.48, abs(p.y) < half-0.02 else { return nil }
            return p
        }
        if circle.count >= 26, !relaxed {
            let hits = circle.filter { p in m.blue.contains { hypot($0.x-p.x, $0.y-p.y) < 0.012 } || m.red.contains { hypot($0.x-p.x, $0.y-p.y) < 0.012 } }.count
            let centre = support(0, m.red)
            if hits < 4 && centre.1 < 3 { return false }
        }
        let seen = lines.reduce(0) { $0 + $1.0 }, hit = lines.reduce(0) { $0 + $1.1 }
        if seen >= 8 { return hit*100 >= seen*(relaxed ? 30 : 42) && hit >= 5 }
        if relaxed { return true }
        // No blue line in the picture. A net and a face-off circle, a fixed
        // distance apart, settle the view just as well.
        return anchored(m, g, v)
    }

    /// The net stands where it was found and an end circle is painted around it.
    static func anchored(_ m: RinkMarks, _ g: RinkRig, _ v: RinkPose) -> Bool { paint(m, g, v) > 0 }

    /// How closely the painted end circles follow where this view puts them;
    /// 0 when the net or the circles are elsewhere.
    private static func paint(_ m: RinkMarks, _ g: RinkRig, _ v: RinkPose) -> Double {
        let o = RinkOptics(g, v), half = m.shape/2
        guard let net = m.goal, residual(.goal, net, o) < 3.5 else { return 0 }
        var ring = 0, drawn = 0, close = 0.0
        for sx in [-1.0, 1] { for sy in [-1.0, 1] { for k in 0..<32 {
            let a = Double(k)/16 * .pi
            let c = SIMD2(sx*(g.length/2 - RinkRig.goalLine - 6) + RinkRig.circle*cos(a), g.width/2 + sy*RinkRig.spotY + RinkRig.circle*sin(a))
            guard let p = o.picture(c), abs(p.x) < 0.48, abs(p.y) < half-0.02 else { continue }
            ring += 1
            let off = m.faint.reduce(1.0) { min($0, hypot($1.x-p.x, $1.y-p.y)) }
            if off < 0.008 { drawn += 1; close += 1 - off/0.008 }
        } } }
        return ring >= 12 && drawn >= 8 && drawn*100 >= ring*22 ? close : 0
    }

    /// Solve a whole clip. Two blue lines and long boards settle most footage.
    /// Where they do not, as with one end filmed on a phone, the nets, circles,
    /// spots and goal lines join in. They are kept out of the first attempt:
    /// at a distance worn paint cannot be told from noise, and neither can a net.
    static func solve(_ frames: [(time: Double, marks: RinkMarks)], known: RinkRig? = nil) -> (rig: RinkRig, poses: [RinkPose?])? {
        let plain = frames.map { f in
            var m = f.marks
            m.goal = nil; m.faint = []
            return (time: f.time, marks: m)
        }
        let found = solve(plain, known: known, fixed: false)
        let clean = frames.map { f in
            var m = f.marks
            if m.faint.count > 420 { m.faint = [] }
            return (time: f.time, marks: m)
        }
        let telling = clean.filter { $0.marks.goal != nil && !$0.marks.faint.isEmpty }.count
        guard telling >= 3, telling * 2 >= frames.count else { return found }
        // Clear nets and circles: whichever answer they stand by is the right one.
        func backing(_ r: (rig: RinkRig, poses: [RinkPose?])?) -> [Double] {
            guard let r else { return [] }
            return zip(clean, r.poses).compactMap { f, v in v.map { paint(f.marks, r.rig, $0) } }.filter { $0 > 0 }
        }
        let whole = solve(clean, known: known, fixed: true)
        let best = backing(whole).reduce(0, +) >= backing(found).reduce(0, +) ? whole : found
        return backing(best).count * 5 >= telling ? best : nil
    }

    /// A rig known from another clip of the same recording is tried first.
    /// Frames that cannot be verified stay nil.
    private static func solve(_ frames: [(time: Double, marks: RinkMarks)], known: RinkRig?, fixed: Bool) -> (rig: RinkRig, poses: [RinkPose?])? {
        let usable = frames.indices.filter { 
            let m = frames[$0].marks
            return m.plate.count >= 40 && (m.blue.count >= 40 || (m.goal != nil && m.faint.count >= 40))
        }
        guard usable.count >= 3 else { return nil }
        let n = min(12, usable.count)
        let chosen = (0..<n).map { usable[$0 * (usable.count-1) / max(1,n-1)] }
        let sets = chosen.map { samples(frames[$0].marks) }

        func trial(_ g: RinkRig) -> (Double, RinkRig, [RinkPose]) {
            let first = sets.map { search($0, g) }
            let (rig, poses) = joint(sets, g, first.map(\.pose))
            return (zip(sets, poses).reduce(0) { $0 + cost($1.0, rig, $1.1) }, rig, poses)
        }
        func agreement(_ g: RinkRig, _ poses: [RinkPose]) -> Int {
            zip(chosen, poses).filter { verified(frames[$0].marks, g, $1) }.count
        }
        var rig: RinkRig?
        var settled: [Int: RinkPose] = [:]
        if let known {
            let poses = sets.map { search($0, known).pose }
            if agreement(known, poses)*10 >= n*6 { rig = known }
        }
        if rig == nil {
            var starts: [RinkRig] = []
            for x in [-24.0, -10, 0, 10, 24] { for y in [29.0, 37] { for z in [3.0, 7] { starts.append(RinkRig(x: x, y: y, z: z)) } } }
            var results = [(Double, RinkRig, [RinkPose])?](repeating: nil, count: starts.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: starts.count) { i in
                let value = trial(starts[i])
                lock.lock(); results[i] = value; lock.unlock()
            }
            if fixed { for (g, poses) in fromNet(chosen.map { frames[$0].marks }, sets) {
                results.append((zip(sets, poses).reduce(0) { $0 + cost($1.0, g, $1.1) }, g, poses))
            } }
            // Paint found where it is predicted counts before the fit error.
            func score(_ r: (Double, RinkRig, [RinkPose])) -> Double {
                let g = r.1, edge = g.width < 24.05 || g.width > 30.95 || g.length < 55.05 || g.length > 62.95 || g.y < g.width - 6
                return r.0 / Double(sets.reduce(0) { $0 + $1.count }) - (edge ? 0 : 2 * Double(agreement(g, r.2)) / Double(n))
            }
            let ranked = results.compactMap({ $0 }).sorted { score($0) < score($1) }
            guard var best = ranked.first else { return nil }
            for candidate in ranked.prefix(3) {
                let again = trial(candidate.1)
                if score(again) < score(best) { best = again }
            }
            guard score(best) < 0, agreement(best.1, best.2)*2 >= n else { return nil }
            if fixed {
                let sure = zip(chosen, best.2).filter { anchored(frames[$0].marks, best.1, $1) }.count
                guard sure*5 >= n*2 else { return nil }
                // The coarse search can miss a half-rink view; start from these.
                for (i, v) in zip(chosen, best.2) where verified(frames[i].marks, best.1, v) { settled[i] = v }
            }
            rig = best.1
        }
        guard let rig else { return nil }

        // Solve every frame, warm-started from its neighbour in both directions.
        var poses = [RinkPose?](repeating: nil, count: frames.count)
        let all = frames.map { samples($0.marks) }
        func pass(_ order: [Int]) {
            var last: (Double, RinkPose)?
            for i in order {
                if let done = poses[i] { last = (frames[i].time, done); continue }
                guard frames[i].marks.plate.count >= 25 else { continue }
                if let (t, prior) = last, abs(frames[i].time - t) <= 0.8 {
                    let v = fit(all[i], rig, prior, rounds: 14, scale: 40)
                    if verified(frames[i].marks, rig, v) { poses[i] = v; last = (frames[i].time, v); continue }
                    let held = fit(all[i], rig, prior, rounds: 14, scale: 30, prior: prior)
                    if verified(frames[i].marks, rig, held, relaxed: true) { poses[i] = held; last = (frames[i].time, held) }
                }
            }
        }
        var seeds = [RinkPose?](repeating: nil, count: frames.count)
        let anchors = stride(from: 0, to: frames.count, by: 8).filter { frames[$0].marks.blue.count >= 40 || frames[$0].marks.goal != nil }
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: anchors.count) { k in
            let i = anchors[k], v = search(all[i], rig).pose
            guard verified(frames[i].marks, rig, v) else { return }
            lock.lock(); seeds[i] = v; lock.unlock()
        }
        for (i, v) in settled { seeds[i] = v }
        poses = seeds
        pass(Array(frames.indices))
        pass(frames.indices.reversed())
        // One frame that disagrees with both neighbours is a wrong lock.
        for i in poses.indices.dropFirst().dropLast() {
            if let a = poses[i-1], let b = poses[i], let c = poses[i+1], a.near(c), frames[i+1].time - frames[i-1].time < 1.3,
               !b.near(a.mixed(c, 0.5)) { poses[i] = nil }
        }
        return poses.contains { $0 != nil } ? (rig, poses) : nil
    }
}
