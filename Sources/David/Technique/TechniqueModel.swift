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

/// A point to check while the movement plays continuously, never on a still frame.
struct TechniqueCheckpoint: Identifiable, Equatable {
    let id: String
    let text: String
    let look: String
}

/// Core hockey technique items. Each is judged on the whole movement against a
/// short checklist; joint angles from single frames are not used.
enum TechniqueFocus: String, CaseIterable {
    case posture = "滑行姿态"
    case coordination = "身体协调"
    case stance = "基本站姿"
    case stick = "持杆姿态"
    case defense = "防守蹬冰"
    case turn = "转向技术"
    case puck = "控球技术"
    case shot = "传射技术"

    static let core: [TechniqueFocus] = [.posture, .coordination, .puck]

    var title: String {
        switch self {
        case .puck: return "运拨球与护球"
        case .coordination: return "重心与身体协调"
        case .defense: return "后退滑行"
        default: return rawValue
        }
    }

    var question: String {
        switch self {
        case .posture: return "从屈膝、蹬冰到收腿，支撑腿能否保持弯曲，收脚是否连贯？"
        case .coordination: return "换脚时髋部如何移动，肩膀和头部是否稳定，摆臂能否配合蹬冰？"
        case .stance: return "停下准备或等待时，是否随时能向任一方向出发。"
        case .stick: return "滑行和准备时，杆是否在身前、贴冰、随时能接球。"
        case .defense: return "后退滑行和转身时，屈膝、蹬冰和开胯能否连贯完成？"
        case .turn: return "从入弯到出弯，转头、压刃和交叉步是否连贯。"
        case .puck: return "杆刃能否连续控制冰球，换面和护球时手脚是否协调？"
        case .shot: return "传球或射门前后，重心转移和随挥方向是否到位。"
        }
    }

    var checkpoints: [TechniqueCheckpoint] {
        func c(_ id: String, _ text: String, _ look: String) -> TechniqueCheckpoint {
            TechniqueCheckpoint(id: rawValue + "." + id, text: text, look: look)
        }
        switch self {
        case .posture: return [
            c("knee", "膝盖弯曲，身体压低", "对比准备蹬冰和单脚支撑时的髋、膝弯曲程度"),
            c("back", "上身前倾，背部平直", "胸口朝前下方，不弓背、不直立"),
            c("push", "蹬冰与动作阶段匹配", "区分加速短步和持续滑行，看蹬冰腿能否向外伸展"),
            c("recover", "收腿回到身体正下方", "收回的脚经过身体下方，再开始下一步"),
            c("head", "头部保持抬起", "看头盔朝向是否长时间向下")]
        case .coordination: return [
            c("shift", "换脚时身体随支撑脚移动", "连续看两次换脚，髋部能否平稳移到新的支撑脚上方"),
            c("balance", "单脚支撑时头肩稳定", "比较头盔、肩线和髋部的相对位置，观察是否反复起伏或侧倒"),
            c("timing", "上肢动作与蹬冰配合", "无球时看摆臂和换脚节奏，持杆时看手部动作有没有打断下肢节奏")]
        case .stance: return [
            c("width", "两脚略宽于肩", "两脚分开，站得稳，被碰也不容易倒"),
            c("bend", "屈膝屈髋，重心在前脚掌", "随时能起步，脚跟不压死"),
            c("back", "背直、头抬起", "看得到球和对手，不低头"),
            c("ready", "杆刃贴冰在身前", "准备接球或封堵，杆不离冰乱晃")]
        case .stick: return [
            c("grip", "上手握在杆端，下手约一臂距离", "两手间距合适，下手不贴着上手"),
            c("blade", "杆刃贴冰、在身体前方", "接球前杆面已经准备好"),
            c("arms", "手臂离开身体，可以活动", "肘部不夹紧身体"),
            c("eyes", "低头看杆的时间很短", "大部分时间在看场上")]
        case .defense: return [
            c("sit", "坐得低，背直", "像坐在椅子上，膝盖弯，上身不后仰"),
            c("ccut", "两脚交替做 C 字蹬冰", "左右脚轮流向外画弧，后滑有速度"),
            c("balance", "重心在两脚之间，不后仰", "后滑时身体稳定，不左右大幅摆动"),
            c("stick", "后滑时持杆稳定", "双手在身前，转身时杆刃是否跟着身体平稳移动"),
            c("pivot", "转身（开胯）时不停顿", "从后滑转为前滑时，速度不掉、不站起来")]
        case .turn: return [
            c("look", "先转头看去的方向", "转弯前头和肩先转过去"),
            c("edge", "内外刃压住冰面", "身体向弯内倾斜，冰刀不打滑"),
            c("cross", "交叉步连续", "外侧脚跨过内侧脚，不停顿"),
            c("exit", "出弯时加速", "出弯后立刻蹬冰，不是滑行减速")]
        case .puck: return [
            c("head", "运球时能短暂抬头", "拨球前后看头盔朝向，不从单帧猜测视线"),
            c("front", "球保持在可控范围", "观察冰球是否随杆刃换面，是否频繁滑到够不到的位置"),
            c("wrist", "正反手换面连贯", "看杆刃与球接触时上手能否转动，拨球时下肢是否继续滑行"),
            c("protect", "变向时用身体护球", "对手靠近时身体挡在对手和球之间")]
        case .shot: return [
            c("look", "出手前先看目标", "传球前看队友，射门前看球门"),
            c("weight", "重心从后脚移到前脚", "出手时身体向目标方向移动"),
            c("follow", "杆刃跟随指向目标", "出手后杆头指向传球或射门方向"),
            c("quick", "出手快，不多余准备", "接球后不长时间拉杆")]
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

    /// A narrow box centred on the torso cuts off the stick toe and the
    /// puck. Include ice on both sides, while retaining the original box
    /// as an independent identity cue in the request.
    func actionCrop(in size: CGSize) -> CGRect {
        guard case .tracked(let rect) = self else { return crop(in: size) }
        let h = rect.height * size.height
        let w = max(2.25 * h, 1.8 * rect.width * size.width)
        return CGRect(x: rect.midX * size.width - w/2,
                      y: rect.minY * size.height - 0.16*h, width: w, height: 1.55*h)
            .integral.intersection(CGRect(origin: .zero, size: size))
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

    func detect(time: Double, selection: TechniqueSelection, track: ReviewTrack? = nil, joints: Bool = true) async throws -> TechniqueSnapshot {
        let frame = try await generator.image(at: ShiftDetector.frameTime(time))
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
        let detail = focus.actionCrop(in: size)
        let bounds = detail.applying(CGAffineTransform(scaleX:1/size.width,y:1/size.height))
        let closeup = image.cropping(to: detail)
        guard joints else {
            return TechniqueSnapshot(pose: nil, message: "目标球员特写", seconds: time,
                                     closeup: closeup, closeupBounds: bounds)
        }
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
        return TechniqueSnapshot(pose: pose, message: pose?.measurements ?? hint, seconds: time,
                                 closeup:closeup, closeupBounds:bounds)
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

    /// Decode once. The presentation time, crop and identity box must refer to
    /// the same source frame even on a variable-frame-rate recording.
    func actionFrame(time: Double, track: ReviewTrack, reference: Bool) async throws -> TechniqueFrame? {
        let frame = try await generator.image(at: ShiftDetector.frameTime(time))
        try Task.checkCancellation()
        let actual = frame.actualTime.seconds
        guard let rect = track.rect(at: actual), track.foot(at: actual) != nil else { return nil }
        let size = CGSize(width: frame.image.width, height: frame.image.height)
        let crop = TechniqueSelection.tracked(rect).actionCrop(in: size)
        guard !crop.isEmpty, let image = frame.image.cropping(to: crop) else { return nil }
        let target = CGRect(x: (rect.minX*size.width - crop.minX) / crop.width,
                            y: (rect.minY*size.height - crop.minY) / crop.height,
                            width: rect.width*size.width / crop.width,
                            height: rect.height*size.height / crop.height)
        return TechniqueFrame(seconds:actual, target:target, reference:reference,
                              jpeg:try Self.encoded(image, magnification:6))
    }

    func jpeg(time: Double, selection: TechniqueSelection? = nil) async throws -> Data {
        let frame = try await generator.image(at: ShiftDetector.frameTime(time)).image
        try Task.checkCancellation()
        let size = CGSize(width: frame.width, height: frame.height)
        let source: CGImage
        if let selection {
            guard let crop = frame.cropping(to: selection.crop(in: size)) else { throw TechniqueFailure.noFrame }
            source = crop
        } else { source = frame }
        return try Self.encoded(source, magnification: selection == nil ? 1 : 6)
    }

    private static func encoded(_ source: CGImage, magnification: Double) throws -> Data {
        let scale = min(magnification, 960.0 / Double(max(source.width, source.height)))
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
