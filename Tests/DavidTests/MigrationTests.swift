import Foundation
import Testing
@testable import David

@Suite("资料库升级与观察点")
struct MigrationTests {
    static let legacy = """
    {"version":1,"matches":[
     {"id":"6F1C3B44-0D5E-4E1F-9E0D-3A1E1B2C0001","name":"第一场","date":0,"player":"","team":"红队","number":"88",
      "role":"左翼","focus":"先看传球线","demo":false,"movies":[],
      "clips":[{"id":"6F1C3B44-0D5E-4E1F-9E0D-3A1E1B2C0101","sourceID":"6F1C3B44-0D5E-4E1F-9E0D-3A1E1B2C0901",
                "start":0,"end":10,"boxes":[],"status":"已确认","favorite":true,"topic":"无球接应","role":"",
                "childChoice":"往左滑","coachQuestion":"","coachReply":"再早一步","opportunity":true,"action":true,
                "received":true,"ink":[],"notes":[],"decision":4,"modified":false},
               {"id":"6F1C3B44-0D5E-4E1F-9E0D-3A1E1B2C0102","sourceID":"6F1C3B44-0D5E-4E1F-9E0D-3A1E1B2C0901",
                "start":12,"end":20,"boxes":[],"status":"画面不清","favorite":false,"topic":"滑行与变向","role":"",
                "childChoice":"","coachQuestion":"","coachReply":"","opportunity":false,"action":false,
                "received":false,"ink":[],"notes":[],"modified":false},
               {"id":"6F1C3B44-0D5E-4E1F-9E0D-3A1E1B2C0103","sourceID":"6F1C3B44-0D5E-4E1F-9E0D-3A1E1B2C0901",
                "start":30,"end":40,"boxes":[],"status":"待确认","favorite":false,"topic":"未分类","role":"",
                "childChoice":"","coachQuestion":"","coachReply":"","opportunity":false,"action":false,
                "received":false,"ink":[],"notes":[],"modified":false}]},
     {"id":"6F1C3B44-0D5E-4E1F-9E0D-3A1E1B2C0002","name":"第二场","date":86400,"player":"","team":"红队","number":"88",
      "role":"","focus":"","demo":false,"movies":[],"clips":[]},
     {"id":"6F1C3B44-0D5E-4E1F-9E0D-3A1E1B2C0003","name":"别人","date":86400,"player":"","team":"蓝队","number":"7",
      "role":"","focus":"","demo":false,"movies":[],"clips":[]}]}
    """

    @Test func versionOneBecomesMomentsPlayersAndGoals() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(Self.legacy.utf8).write(to: file)
        let archive = try Archive.read(file)
        #expect(archive.version == Archive.currentVersion)
        let first = try #require(archive.matches.first)
        #expect(first.goal == Goal(topic: .none, criterion: "先看传球线"))
        #expect(first.kind == .game)
        let support = first.clips[0]
        #expect(support.status == .kept && support.favorite)
        let moment = try #require(support.moments.first)
        #expect(support.moments.count == 1 && moment.time == 4 && moment.topic == .support)
        #expect(moment.childChoice == "往左滑" && moment.coachReply == "再早一步")
        #expect(moment.outcome == .done && moment.conclusion == "接到球")
        #expect(first.clips[1].status == .unclear && first.clips[1].moments.first?.topic == .edges)
        #expect(first.clips[2].status == .pending && first.clips[2].moments.isEmpty)
        // Team and number linked the first two sessions in version 1.
        #expect(archive.players.count == 2)
        #expect(first.playerID != nil && first.playerID == archive.matches[1].playerID)
        #expect(archive.matches[2].playerID != first.playerID)
        #expect(archive.player(for: first)?.name == "红队 #88")
        // Saving writes the new format and reads back unchanged.
        try archive.write(file)
        let again = try Archive.read(file)
        #expect(again.players == archive.players)
        #expect(again.matches[0].clips[0].moments == archive.matches[0].clips[0].moments)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("opportunity"))
        #expect(text.contains("\"version\":2"))
    }

    @Test func goalProgressCountsOnlyJudgedMomentsOfTheGoalTopic() {
        let movie = MovieSource(url: URL(fileURLWithPath: "/tmp/m.mov"), duration: 60, label: "整场")
        var game = Match(number: "88", goal: Goal(topic: .support, criterion: "先看传球线"), movies: [movie])
        game.clips = [
            Highlight(sourceID: movie.id, start: 0, end: 10, status: .kept,
                      moments: [Moment(time: 2, topic: .support, outcome: .done), Moment(time: 6, topic: .support, outcome: .missed),
                                Moment(time: 8, topic: .support)]),
            Highlight(sourceID: movie.id, start: 20, end: 30, status: .excluded,
                      moments: [Moment(time: 22, topic: .support, outcome: .done)]),
            Highlight(sourceID: movie.id, start: 40, end: 50, status: .unclear,
                      moments: [Moment(time: 42, topic: .edges, outcome: .done)])
        ]
        let progress = try? #require(game.goalProgress)
        #expect(progress?.done == 1 && progress?.missed == 1 && progress?.judged == 2)
        #expect(game.moments.count == 4)
        #expect(game.clips[0].topicLabel == "无球接应")
        #expect(Topic.edges.technique == .turn && Topic.support.technique == nil)
    }

    @Test @MainActor func markingReusesTheCoveringClipAndNeverConfirms() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(fileURL: directory.appendingPathComponent("matches.json"))
        let movie = MovieSource(url: directory.appendingPathComponent("game.mov"), duration: 60, label: "整场")
        let clip = Highlight(sourceID: movie.id, start: 10, end: 30)
        let game = Match(number: "88", movies: [movie], clips: [clip])
        store.archive.matches = [game]
        store.choose(game, clip: clip)
        store.mark(game, movie, at: 15)
        var current = try #require(store.current)
        #expect(current.clips.count == 1)
        #expect(current.clips[0].moments.map(\.time) == [15])
        #expect(current.clips[0].status == .pending && !current.clips[0].favorite)
        // Marking again at the same instant selects the existing moment.
        store.mark(current, movie, at: 15.1)
        current = try #require(store.current)
        #expect(current.clips[0].moments.count == 1)
        // Outside any clip, marking cuts a new pending clip around the moment.
        store.mark(current, movie, at: 45)
        current = try #require(store.current)
        #expect(current.clips.count == 2)
        let cut = try #require(current.clips.first { $0.id != clip.id })
        #expect(cut.start == 40 && cut.end == 50 && cut.status == .pending && cut.moments.map(\.time) == [45])
        #expect(store.momentID == cut.moments.first?.id)
    }

    @Test @MainActor func playersResolveByNameAndCarryTheNextGoal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(fileURL: directory.appendingPathComponent("matches.json"))
        store.add(MatchDraft(value: Match(name: "一", player: "小明", number: "88"), urls: []), movies: [])
        let first = try #require(store.current)
        let id = try #require(first.playerID)
        store.setNextGoal(Goal(topic: .edges, criterion: "转弯先转头"), for: id)
        store.newGame()
        let draft = try #require(store.editor)
        #expect(draft.value.playerID == id && draft.value.goal.topic == .edges)
        store.add(MatchDraft(value: Match(name: "二", kind: .practice, player: "小明"), urls: []), movies: [])
        #expect(store.current?.playerID == id && store.archive.players.count == 1)
        store.renamePlayer(id, to: "David")
        #expect(store.archive.matches.allSatisfy { $0.player == "David" })
    }
}
