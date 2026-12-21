import CoreMedia
import Foundation
import Testing
@testable import David

/// Optional read-only integration check against a local library. No file paths,
/// roster names, numbers, timestamps or frames are emitted by the test.
@Suite("本机复盘记录复测")
struct LocalReplayTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DAVID_REPLAY_ARCHIVE"] != nil))
    func archivedTrailsStayAttachedToSkates() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["DAVID_REPLAY_ARCHIVE"])
        let url = URL(fileURLWithPath:path)
        let archive = try Archive.decoded(Data(contentsOf:url),at:url)
        var total = 0
        for match in archive.matches where !match.demo {
            for (index,clip) in match.clips.enumerated() {
                var b = clip.board
                guard b.coverage != nil else { continue }
                if ProcessInfo.processInfo.environment["DAVID_REPLAY_MEDIA"] == "1", let media = clip.analysis, media.covers(clip) {
                    let coverage = try await IceZoneDetector.detect(url:media.playbackURL,start:clip.start,end:clip.end)
                    let shifts = coverage.filter { $0.cameraShift != nil }.count
                    print("Camera: \(coverage.count) frames sampled, \(shifts) matched background shifts")
                    b.coverage = IceCoverage(start:clip.start,end:clip.end,samples:coverage)
                }
                let testFilm = ProcessInfo.processInfo.environment["DAVID_REPLAY_FRAMES"] == "1"
                if testFilm, let media = clip.analysis, media.covers(clip) {
                    let from = min(clip.end-1,max(clip.start,clip.boxes.first?.time ?? clip.start))
                    let to = min(clip.end,from+4)
                    let people = try await RinkPlayerDetector.detect(url:media.playbackURL,start:from,end:to,
                        color:match.color,focus:clip.boxes,progress:{ _ in })
                    // Keep this partial, in-memory roster local to the check.
                    b.detected = DetectedPlayers(start:clip.start,end:clip.end,color:match.color,focus:clip.boxes,tokens:people)
                }
                let depth = b.cameraViewport(boxes:clip.boxes,start:clip.start,end:clip.end,color:match.color)
                let timeline = IceTimeline(board:b,depth:depth)
                let raw = b.synchronizedPlay(boxes:clip.boxes,start:clip.start,end:clip.end,color:match.color,imageSpace:true)
                let projected = b.onIce(boxes:clip.boxes,start:clip.start,end:clip.end,color:match.color,timeline:timeline,demo:false)
                let report = StageReport.prepare(play:projected,start:clip.start,end:clip.end,number:match.number,
                                                timeline:timeline,settings:b.review,demo:false,
                                                rawFocus:raw.tokens.first { $0.role == .focus })
                let camera = CameraMotion(samples:timeline.samples)
                let hero = try #require(projected.tokens.first { $0.role == .focus })
                let image = try #require(raw.tokens.first { $0.role == .focus })
                try verifyActionReplay(report, image:image, timeline:timeline, camera:camera) { settings in
                    StageReport.prepare(play:projected,start:clip.start,end:clip.end,number:match.number,
                                        timeline:timeline,settings:settings,demo:false,rawFocus:image)
                }
                if testFilm, let media = clip.analysis, media.covers(clip) {
                    var n = 0, origins = 0
                    for batch in report.batches {
                        let pictures = try await TacticalFrames.images(url:media.playbackURL,times:batch.times,focus:image)
                        let frames = try AIFrame.validate(pictures)
                        #expect(frames.count == batch.times.count)
                        n += frames.count
                        for t in batch.times {
                            if let foot = image.position(at:t,proposed:false)?.point,
                               timeline.map(at:t,continuous:true).projectOnIce(foot) != nil { origins += 1 }
                        }
                    }
                    print("Vision samples: \(n) images, \(origins) on-ice origins, \(report.batches.count) batches")
                    #expect(n > 0 && origins == n)
                }
                let track = ReviewTrack(boxes:clip.boxes)
                var count = 0, misses = 0, links = 0, drawn = 0, polygons = 0
                for t in stride(from:clip.start,through:clip.end,by:1.0/30) {
                    guard hero.position(at:t,proposed:false)?.detected == true else { continue }
                    let map = timeline.map(at:t)
                    let trail = VideoSkateTrail.points(at:t,focus:hero,image:image,camera:camera,
                                                       stage:report.current(at:t),project:map.image)
                    if let p = trail.last {
                        count += 1
                        if trail.count > 1 { drawn += 1 }
                        if let actual = track.foot(at:t) {
                            if hypot(p.x-actual.x,p.y-actual.y) > 1e-5 { misses += 1 }
                        } else { misses += 1 }
                    }
                    if let lines = TeammateLinks.video(play:projected,image:raw,time:t,map:map,size:CGSize(width:1280,height:720)) {
                        links += 1
                        if lines.edges.count >= 3 && lines.order.first == lines.order.last { polygons += 1 }
                        if let p = trail.last {
                            #expect(hypot(p.x*1280-lines.origin.x,p.y*720-lines.origin.y) < 0.01)
                        }
                    }
                }
                let reliable = report.stages.filter(\.reliableIce).count
                print("Replay \(index): \(count) endpoints, \(drawn) trails, \(misses) mismatches, \(links) with teammates, \(polygons) polygons, \(report.stages.count) stages, \(reliable) anchored")
                #expect(misses == 0)
                #expect(report.stages.allSatisfy { $0.reliableIce || $0.options.isEmpty })
                total += count
            }
        }
        #expect(total > 0)
    }

    /// Supply a deterministic, short test arrow to the response parser. Use
    /// the real clip times, camera, and skates. Never save a synthetic reply.
    private func verifyActionReplay(_ report:StageReport, image:RinkToken, timeline:IceTimeline,
                                    camera:CameraMotion, reopen:(ReviewSettings) -> StageReport) throws {
        guard report.isFilm else { return }
        var phases = [FilmPhase]()
        for batch in report.batches {
            let frame = batch.times.count / 2
            let t = batch.times[frame]
            let p = try #require(image.position(at:t,proposed:false)?.point)
            let map = timeline.map(at:t,continuous:true)
            let candidates = [0.03,-0.03].flatMap { d in
                [[Double(p.x)+d, Double(p.y)], [Double(p.x), Double(p.y)+d]]
            }.map { $0.map { $0*100 } }
            let waypoint = try #require(candidates.first { !FilmBatch.validated([$0],from:p,map:map).isEmpty })
            let reply = """
            {"phases":[{"begin":1,"state":"未确认","title":"测试","summary":"复测录像箭头",
            "actions":[{"frame":\(frame+1),"label":"接球","reason":"测试","cue":"测试","route":[\(waypoint)]}]}]}
            """
            phases += try batch.parse(reply,focus:image,timeline:timeline)
        }
        var settings = report.settings
        settings.film = TacticalFilm(key:report.key,model:"test",phases:phases)
        let saved = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ReviewSettings.self,from:saved)
        let restored = reopen(decoded)
        for action in phases.flatMap(\.actions) {
            let t = ShiftDetector.frameTime(action.time).seconds
            let stage = try #require(restored.current(at:t))
            let selected = try #require(stage.action(at:t))
            let shown = FilmRoute.video(selected.video,ice:selected.ice,anchor:selected.time,at:t,breaks:stage.breaks,
                                       camera:camera,calibrated:stage.reliableIce,project:timeline.map(at:t).image)
            #expect(shown == action.video && shown.count == 2)
            #expect(shown.first == image.position(at:action.time,proposed:false)?.point)
        }
        print("Restored frame arrows: \(phases.count)")
    }
}
