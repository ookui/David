import SwiftUI
import Testing
@testable import David

@Suite("分段 AI 路线与转播镜头")
struct FilmOverlayTests {
    private let route = [CGPoint(x:0.2,y:0.5),CGPoint(x:0.3,y:0.55),CGPoint(x:0.4,y:0.6)]

    @Test func decisionFrameSurvivesMissingIceAndUnusableBackground() {
        let camera = CameraMotion(samples:[])
        for time in [19.99,20.0,20.01] {
            let shown = FilmRoute.video(route,ice:[],anchor:20,at:time,breaks:[],camera:camera,
                                        calibrated:false,project:{ _ in nil })
            #expect(shown == route)
        }
        let future = FilmRoute.video(route,ice:[],anchor:20,at:20.5,breaks:[],camera:camera,
                                     calibrated:false,project:{ _ in nil })
        #expect(future.isEmpty)
        let malformed = FilmRoute.video(route + [CGPoint(x:1.01,y:0.5)],ice:[],anchor:20,at:20,
                                        breaks:[],camera:camera,calibrated:false,project:{ _ in nil })
        #expect(malformed.isEmpty)
    }

    @Test func panMovesTheWholeForecastAndCutStopsIt() throws {
        let camera = CameraMotion(samples:[
            IceZoneSample(time:0,zone:.unknown),
            IceZoneSample(time:0.5,zone:.unknown,cameraShift:CGPoint(x:0.04,y:0.02)),
            IceZoneSample(time:1,zone:.unknown,cameraShift:CGPoint(x:0.04,y:0.02)),
            IceZoneSample(time:1.5,zone:.unknown)
        ])
        func projected(_ t: Double, breaks: [Double] = []) -> [CGPoint] {
            FilmRoute.video(route,ice:[],anchor:0.5,at:t,breaks:breaks,camera:camera,
                            calibrated:false,project:{ _ in nil })
        }
        for t in [0.0, 0.25, 0.75, 1.0] {
            let points = projected(t)
            try #require(points.count == route.count)
            for (p,q) in zip(points,route) {
                #expect(abs(p.x-q.x - (t-0.5)*0.08) < 1e-8)
                #expect(abs(p.y-q.y - (t-0.5)*0.04) < 1e-8)
            }
        }
        #expect(projected(1.5).isEmpty)
        #expect(projected(0.2,breaks:[0.5]).isEmpty)
        #expect(projected(0.8,breaks:[0.7]).isEmpty)
        #expect(projected(0.8,breaks:[0.5]).count == route.count)
    }

    @Test func calibratedRouteCannotJumpOverMissingVertexOrLeakIntoNextPlay() {
        let camera = CameraMotion(samples:[])
        let translated = route.map { CGPoint(x:$0.x+0.1,y:$0.y) }
        func projected(_ t: Double, omitMiddle: Bool) -> [CGPoint] {
            FilmRoute.video(route,ice:translated,anchor:4,at:t,breaks:[],camera:camera,
                            calibrated:true,project:{ omitMiddle && $0 == translated[1] ? nil : $0 })
        }
        #expect(projected(6,omitMiddle:false) == translated)
        #expect(projected(6,omitMiddle:true).isEmpty)
        #expect(projected(10,omitMiddle:false).isEmpty)
    }

    @Test func onePossessionCanIncludeTwoSeparateSkateTracks() throws {
        let p = [CGPoint(x:1,y:5),CGPoint(x:2,y:5),CGPoint(x:90,y:5),CGPoint(x:91,y:5)]
        let trace = try #require(StageTrace(points:p,times:[1,1.1,2.0,2.1],at:1.5,breaks:[2]) { $0 })
        #expect(trace.current == nil)
        #expect(trace.elapsed.currentPoint == p[1])
        var strokes = [CGPoint]()
        trace.whole.forEach { if case .line(let q) = $0 { strokes.append(q) } }
        #expect(strokes == [p[1],p[3]])
    }
}
