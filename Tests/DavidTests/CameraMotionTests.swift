import Foundation
import Testing
@testable import David

@Suite("镜头平移与冰刀轨迹")
struct CameraMotionTests {
    private func frame(dx: Int = 0, dy: Int = 0, zoom: Double = 1,
                       seed: UInt64 = 1, occluded: Bool = false) -> CameraBackground {
        var state = seed
        var source = [UInt8](repeating: 0, count: 160*90)
        for i in source.indices {
            state = state &* 6364136223846793005 &+ 1
            source[i] = UInt8(state >> 56)
        }
        var pixels = [UInt8](repeating: 0, count: 4*160*90)
        for y in 0..<90 {
            for x in 0..<160 {
                let a = Int((80 + Double(x - 80 - dx)/zoom).rounded())
                let b = Int((45 + Double(y - 45 - dy)/zoom).rounded())
                guard (0..<160).contains(a), (0..<90).contains(b) else { continue }
                if occluded && ((55...82).contains(x) || y > 40) { continue }
                for channel in 0...2 { pixels[4*(160*y+x)+channel] = source[b*160+a] }
            }
        }
        return CameraBackground(width:160,height:90,rgba:pixels)
    }

    @Test func pansFollowStationaryFeaturesDespiteForegroundOcclusion() throws {
        let first = frame()
        let shift = try #require(frame(dx:-12,dy:4,occluded:true).shift(from:first))
        #expect(abs(shift.x * 160 + 12) < 0.1)
        #expect(abs(shift.y * 90 - 4) < 0.1)
        let still = try #require(first.shift(from:first))
        #expect(hypot(still.x,still.y) < 0.001)
    }

    @Test func cutsZoomAndFeaturelessIceAreNotTranslation() {
        let first = frame()
        let blank = CameraBackground(width:160,height:90,rgba:[UInt8](repeating:191,count:160*90*4))
        #expect(frame(seed:85).shift(from:first) == nil)
        #expect(frame(zoom:1.25).shift(from:first) == nil)
        #expect(blank.shift(from:blank) == nil)
    }

    @Test func useOnlyContinuousMotionAtOriginalPresentationTimes() throws {
        let pan = CGPoint(x:0.04,y:-0.02)
        let samples = [
            IceZoneSample(time:1,zone:.unknown),
            IceZoneSample(time:1.5,zone:.unknown,cameraShift:pan),
            IceZoneSample(time:1.9,zone:.unknown,cameraShift:pan),
            IceZoneSample(time:2.4,zone:.unknown),
            IceZoneSample(time:2.9,zone:.unknown,cameraShift:pan),
            IceZoneSample(time:4.2,zone:.unknown,cameraShift:pan)
        ]
        let camera = CameraMotion(samples:samples)
        let d = try #require(camera.shift(from:1.25,to:1.7))
        #expect(abs(d.x-pan.x) < 1e-6 && abs(d.y-pan.y) < 1e-6)
        #expect(camera.shift(from:1.5,to:1) == CGPoint(x:-pan.x,y:-pan.y))
        #expect(camera.shift(from:1.5,to:2.9) == nil)
        #expect(camera.shift(from:1.9,to:2.0) == nil)
        #expect(camera.shift(from:2.4,to:2.9) == pan)
        #expect(camera.shift(from:2.9,to:4.2) == nil)
        #expect(camera.shift(from:1,to:0.9) == nil)
        #expect(camera.shift(from:4.2,to:4.21) == nil)
        #expect(camera.shift(from:1.9,to:1.9) == .zero)
        #expect(camera.shift(from:Double.nan,to:1.0) == nil)
    }

    @Test func legacySamplesAndLandmarkVotingPreserveMotionValidity() throws {
        let legacy = Data(#"{"time":0.0,"zone":"left","confidence":0.9}"#.utf8)
        let initial = try JSONDecoder().decode(IceZoneSample.self,from:legacy)
        #expect(initial.cameraShift == nil)
        let pan = CGPoint(x:0.04,y:-0.02)
        let middle = IceZoneSample(time:0.5,zone:.right,confidence:0.45,cameraShift:pan)
        let next = IceZoneSample(time:1,zone:.left,cameraShift:pan)
        let values = IceZoneDetector.stabilized([initial,middle,next])
        #expect(values[1].zone == .left && values[1].cameraShift == pan)
        #expect(try JSONDecoder().decode([IceZoneSample].self,from:JSONEncoder().encode(values)) == values)
    }
}
