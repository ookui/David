import AVFoundation
import Foundation

enum IceZone: String, Codable, Equatable, Sendable {
    case left, right, center, full, unknown
}

/// Upright video coordinates, normalized from top left. A line is measured
/// at the skater's y, not at a single fixed x across the entire frame.
struct IceBlueLine: Codable, Equatable, Sendable {
    let slope, intercept: Double
    func x(at y: Double) -> Double { slope * y + intercept }
}

struct IceZoneSample: Codable, Equatable, Sendable {
    var time: Double
    var zone: IceZone
    var goal: CGPoint? = nil
    var blue: IceBlueLine? = nil
    var confidence: Double = 1
    var boards: [Double]? = nil
    /// Background displacement since the preceding decoded sample. A missing
    /// shift means no reliable match, not a stationary camera.
    var cameraShift: CGPoint? = nil
    /// Direction of a calibrated camera; see `IceCoverage.rig`.
    var pose: RinkPose? = nil
}

struct IceSurvey: Sendable {
    var samples: [IceZoneSample] = []
    var rig: RinkRig? = nil
    var shape: Double? = nil
}

enum IceZoneDetector {
    static let interval = 0.25

    static func detect(url: URL, start: Double, end: Double) async throws -> [IceZoneSample] {
        try await survey(url: url, start: start, end: end).samples
    }

    /// Read the marks four times a second, then solve the camera for the whole
    /// clip at once. `known` is the rig of another clip of the same recording.
    static func survey(url: URL, start: Double, end: Double, known: RinkRig? = nil,
                       progress: (@Sendable (Double) -> Void)? = nil) async throws -> IceSurvey {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return IceSurvey() }
        try Task.checkCancellation()
        let asset = try await AnalysisMedia.asset(url)
        let limit = min(end, try await asset.load(.duration).seconds)
        guard limit > start else { return IceSurvey() }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 960, height: 960)
        gen.requestedTimeToleranceBefore = .zero
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        if #available(macOS 15, *) { gen.dynamicRangePolicy = .forceSDR }
        defer { gen.cancelAllCGImageGeneration() }
        var values: [IceZoneSample] = []
        var lastError: Error?
        var decoded = false
        var previous: CameraBackground?
        var marks: [RinkMarks] = []
        var requests = Array(stride(from: start, to: limit, by: interval))
        // Include the last displayable frame for motion interpolation near the end.
        let tail = limit - 0.04
        if let last = requests.last, tail - last > 0.08 { requests.append(tail) }
        let times = requests.map { CMTime(seconds: $0, preferredTimescale: 60_000) }
        var shape: Double?
        var done = 0
        for await result in gen.images(for: times) {
            try Task.checkCancellation()
            done += 1
            if done % 8 == 0 { progress?(Double(done) / Double(times.count)) }
            switch result {
            case let .success(requested, image, actual):
                let t = requested.seconds, pts = actual.seconds
                let time = pts.isFinite && abs(pts-t) < 0.06 ? pts : t
                if let last = values.last, time <= last.time { continue }
                var paint = RinkMarks()
                autoreleasepool { values.append(observation(image, time:time, previous:&previous, marks:&paint)) }
                marks.append(paint)
                shape = Double(image.height) / Double(image.width)
                decoded = true
            case let .failure(requested, error):
                previous = nil
                lastError = error
                if let last = values.last, requested.seconds <= last.time { continue }
                values.append(IceZoneSample(time:requested.seconds,zone:.unknown,confidence:0))
                marks.append(RinkMarks())
            }
        }
        try Task.checkCancellation()
        // Keep a transient download/decoder failure out of the landmark cache.
        if !decoded, let lastError { throw lastError }
        var survey = IceSurvey(samples: stabilized(values), shape: shape)
        let frames = zip(values, marks).map { (time: $0.time, marks: $1) }
        let solved = await Task.detached(priority: .userInitiated) { RinkSolver.solve(frames, known: known) }.value
        try Task.checkCancellation()
        if let solved {
            survey.rig = solved.rig
            for i in survey.samples.indices { survey.samples[i].pose = solved.poses[i] }
        }
        return survey
    }

    static func sample(_ samples: [IceZoneSample], at time: Double) -> IceZoneSample? {
        guard time.isFinite, !samples.isEmpty else { return nil }
        var lo = 0, hi = samples.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].time <= time { lo = mid + 1 } else { hi = mid }
        }
        let a = samples[max(0,lo-1)], b = samples[min(lo,samples.count-1)]
        let dt = b.time - a.time
        let nearest = time - a.time <= b.time - time ? a : b
        guard dt > 0, dt <= 1.1 else {
            return abs(nearest.time - time) <= 0.7 ? nearest : nil
        }
        let f = (time - a.time) / dt
        func mix(_ x: Double, _ y: Double) -> Double { x + (y-x)*f }
        var result = nearest
        result.time = time
        // Area votes can be missing or disagree even while both images
        // clearly show the same far edge. Do not drop the exclusion mask.
        if let x = a.boards, let y = b.boards, x.count == y.count, !x.isEmpty,
           abs(x[x.count/2]-y[y.count/2]) < 0.085 {
            result.boards = zip(x,y).map(mix)
        }
        guard a.zone == b.zone, a.zone != .unknown else { return result }
        if let x = a.goal, let y = b.goal, hypot(x.x-y.x,x.y-y.y) < 0.18 {
            result.goal = CGPoint(x:mix(x.x,y.x), y:mix(x.y,y.y))
        }
        if let x = a.blue, let y = b.blue, abs(x.x(at:0.7)-y.x(at:0.7)) < 0.18 {
            result.blue = IceBlueLine(slope:mix(x.slope,y.slope),intercept:mix(x.intercept,y.intercept))
        }
        return result
    }

    // Suppress isolated weak decisions. Borrow landmarks for short occlusions
    // only if nearby frames agree on the end, never across a change of end.
    static func stabilized(_ values: [IceZoneSample]) -> [IceZoneSample] {
        values.enumerated().map { i, value in
            let neighbors = values[max(0,i-2)...min(values.count-1,i+2)].filter {
                abs($0.time-value.time) <= 1.1 && $0.zone != .unknown
            }
            var result = value
            if value.confidence < 0.65 {
                let grouped = Dictionary(grouping:neighbors, by:\.zone)
                let votes = grouped.values.sorted { $0.count > $1.count }
                if let winning = votes.first, winning.count >= 2, winning.count * 2 > neighbors.count {
                    if result.zone != winning[0].zone {
                        result = IceZoneSample(time:value.time,zone:winning[0].zone,confidence:0.52,
                                               boards:value.boards,cameraShift:value.cameraShift)
                    }
                } else if value.zone != .unknown && values.count > 1 {
                    return IceZoneSample(time:value.time,zone:.unknown,confidence:0,
                                         boards:value.boards,cameraShift:value.cameraShift)
                }
            }
            let same = neighbors.filter { $0.zone == result.zone }
            if result.goal == nil {
                let nearby = same.filter { $0.goal != nil }.min { abs($0.time-value.time) < abs($1.time-value.time) }
                if let hit = nearby, let goal = hit.goal, let blue = result.blue, let prior = hit.blue {
                    let drift = blue.x(at:goal.y) - prior.x(at:goal.y)
                    if abs(drift) < 0.10 && (0...1).contains(goal.x+drift) {
                        result.goal = CGPoint(x:goal.x+drift, y:goal.y)
                    }
                }
            }
            if result.blue == nil { result.blue = sample(same.filter { $0.blue != nil },at:value.time)?.blue }
            return result
        }
    }

    static func observation(_ image: CGImage, time: Double) -> IceZoneSample {
        var previous: CameraBackground?
        var marks = RinkMarks()
        return observation(image, time:time, previous:&previous, marks:&marks)
    }

    static func observation(_ image: CGImage, time: Double, previous: inout CameraBackground?,
                            marks: inout RinkMarks) -> IceZoneSample {
        guard let frame = IceFrame(image) else {
            previous = nil
            return IceZoneSample(time:time,zone:.unknown,confidence:0)
        }
        let current = CameraBackground(width:frame.w, height:frame.h, rgba:frame.pixels)
        var value = landmarks(frame,time:time)
        value.cameraShift = previous.flatMap { current.shift(from:$0) }
        previous = current
        marks = RinkMarks(width:frame.w, height:frame.h, rgba:frame.pixels)
        // The nets stand on the goal lines: one of them places a half-rink view.
        marks.goal = frame.goals().first.map { SIMD2(Double($0.x)-0.5,(Double($0.y)-0.5)*marks.shape) }
        value.boards = frame.kickPlate()
        return value
    }

    private static func landmarks(_ frame: IceFrame, time: Double) -> IceZoneSample {
        let empty = IceZoneSample(time:time,zone:.unknown,confidence:0)
        let goals = frame.goals()
        let (blue, red) = frame.markings()
        let left = goals.first { $0.x < 0.49 }, right = goals.first { $0.x > 0.51 }
        if let left, let right, right.x - left.x > 0.48 {
            return IceZoneSample(time:time,zone:.full,confidence:0.88)
        }
        if blue.count == 2 {
            let separation = abs(blue[0].x(at:0.65) - blue[1].x(at:0.65))
            if separation > 0.16 {
                return IceZoneSample(time:time,zone:separation > 0.38 ? .center : .full,confidence:0.77)
            }
        }
        if let goal = goals.first {
            let line = blue.first { abs($0.x(at:goal.y)-goal.x) > 0.15 }
            let side: IceZone = (line?.x(at:goal.y) ?? 0.5) > goal.x ? .left : .right
            return IceZoneSample(time:time,zone:side,goal:goal,blue:line,confidence:line == nil ? 0.63 : 0.92)
        }
        if let red, (0.23...0.77).contains(red.x(at:0.65)) {
            return IceZoneSample(time:time,zone:.center,confidence:0.58)
        }
        if let line = blue.first {
            let x = line.x(at:0.65)
            if x > 0.63 || x < 0.37 {
                return IceZoneSample(time:time,zone:x > 0.5 ? .left : .right,blue:line,confidence:0.54)
            }
        }
        return empty
    }
}

private struct IceFrame {
    let w, h: Int
    let pixels: [UInt8]

    init?(_ image: CGImage) {
        let factor = min(1,960.0 / Double(max(image.width,image.height)))
        let width = Int(Double(image.width)*factor), height = Int(Double(image.height)*factor)
        guard width >= 160, height >= 120, let space = CGColorSpace(name:CGColorSpace.sRGB),
              let ctx = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                                  space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = ctx.data else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
        w = width
        h = height
        pixels = Array(UnsafeBufferPointer(start:bytes.assumingMemoryBound(to:UInt8.self), count:width*height*4))
    }

    // Sample the yellow kick plate across the frame. Only accept a thin
    // continuous strip with ice directly below it, never an isolated ad.
    func kickPlate() -> [Double]? {
        let divisions = 16
        var bins = [[Double]](repeating:[],count:divisions+1)
        let above = max(2,h/220)
        for x in stride(from:0,to:w,by:4) {
            var run = 0
            for y in (h/5)..<(h*4/5) {
                let i = (y*w+x)*4
                let r = Int(pixels[i]), g = Int(pixels[i+1]), b = Int(pixels[i+2])
                if r > 82 && g > 60 && r-b > 36 && g-b > 21 && r-g < 66 && g-r < 12 {
                    run += 1
                    continue
                }
                if run >= above && run < max(above+1,h/24) {
                    let j = i+4*w*above
                    let next = (Int(pixels[j]),Int(pixels[j+1]),Int(pixels[j+2]))
                    if next.1 > 85 && abs(next.0-next.2) < 34 && abs(next.1-next.2) < 34 {
                        bins[(x*divisions+w/2)/w].append(Double(y)/Double(h))
                    }
                }
                run = 0
            }
        }
        var points = bins.map { bin -> Double? in
            guard bin.count >= 3 else { return nil }
            let sorted = bin.sorted(), center = sorted[sorted.count/2]
            return sorted.filter { abs($0-center) < 0.025 }.count >= 3 ? center : nil
        }
        let hits = points.indices.filter { points[$0] != nil }
        guard hits.count >= 10, let a = hits.first, let b = hits.last, a <= 3, b >= divisions-3 else { return nil }
        for (i,j) in zip(hits,hits.dropFirst()) {
            guard let lo = points[i], let hi = points[j], abs(lo-hi) < 0.05*Double(j-i) else { return nil }
            for k in (i+1)..<j { points[k] = lo+(hi-lo)*Double(k-i)/Double(j-i) }
        }
        for i in 0..<a { points[i] = points[a] }
        for i in (b+1)..<points.count { points[i] = points[b] }
        return points.compactMap { $0 }
    }

    // Goal paint forms a thin crossbar and one or two long uprights. Checking
    // the silhouette rejects red jerseys and filled advertising panels.
    func goals() -> [CGPoint] {
        var red = [Bool](repeating:false,count:w*h)
        var active: [Int] = []
        for i in w*(h/5)..<w*(h-1) {
            let r = Int(pixels[4*i]), g = Int(pixels[4*i+1]), b = Int(pixels[4*i+2])
            if r > max(g,b)+17 && abs(g-b) < max(16,(r-g)/2) {
                red[i] = true
                active.append(i)
            }
        }
        var scores: [(Double,CGPoint)] = []
        for root in active where red[root] {
            red[root] = false
            var group = [root]
            var left = root%w, right = left, top = root/w, bottom = top
            var j = 0
            while j < group.count {
                let index = group[j], x = index%w, y = index/w
                left = min(left,x)
                right = max(right,x)
                bottom = max(bottom,y)
                for row in (y-1)...(y+1) {
                    for col in max(0,x-1)...min(w-1,x+1) where red[row*w+col] {
                        red[row*w+col] = false
                        group.append(row*w+col)
                    }
                }
                j += 1
            }
            let width = right-left+1, height = bottom-top+1
            guard width >= max(12,w/55), width < w/4, height >= max(10,h/39), height < h/4,
                  width*2 >= height, width*10 < height*21, group.count*100 < width*height*36 else { continue }
            var bar = Set<Int>(), lhs = Set<Int>(), rhs = Set<Int>()
            for p in group {
                let x = p%w, y = p/w
                if y-top <= height/4 { bar.insert(x) }
                if x-left <= width/5 { lhs.insert(y) }
                if right-x <= width/5 { rhs.insert(y) }
            }
            let coverage = Double(bar.count)/Double(width)
            let post = Double(max(lhs.count,rhs.count))/Double(height)
            guard coverage > 0.66 && post > 0.64 else { continue }
            let score = coverage + post + Double(min(lhs.count,rhs.count))/Double(2*height)
            scores.append((score,CGPoint(x:Double(left+right)/Double(2*w), y:Double(bottom)/Double(h))))
        }
        return scores.sorted { $0.0 > $1.0 }.map(\.1)
    }

    // Ice and markings both change colour with the camera's white balance.
    // Measure contrast against adjacent ice on *both* sides of each stripe.
    func markings() -> ([IceBlueLine],IceBlueLine?) {
        var blue: [CGPoint] = [], red: [CGPoint] = []
        let distance = max(6,w/36), step = max(2,h/160)
        for y in stride(from:h/5,to:h,by:step) {
            var sign = 0, first = 0
            for x in stride(from:distance,to:w-distance,by:2) {
                let i = 4*(w*y+x), a = i-4*distance, b = i+4*distance
                let gl = Int(pixels[a+1]), gr = Int(pixels[b+1]), g = Int(pixels[i+1])
                let l = Int(pixels[a+2])-Int(pixels[a]), r = Int(pixels[b+2])-Int(pixels[b])
                var color = 0
                if min(gl,gr) >= 94 && max(abs(l),abs(r)) <= 33 && min(gl,gr)-g >= 7 && g >= 36 {
                    let hue = Int(pixels[i+2])-Int(pixels[i])
                    if hue - max(l,r) >= 3 { color = 1 }
                    if min(l,r) - hue >= 6 { color = -1 }
                }
                if sign != color {
                    if sign != 0 && x-first >= max(3,w/190) {
                        let point = CGPoint(x:(x+first-2)/2, y:y)
                        if sign > 0 { blue.append(point) } else { red.append(point) }
                    }
                    sign = color
                    first = x
                }
            }
        }
        let blues = lines(blue, step:step, maximum:2)
        return (blues, lines(red, step:step, maximum:1).first)
    }

    // A compact slope vote followed by least squares. Support must span a
    // substantial part of the frame; players and logos only vote on a few rows.
    func lines(_ candidates: [CGPoint], step: Int, maximum: Int) -> [IceBlueLine] {
        let required = max(7, h/(step*7))
        let bin = Double(max(4,w/110))
        var points = candidates, found = [IceBlueLine]()
        while found.count < maximum && points.count >= required {
            var best = 0, line = IceBlueLine(slope:0,intercept:0)
            for k in -40...40 {
                let slope = Double(k) * 0.04
                var votes = [Int](repeating:0,count:Int((Double(w)+4*Double(h))/bin)+3)
                for point in points {
                    let key = Int((point.x-slope*point.y+2*Double(h))/bin)
                    votes[key] += 1
                    if votes[key] > best {
                        best = votes[key]
                        line = IceBlueLine(slope:slope,intercept:(Double(key)+0.5)*bin-2*Double(h))
                    }
                }
            }
            guard best*4 >= required*3 else { break }
            var fit = points.filter { abs(line.x(at:$0.y)-$0.x) < bin }
            guard let first = fit.first, let last = fit.last, last.y-first.y > 0.16*Double(h),
                  Set(fit.map(\.y)).count >= required else { break }
            let mx = fit.map(\.x).reduce(0,+)/Double(fit.count)
            let my = fit.map(\.y).reduce(0,+)/Double(fit.count)
            var xy = 0.0, yy = 0.0
            for p in fit {
                xy += (p.x-mx)*(p.y-my)
                yy += (p.y-my)*(p.y-my)
            }
            let slope = xy/yy
            let refined = IceBlueLine(slope:slope,intercept:mx-slope*my)
            fit = fit.filter { abs(refined.x(at:$0.y)-$0.x) < bin*0.72 }
            guard Set(fit.map(\.y)).count >= required else { break }
            found.append(IceBlueLine(slope:slope*Double(h)/Double(w),intercept:refined.intercept/Double(w)))
            points.removeAll { abs(refined.x(at:$0.y)-$0.x) < 4*bin }
        }
        return found
    }
}
