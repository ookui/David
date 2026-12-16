import Foundation
import AVFoundation
import Vision
import ImageIO
import UniformTypeIdentifiers

struct TechniqueClip: Identifiable {
    var id: String
    var title: String
    var url: URL
    var start: Double
    var end: Double
    var boxes: [PlayerBox] = []
    var number: String = ""
}

struct TechniqueRecord: Codable, Equatable {
    var focus: String = "滑行姿态"
    var notes: String = ""
    var referenceID: String?
    var externalPath: String?
    var leftOffset: Double = 0
    var rightOffset: Double = 0
    var leftTarget: TechniqueTarget?
    var rightTarget: TechniqueTarget?
    var leftAngle: TechniqueAngle?
    var rightAngle: TechniqueAngle?
    var distance: String = ""
    var measuredSeconds: Double?

    mutating func chooseReference(_ id: String?) {
        referenceID = id
        rightOffset = 0
        rightTarget = nil
        rightAngle = nil
    }

    mutating func setOrigin(_ offset: Double, right: Bool) {
        if right {
            rightOffset = offset
        } else {
            leftOffset = offset
            measuredSeconds = nil
        }
    }

    var speed: Double? {
        guard let seconds = measuredSeconds, seconds.isFinite, seconds > 0,
              let metres = Double(distance.trimmingCharacters(in: .whitespacesAndNewlines)),
              metres.isFinite, metres > 0, (metres / seconds).isFinite else { return nil }
        return metres / seconds
    }
}

struct TechniqueTarget: Codable, Equatable {
    var point: CGPoint
    var seconds: Double
}

/// Manual joint measurements stay attached to the source frame even if playback is realigned.
struct TechniqueAngle: Codable, Equatable {
    let seconds: Double
    var points: [CGPoint] = []

    func degrees(aspect: Double) -> Double? {
        guard points.count == 3, aspect.isFinite, aspect > 0 else { return nil }
        return TechniqueMath.angle(points[0], points[1], points[2], size: CGSize(width: aspect, height: 1))
    }
}

enum TechniqueFocus: String, CaseIterable {
    case speed = "滑行速度"
    case posture = "滑行姿态"
    case power = "发力协调"
    case turn = "转向技术"
    case puck = "控球技术"
    case shot = "传射技术"

    var question: String {
        switch self {
        case .speed: return "以两条距离已知的标线为起终点，测量平均滑行速度。"
        case .posture: return "在同一支撑阶段，比较膝关节屈伸、躯干倾角和髋部高度。"
        case .power: return "从蹬冰到收腿，观察髋、膝的伸展顺序与摆臂节奏。"
        case .turn: return "从入弯到出弯，比较转头时机、重心转移和两脚交替。"
        case .puck: return "带球变向时，观察视线、球与身体的距离和脚下节奏。"
        case .shot: return "传球或射门前后，观察引杆时机、重心转移和随挥方向。"
        }
    }
}

enum TechniqueMath {
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e10 else { return "—" }
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d.%03d", ms / 60_000, ms / 1000 % 60, ms % 1000)
    }

    /// Measurements use image pixels, since normalized X and Y have different scales.
    static func angle(_ a: CGPoint, _ vertex: CGPoint, _ b: CGPoint, size: CGSize) -> Double? {
        let u = CGPoint(x: (a.x - vertex.x) * size.width, y: (a.y - vertex.y) * size.height)
        let v = CGPoint(x: (b.x - vertex.x) * size.width, y: (b.y - vertex.y) * size.height)
        let product = hypot(u.x, u.y) * hypot(v.x, v.y)
        guard product > 0, product.isFinite else { return nil }
        let cosine = (u.x * v.x + u.y * v.y) / product
        return acos(Double(min(1, max(-1, cosine)))) * 180 / .pi
    }

    static func fit(aspect: CGFloat, in size: CGSize) -> CGRect {
        let width = min(size.width, size.height * aspect)
        let height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2,
                      width: width, height: height)
    }

    static func normalized(_ point: CGPoint, in rect: CGRect) -> CGPoint? {
        guard rect.width > 0, rect.height > 0, rect.contains(point) else { return nil }
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }

    // A manual tap is meaningful only on the selected frame. A missing
    // target must never select the only person visible elsewhere in the shot.
    static func choose(_ candidates: [TechniquePose], near target: CGPoint?, size: CGSize) -> TechniquePose? {
        guard let target else { return nil }
        let distances = candidates.map { candidate in
            (pose: candidate, distance: hypot((target.x - candidate.center.x) * size.width,
                                            (target.y - candidate.center.y) * size.height))
        }.sorted { $0.distance < $1.distance }
        guard let nearest = distances.first, nearest.distance < size.height * 0.045 else { return nil }
        if distances.count > 1, distances[1].distance - nearest.distance < size.height * 0.018 { return nil }
        return nearest.pose
    }

    /// Distances are relative to the selected player's box, not the frame.
    /// Test hips and shoulders independently, then discard stray limbs outside
    /// the skater's envelope. Two plausible bodies mean the crop is ambiguous.
    static func choose(_ candidates: [TechniquePose], inside box: CGRect) -> TechniquePose? {
        guard box.width > 0, box.height > 0 else { return nil }
        func x(_ p: CGPoint) -> CGFloat { abs(p.x - box.midX) / box.width }
        func y(_ p: CGPoint) -> CGFloat { (p.y - box.minY) / box.height }
        let nearby = candidates.filter { x($0.center) <= 0.49 && (0.25...0.77).contains(y($0.center)) }
        guard nearby.count == 1, let pose = nearby.first,
              x(pose.center) <= 0.36, (0.30...0.71).contains(y(pose.center)) else { return nil }
        let shoulders = [TechniquePose.Joint.neck, .leftShoulder, .rightShoulder].compactMap { pose.points[$0] }
        guard !shoulders.isEmpty else { return nil }
        let upper = CGPoint(x: shoulders.map(\.x).reduce(0,+) / CGFloat(shoulders.count),
                            y: shoulders.map(\.y).reduce(0,+) / CGFloat(shoulders.count))
        guard x(upper) <= 0.43, (0.04...0.52).contains(y(upper)),
              (0.075...0.50).contains(y(pose.center)-y(upper)) else { return nil }
        var joints = pose.points.filter { x($0.value) <= 0.72 && (-0.06...1.07).contains(y($0.value)) }
        for (hip,knee,ankle) in [(TechniquePose.Joint.leftHip, TechniquePose.Joint.leftKnee, TechniquePose.Joint.leftAnkle),
                                 (.rightHip,.rightKnee,.rightAnkle)] {
            guard let h = joints[hip], x(h) <= 0.55, abs(y(h)-y(pose.center)) < 0.14 else {
                joints[hip] = nil; joints[knee] = nil; joints[ankle] = nil
                continue
            }
            guard let k = joints[knee], (0.45...0.91).contains(y(k)), y(k) >= y(h)-0.05 else {
                joints[knee] = nil; joints[ankle] = nil
                continue
            }
            if let a = joints[ankle], y(a) < max(0.65,y(k)-0.04) { joints[ankle] = nil }
        }
        guard joints.count >= 5 else { return nil }
        return TechniquePose(points: joints, size: pose.size)
    }
}

struct TechniquePose {
    typealias Joint = VNHumanBodyPoseObservation.JointName
    static let bones: [(Joint, Joint)] = [
        (.nose, .neck), (.neck, .leftShoulder), (.neck, .rightShoulder), (.neck, .root),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist), (.rightShoulder, .rightElbow),
        (.rightElbow, .rightWrist), (.leftHip, .rightHip), (.leftShoulder, .leftHip),
        (.rightShoulder, .rightHip), (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee), (.rightKnee, .rightAnkle)
    ]

    let points: [Joint: CGPoint]
    let center: CGPoint
    let size: CGSize

    init?(points: [Joint: CGPoint], size: CGSize) {
        self.points = points
        self.size = size
        if let root = points[.root] {
            self.center = root
        } else if let left = points[.leftHip], let right = points[.rightHip] {
            self.center = CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
        } else {
            return nil
        }
    }

    func angle(_ a: Joint, _ vertex: Joint, _ b: Joint) -> Double? {
        guard let a = points[a], let vertex = points[vertex], let b = points[b] else { return nil }
        return TechniqueMath.angle(a, vertex, b, size: size)
    }

    var leftKnee: Double? { angle(.leftHip, .leftKnee, .leftAnkle) }
    var rightKnee: Double? { angle(.rightHip, .rightKnee, .rightAnkle) }
    var lean: Double? {
        guard let neck = points[.neck] else { return nil }
        return TechniqueMath.angle(neck, center, CGPoint(x: center.x, y: center.y - 0.1), size: size)
    }

    /// Used only to start a local track from a deliberate tap in untracked footage.
    var fullBody: CGRect? {
        guard let top = [Joint.nose, .neck, .leftShoulder, .rightShoulder].compactMap({ points[$0]?.y }).min(),
              let bottom = [Joint.leftAnkle, .rightAnkle].compactMap({ points[$0]?.y }).max(),
              top < center.y, bottom > center.y, bottom - top >= 0.035 else { return nil }
        let h = (bottom - top) * 1.26, w = h * 0.47 * size.height / size.width
        return CGRect(x: center.x-w/2, y: bottom-0.945*h, width: w, height: h)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    var measurements: String {
        var values = [String]()
        func add(_ title: String, _ degrees: Double?) {
            if let degrees { values.append("\(title) \(Int(degrees.rounded()))°") }
        }
        add("左膝", leftKnee)
        add("右膝", rightKnee)
        add("躯干偏离竖直", lean)
        return values.isEmpty ? "关节点不足，无法测角" : values.joined(separator: "   ")
    }
}

enum TechniqueFailure: LocalizedError {
    case noVideo, emptyRange, noFrame
    var errorDescription: String? {
        switch self {
        case .noVideo: return "未找到可读取的视频轨道，请检查文件位置和编码。"
        case .emptyRange: return "片段时间超出视频范围，请重新选择。"
        case .noFrame: return "未能读取此帧，请移动时间轴后重试。"
        }
    }
}

enum TechniqueSelection: Sendable, Equatable {
    case tracked(CGRect)
    case manual(CGPoint)

    /// Pose inference needs context on both sides of a hockey stance. Only
    /// the selected rectangle, never this larger window, admits a skeleton.
    func inferenceCrop(in size: CGSize) -> CGRect {
        guard case .tracked(let rect) = self else { return crop(in:size) }
        let side = max(rect.width * size.width * 1.25, rect.height * size.height * 1.55)
        return CGRect(x:rect.midX*size.width-side/2,y:rect.midY*size.height-side/2,width:side,height:side)
            .integral.intersection(CGRect(origin:.zero,size:size))
    }

    func crop(in size: CGSize) -> CGRect {
        let center: CGPoint, width: Double, height: Double
        switch self {
        case .tracked(let box):
            center = CGPoint(x: box.midX, y: box.midY)
            height = box.height * size.height * 1.35
            width = max(box.width * size.width * 1.75, height * 0.56)
        case .manual(let point):
            center = point
            height = size.height * 0.55
            width = min(size.width, height * 0.72)
        }
        return CGRect(x: center.x*size.width - width/2, y: center.y*size.height - height/2,
                      width: width, height: height).integral.intersection(CGRect(origin: .zero, size: size))
    }
}

struct TechniqueSnapshot {
    var pose: TechniquePose?
    var message: String
    var seconds: Double
    var closeup: CGImage? = nil
    var closeupBounds: CGRect? = nil
}

/// A separate worker for each angle. Vision and JPEG compression never run on the UI thread.
actor TechniqueReader {
    private let generator: AVAssetImageGenerator
    init(asset: AVAsset) {
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        g.maximumSize = CGSize(width: 2560, height: 2560)
        self.generator = g
    }

    func detect(time: Double, selection: TechniqueSelection, track: ReviewTrack? = nil) async throws -> TechniqueSnapshot {
        let frame = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 60000))
        try Task.checkCancellation()
        let image = frame.image
        let size = CGSize(width: image.width, height: image.height)
        let focus: TechniqueSelection
        if let track, case .tracked = selection {
            guard let rect = track.rect(at: frame.actualTime.seconds), track.foot(at: frame.actualTime.seconds) != nil else {
                return TechniqueSnapshot(pose: nil, message: "此帧没有可靠的全身定位", seconds: time)
            }
            focus = .tracked(rect)
        } else { focus = selection }
        let region = focus.inferenceCrop(in: size)
        guard !region.isEmpty, let cropped = image.cropping(to: region) else { throw TechniqueFailure.noFrame }
        // A distant player can be under 60 px tall. Upsample only the ROI so
        // the pose request sees the selected skater at a useful input scale.
        let input: CGImage
        if cropped.height < 384, let enlarged = Self.scaled(cropped, scale: min(8,384.0/Double(cropped.height))) {
            input = enlarged
        } else { input = cropped }
        let request = VNDetectHumanBodyPoseRequest()
        try VNImageRequestHandler(cgImage: input, options: [:]).perform([request])
        let poses = (request.results ?? []).compactMap { observation -> TechniquePose? in
            guard let recognized = try? observation.recognizedPoints(.all) else { return nil }
            var joints = [TechniquePose.Joint: CGPoint]()
            for (joint, point) in recognized where point.confidence >= 0.35 {
                let x = (region.minX + point.location.x * region.width) / size.width
                let y = (region.minY + (1 - point.location.y) * region.height) / size.height
                guard (0...1).contains(x), (0...1).contains(y) else { continue }
                joints[joint] = CGPoint(x: x, y: y)
            }
            return TechniquePose(points: joints, size: size)
        }
        let pose: TechniquePose?
        switch focus {
        case .tracked(let box):
            pose = TechniqueMath.choose(poses, inside: box)
        case .manual(let point):
            if let candidate = TechniqueMath.choose(poses, near: point, size: size),
               let body = candidate.fullBody, body.insetBy(dx: -body.width*0.06, dy: 0).contains(point),
               abs(candidate.center.y-point.y) < body.height*0.22 {
                pose = TechniqueMath.choose(poses, inside: body)
            } else { pose = nil }
        }
        let hint = poses.isEmpty ? "关节不清晰，可暂停后手动测角" : "关节与所选球员无法匹配，已隐藏"
        let bounds = region.applying(CGAffineTransform(scaleX:1/size.width,y:1/size.height))
        return TechniqueSnapshot(pose: pose, message: pose?.measurements ?? hint, seconds: time,
                                 closeup:pose == nil ? nil : cropped, closeupBounds:bounds)
    }

    private static func scaled(_ source: CGImage, scale: Double) -> CGImage? {
        let width = max(1, Int(Double(source.width) * scale))
        let height = max(1, Int(Double(source.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    func jpeg(time: Double, selection: TechniqueSelection? = nil) async throws -> Data {
        let frame = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 60000)).image
        try Task.checkCancellation()
        let size = CGSize(width: frame.width, height: frame.height)
        let source: CGImage
        if let selection {
            guard let crop = frame.cropping(to: selection.crop(in: size)) else { throw TechniqueFailure.noFrame }
            source = crop
        } else { source = frame }
        let scale = min(selection == nil ? 1 : 6, 960.0 / Double(max(source.width, source.height)))
        let data = NSMutableData()
        guard let resized = Self.scaled(source, scale: scale),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw TechniqueFailure.noFrame }
        CGImageDestinationAddImage(destination, resized,
                                  [kCGImageDestinationLossyCompressionQuality: 0.83] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw TechniqueFailure.noFrame }
        return data as Data
    }
}
