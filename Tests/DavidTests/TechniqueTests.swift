import Foundation
import Testing
@testable import David

@Suite("个人技术分析")
struct TechniqueTests {
    @Test func measureOnlyKnownDistance() throws {
        var record = TechniqueRecord()
        record.measuredSeconds = 2
        #expect(record.speed == nil)
        record.distance = "10"
        #expect(record.speed == 5)
        record.setOrigin(3, right: true)
        #expect(record.speed == 5)
        record.setOrigin(4, right: false)
        #expect(record.speed == nil)
        #expect(record.measuredSeconds == nil)
        for distance in ["", "-1", "nan", "inf", "未知", "0"] {
            record.measuredSeconds = 1.88
            record.distance = distance
            #expect(record.speed == nil)
        }
    }

    @Test func preserveAndResetAlignment() throws {
        var record = TechniqueRecord()
        record.leftOffset = 2.5
        record.rightOffset = 1
        record.leftTarget = TechniqueTarget(point: .init(x: 0.3, y: 0.47), seconds: 4)
        record.rightTarget = TechniqueTarget(point: .init(x: 0.6, y: 0.5), seconds: 12)
        record.notes = "看蹬冰与收腿"
        record.focus = "发力协调"
        let data = try JSONEncoder().encode(record)
        let copy = try JSONDecoder().decode(TechniqueRecord.self, from: data)
        #expect(copy == record)
        record.chooseReference("other")
        #expect(record.rightOffset == 0)
        #expect(record.leftOffset == 2.5)
        #expect(record.leftTarget == copy.leftTarget)
        #expect(record.rightTarget == nil)
    }

    @Test func aspectCorrectedAngles() throws {
        let size = CGSize(width: 1200, height: 600)
        let hip = CGPoint(x: 0.375, y: 0.25)
        let knee = CGPoint(x: 0.5, y: 0.5)
        let ankle = CGPoint(x: 0.375, y: 0.75)
        let angle = try #require(TechniqueMath.angle(hip, knee, ankle, size: size))
        #expect(abs(angle - 90) < 0.0001)
        let marker = TechniqueAngle(seconds: 1.2, points: [hip, knee, ankle])
        let manual = try #require(marker.degrees(aspect: 2))
        #expect(abs(manual - 90) < 0.0001)
        #expect(TechniqueAngle(seconds: 1.2).degrees(aspect: 2) == nil)
        #expect(TechniqueMath.angle(hip, hip, ankle, size: size) == nil)
        let pose = try #require(TechniquePose(points: [.root: hip, .leftHip: hip, .leftKnee: knee, .leftAnkle: ankle], size: size))
        #expect(pose.measurements.contains("左膝 90°"))
        #expect(!pose.measurements.contains("右膝"))
    }

    @Test func preferNearestAndRejectAmbiguous() throws {
        let size = CGSize(width: 1600, height: 900)
        let left = try #require(TechniquePose(points: [.root: .init(x: 0.3, y: 0.5)], size: size))
        let right = try #require(TechniquePose(points: [.root: .init(x: 0.5, y: 0.5)], size: size))
        let poses = [left, right]
        #expect(TechniqueMath.choose(poses, near: .init(x: 0.51, y: 0.5), size: size)?.center == right.center)
        #expect(TechniqueMath.choose(poses, near: .init(x: 0.4, y: 0.5), size: size) == nil)
        #expect(TechniqueMath.choose(poses, near: nil, size: size) == nil)
        #expect(TechniqueMath.choose(poses, near: .zero, size: size) == nil)
    }

    @Test func rejectClicksInBlackBars() {
        let frame = TechniqueMath.fit(aspect: 2, in: CGSize(width: 800, height: 500))
        #expect(frame.origin.y == 50)
        #expect(TechniqueMath.normalized(.init(x: 100, y: 40), in: frame) == nil)
        #expect(TechniqueMath.normalized(.init(x: 400, y: 250), in: frame) == CGPoint(x: 0.5, y: 0.5))
        #expect(TechniqueMath.clock(59.9999) == "01:00.000")
    }

    @MainActor static func checkPlayback(movie: URL) async throws {
        let left = TechniqueClip(id: "A", title: "本人", url: movie, start: 0, end: 2)
        let right = TechniqueClip(id: "B", title: "对照", url: movie, start: 0.1, end: 1.8)
        var record = TechniqueRecord()
        record.rightOffset = 0.1
        let session = TechniqueSession()
        defer { session.close() }
        await session.load(clip: left, reference: right, record: record)
        let primary = try #require(session.primary)
        let reference = try #require(session.reference)
        #expect(abs(reference.origin - 0.2) < 0.0001)
        session.step(1)
        #expect(session.elapsed > 0)
        session.step(-1)
        #expect(session.elapsed < 0.0001)
        session.align(primary, to: 0.3)
        #expect(primary.origin == 0.3)
        #expect(session.elapsed == 0)
        session.seek(10)
        #expect(session.elapsed <= 1.6)
        let jpeg = try await primary.reader.jpeg(time: 0.5)
        #expect(jpeg.starts(with: [255, 216, 255]))
        #expect(jpeg.count < 4_000_000)
    }
}

extension TechniqueTests {
    private func skater(_ x: CGFloat, y: CGFloat = 0.45) throws -> TechniquePose {
        try #require(TechniquePose(points: [
            .root: CGPoint(x:x, y:y), .neck: CGPoint(x:x, y:y-0.03),
            .leftShoulder: CGPoint(x:x-0.004, y:y-0.025),
            .rightShoulder: CGPoint(x:x+0.004, y:y-0.025),
            .leftHip: CGPoint(x:x-0.003, y:y), .rightHip: CGPoint(x:x+0.003, y:y),
            .leftKnee: CGPoint(x:x-0.006, y:y+0.02),
            .leftAnkle: CGPoint(x:x-0.007, y:y+0.042)
        ], size: CGSize(width:1920,height:1080)))
    }

    @Test func lockToTrackedBodyAndRejectTeammates() throws {
        let bounds = CGRect(x:0.42, y:0.40, width:0.02, height:0.10)
        let selected = try skater(0.43), crossing = try skater(0.436), nearby = try skater(0.457)
        #expect(TechniqueMath.choose([selected, nearby], inside:bounds)?.center == selected.center)
        #expect(TechniqueMath.choose([nearby], inside:bounds) == nil)
        #expect(TechniqueMath.choose([selected, crossing], inside:bounds) == nil)
        #expect(TechniqueMath.choose([selected], near:nil, size:selected.size) == nil)
        let closer = try skater(0.43,y:0.479)
        #expect(TechniqueMath.choose([closer], inside:bounds) == nil)
        var mixed = selected.points
        mixed[.leftAnkle] = CGPoint(x:0.455,y:0.490)
        let badLeg = try #require(TechniquePose(points:mixed,size:selected.size))
        let checked = try #require(TechniqueMath.choose([badLeg], inside:bounds))
        #expect(checked.leftKnee == nil)
        #expect(checked.points[.leftAnkle] == nil)
        let crop = TechniqueSelection.tracked(bounds).crop(in: selected.size)
        #expect(crop.width < selected.size.width * 0.06)
        #expect(crop.contains(CGPoint(x:0.43*1920, y:0.45*1080)))
    }

    @Test func oldTapCannotSupersedeTrackOrFillGaps() throws {
        let box = CGRect(x:0.42,y:0.40,width:0.02,height:0.10)
        let old = TechniqueTarget(point: CGPoint(x:0.60,y:0.45), seconds:1)
        let frames = [
            PlayerBox(time:1,rect:box,numberSeen:true),
            PlayerBox(time:1.08,rect:box),
            PlayerBox(time:1.46,rect:box,breakBefore:true),
            PlayerBox(time:1.54,rect:box,selected:true),
            PlayerBox(time:1.62,rect:box,upperBodyOnly:true)
        ]
        let subject = TechniqueSubject(boxes:frames,manual:old)
        #expect(subject.manual == nil)
        #expect(subject.firstAnchor(in:0...2) == 1.54)
        let confirmed = try #require(subject.review.rect(at:1))
        #expect(subject.selection(at:1,interval:0.03) == .tracked(confirmed))
        #expect(subject.selection(at:1.26,interval:0.03) == nil)
        #expect(subject.selection(at:1.62,interval:0.03) == nil)
        #expect(subject.review.trail(at:1.26).isEmpty)
        #expect(subject.review.trail(at:1.54).count == 2)
        #expect(subject.sampleTimes(in:0...2) == [1,1.08,1.46,1.54])
        let tapped = TechniqueSubject(boxes:[],manual:old)
        #expect(tapped.selection(at:1,interval:0.03) == .manual(old.point))
        #expect(tapped.selection(at:1.05,interval:0.03) == nil)
    }

    @Test func oldPoseDoesNotFollowASeparateTrack() throws {
        let bounds = CGRect(x:0.42, y:0.40, width:0.02, height:0.10)
        let subject = TechniqueSubject(boxes:[PlayerBox(time:1,rect:bounds)],manual:nil)
        let ok = TechniqueSnapshot(pose:try skater(0.43),message:"",seconds:1)
        let other = TechniqueSnapshot(pose:try skater(0.46),message:"",seconds:1)
        #expect(subject.visible(ok,at:1,interval:0.03,playing:false) != nil)
        #expect(subject.visible(ok,at:1.06,interval:0.03,playing:true) == nil)
        #expect(subject.visible(other,at:1,interval:0.03,playing:false) == nil)
        let summary = TechniqueSummary(total:4,processed:4,poses:[ok,ok,ok])
        #expect(summary.text.contains("匹配关节 3 帧"))
        #expect(summary.text.contains("左膝角中位数"))
        #expect(!summary.text.contains("右膝角中位数"))
    }
}
