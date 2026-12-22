import Foundation
import AppKit
import Testing
@testable import David

@Suite("同一场比赛的多段录像")
struct GroupingTests {
    private func session(_ name: String, label: String, day: Double, clips: Int = 1) -> Match {
        let movie = MovieSource(url: URL(fileURLWithPath: "/tmp/\(name).mov"), duration: 600, label: label)
        var g = Match(name: name, number: "88", movies: [movie])
        g.date = Date(timeIntervalSince1970: 1_760_000_000 + day * 3600)
        g.clips = (0..<clips).map { i in
            var c = Highlight(sourceID: movie.id, start: Double(i) * 20, end: Double(i) * 20 + 10)
            c.status = .kept
            return c
        }
        return g
    }

    @Test @MainActor func periodsMergeIntoOneGameAndKeepTheirRecords() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LibraryStore(fileURL: file)
        let p1 = session("IMG_1", label: "整场", day: 0, clips: 2)
        let p2 = session("IMG_2", label: "整场", day: 0.5)
        var p3 = session("IMG_3", label: "客场第三节", day: 1)
        p3.clips[0].favorite = true
        store.archive.matches = [p3, p2, p1]
        store.choose(p2)
        store.merge([p1.id, p2.id, p3.id], name: "联赛 vs 羊城闪电")
        #expect(store.archive.matches.count == 1)
        let game = try #require(store.archive.matches.first)
        #expect(game.id == p1.id && game.name == "联赛 vs 羊城闪电")
        #expect(game.movies.map(\.label) == ["第一节", "第二节", "客场第三节"])
        #expect(game.clips.count == 4 && game.clips.contains { $0.favorite })
        #expect(Set(game.clips.map(\.sourceID)) == Set(game.movies.map(\.id)))
        #expect(game.date == p1.date)
        #expect(store.current?.id == game.id)

        store.split(game.id, movie: game.movies[1].id)
        #expect(store.archive.matches.count == 2)
        let rest = try #require(store.archive.matches.first { $0.id == game.id })
        #expect(rest.movies.map(\.label) == ["第一节", "客场第三节"])
        #expect(rest.clips.count == 3)
        let single = try #require(store.archive.matches.first { $0.id != game.id })
        #expect(single.movies.map(\.label) == ["整场"] && single.clips.count == 1)
        #expect(single.name.hasSuffix("第二节"))
    }

    @Test func defaultLabelsFollowPlayOrder() {
        func movies(_ labels: [String]) -> [MovieSource] {
            labels.map { MovieSource(url: URL(fileURLWithPath: "/tmp/x.mov"), duration: 1, label: $0) }
        }
        #expect(LibraryStore.relabel(movies(["整场", "整场", "整场", "整场"]), kind: .game).map(\.label) == ["第一节", "第二节", "第三节", "加时"])
        #expect(LibraryStore.relabel(movies(["整段", "整段"]), kind: .practice).map(\.label) == ["录像 1", "录像 2"])
        #expect(LibraryStore.relabel(movies(["第三节"]), kind: .game).map(\.label) == ["整场"])
        #expect(LibraryStore.relabel(movies(["热身", "整场"]), kind: .game).map(\.label) == ["热身", "第二节"])
    }

    @Test @MainActor func everyCommandHasAUniqueKey() {
        var seen = Set<String>()
        for command in DavidCommand.allCases {
            #expect(seen.insert(command.standard.label).inserted, "重复的快捷键 \(command.standard.label)")
            #expect(!command.title.isEmpty)
        }
        #expect(Set(ShortcutItem.all.map(\.standard)).count == ShortcutItem.all.count)
        #expect(Set(ShortcutItem.all.map(\.id)).count == ShortcutItem.all.count)
        #expect(ShortcutItem.all.allSatisfy { KeyBindings.problem($0.standard, for: $0) == nil })
        let owner = "test"
        Shortcuts.shared.install(owner, [.playPause: {}, .nextStage: {}])
        #expect(Shortcuts.shared.available.isSuperset(of: [.playPause, .nextStage]))
        Shortcuts.shared.remove(owner)
        #expect(!Shortcuts.shared.available.contains(.nextStage))
    }
}

@Suite("快捷键与文字输入")
@MainActor
struct ShortcutTypingTests {
    private func key(_ character: String, code: UInt16, window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: character,
                         charactersIgnoringModifiers: character, isARepeat: false, keyCode: code)!
    }

    @Test func keysTypedIntoATextFieldStayText() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        window.contentView?.addSubview(field)
        let center = Shortcuts.shared
        center.mainWindow = window
        var fired: [DavidCommand] = []
        center.install("typing-test", [.playPause: { fired.append(.playPause) }, .askAI: { fired.append(.askAI) }])
        defer { center.remove("typing-test"); center.mainWindow = nil }

        // Not editing: the key runs the command.
        window.makeFirstResponder(window.contentView)
        center.run(.playPause, event: key(" ", code: 49, window: window), keyWindow: window)
        #expect(fired == [.playPause])

        // Editing: the same keys go into the text instead.
        #expect(window.makeFirstResponder(field))
        let editor = try #require(window.firstResponder as? NSTextView)
        center.run(.askAI, event: key("a", code: 0, window: window), keyWindow: window)
        center.run(.playPause, event: key(" ", code: 49, window: window), keyWindow: window)
        center.run(.askAI, event: key("a", code: 0, window: window), keyWindow: window)
        #expect(fired == [.playPause])
        #expect(editor.string == "a a")

        // Another window (a sheet, Settings) has the keyboard: hand the key back.
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        center.run(.playPause, event: key(" ", code: 49, window: other), keyWindow: other)
        #expect(fired == [.playPause])
        // Chosen from the menu with the mouse: no key event, the command runs.
        center.run(.askAI, event: nil, keyWindow: window)
        #expect(fired == [.playPause, .askAI])
    }
}

@Suite("快捷键识别")
@MainActor
struct ShortcutMatchingTests {
    private func key(_ c: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!
    }
    @Test func keysMapToTheirCommands() {
        #expect(DavidCommand.matching(key(" ", 49), KeyBindings(nil)) == .playPause)
        #expect(DavidCommand.matching(key("\t", 48), KeyBindings(nil)) == .nextStage)
        #expect(DavidCommand.matching(key("\u{19}", 48, .shift), KeyBindings(nil)) == .previousStage)
        #expect(DavidCommand.matching(key("\u{F702}", 123, [.numericPad, .function]), KeyBindings(nil)) == .frameBack)
        #expect(DavidCommand.matching(key("\u{F703}", 124, [.shift, .numericPad, .function]), KeyBindings(nil)) == .forward5)
        #expect(DavidCommand.matching(key("\r", 36), KeyBindings(nil)) == .confirmNext)
        #expect(DavidCommand.matching(key("2", 19), KeyBindings(nil)) == .unclear)
        #expect(DavidCommand.matching(key("P", 35, .shift), KeyBindings(nil)) == nil)
        #expect(DavidCommand.matching(key("p", 35), KeyBindings(nil)) == .playThrough)
        #expect(DavidCommand.matching(key("[", 33, .command), KeyBindings(nil)) == .previousClip)
        #expect(DavidCommand.matching(key("b", 11, .command), KeyBindings(nil)) == .toggleBoard)
        #expect(DavidCommand.matching(key("b", 11), KeyBindings(nil)) == nil)
        #expect(DavidCommand.matching(key("x", 7), KeyBindings(nil)) == nil)
    }
}
