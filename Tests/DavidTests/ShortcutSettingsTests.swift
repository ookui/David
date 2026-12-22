import AppKit
import Foundation
import SwiftUI
import Testing
@testable import David

@Suite("自定义快捷键与菜单语言")
@MainActor
struct ShortcutSettingsTests {
    private func key(_ c: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                         context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!
    }
    private func fresh() throws -> (UserDefaults, String) {
        let name = "David.tests." + UUID().uuidString
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    @Test func aChosenKeyReplacesTheStandardOneAndIsKept() throws {
        let (defaults, name) = try fresh()
        defer { defaults.removePersistentDomain(forName: name) }
        let bindings = KeyBindings(defaults)
        bindings.set(KeyCombo("k"), for: DavidCommand.playPause.item)
        #expect(DavidCommand.matching(key("k", 40), bindings) == .playPause)
        #expect(DavidCommand.matching(key(" ", 49), bindings) == nil)
        #expect(bindings.combo(.playPause).shortcut?.key == "k")
        // Read again at the next start.
        #expect(KeyBindings(defaults).combo(.playPause) == KeyCombo("k"))
        // Choosing the standard key again leaves nothing behind.
        bindings.set(DavidCommand.playPause.standard, for: DavidCommand.playPause.item)
        #expect(bindings.isStandard(DavidCommand.playPause.item))
        #expect(defaults.data(forKey: KeyBindings.defaultsKey) == nil)
    }

    @Test func oneKeyNeverRunsTwoCommands() {
        let bindings = KeyBindings(nil), recorder = ShortcutRecorder(bindings)
        // F belongs to favourites: nothing changes until the user agrees.
        recorder.propose(KeyCombo("f"), for: DavidCommand.mark.item)
        #expect(recorder.conflict?.other == DavidCommand.favorite.item)
        #expect(bindings.chosen.isEmpty)
        recorder.resolve()
        #expect(bindings.command(for: KeyCombo("f")) == .mark)
        #expect(bindings.combo(.favorite) == .none && bindings.combo(.favorite).shortcut == nil)
        #expect(DavidCommand.matching(key("m", 46), bindings) == nil)
        bindings.resetAll()
        #expect(bindings.command(for: KeyCombo("f")) == .favorite && bindings.command(for: KeyCombo("m")) == .mark)
    }

    @Test func theMenuShowsANewKeyAtOnce() throws {
        #expect(Set(ShortcutItem.all.map(\.menu)).count == ShortcutItem.all.count)
        let bar = NSMenu(), top = NSMenuItem(title: DavidCommands.menuTitle, action: nil, keyEquivalent: ""), menu = NSMenu(title: DavidCommands.menuTitle)
        bar.addItem(top)
        top.submenu = menu
        // The heading of a section may read like the page of the same name.
        menu.addItem(.sectionHeader(title: ShortcutItem.page(.coach).menu))
        for item in ShortcutItem.all { menu.addItem(withTitle: item.menu, action: nil, keyEquivalent: "") }
        let bindings = KeyBindings(nil)
        bindings.set(KeyCombo("g", [.command, .shift]), for: ShortcutItem.page(.coach))
        bindings.set(.none, for: DavidCommand.playPause.item)
        bindings.apply(to: bar)
        let page = try #require(menu.items.last { $0.title == ShortcutItem.page(.coach).menu })
        #expect(page.keyEquivalent == "g" && page.keyEquivalentModifierMask == [.command, .shift])
        #expect(menu.items[0].keyEquivalent == "")
        #expect(menu.item(withTitle: DavidCommand.playPause.menuTitle)?.keyEquivalent == "")
        #expect(menu.item(withTitle: DavidCommand.forward5.menuTitle)?.keyEquivalent == "\u{F703}")
    }

    @Test func recordingTakesEscapeDeleteAndUnusableKeysApart() {
        let bindings = KeyBindings(nil), recorder = ShortcutRecorder(bindings)
        recorder.start(DavidCommand.draw.item)
        recorder.capture(key("\u{1B}", 53))
        #expect(recorder.recording == nil && bindings.chosen.isEmpty)
        recorder.start(DavidCommand.draw.item)
        recorder.capture(key("\u{7F}", 51))
        #expect(bindings.combo(.draw) == .none)
        // ⌘Q quits. The page commands sit in the menu, ahead of every text field.
        recorder.start(DavidCommand.draw.item)
        recorder.capture(key("q", 12, .command))
        #expect(recorder.problem?.item == "draw" && recorder.recording != nil)
        recorder.start(ShortcutItem.page(.library))
        recorder.capture(key("g", 5))
        #expect(recorder.problem?.item == "page.library")
        recorder.capture(key("g", 5, .command))
        #expect(recorder.recording == nil && bindings.combo(ShortcutItem.page(.library)).label == "⌘G")
        recorder.stop()
    }

    @Test func keysAreWrittenLikeInAMenu() throws {
        #expect(KeyCombo(.space).label == "空格")
        #expect(KeyCombo("k", [.command, .shift, .option, .control]).label == "⌃⌥⇧⌘K")
        #expect(KeyCombo(key("\u{F708}", 96, .function))?.label == "F5")
        #expect(KeyCombo(key("K", 40, .shift)) == KeyCombo("k", .shift))
        let saved = try JSONDecoder().decode(KeyCombo.self, from: JSONEncoder().encode(KeyCombo(.leftArrow, .option)))
        #expect(saved == KeyCombo(.leftArrow, .option))
    }

    @Test func theMenuFollowsTheSystemLanguage() throws {
        #expect(MenuLanguage(["en"]).text("操作", "Actions") == "Actions")
        #expect(MenuLanguage(["zh-Hans"]).text("导入录像", "Import") == "导入录像")
        #expect(MenuLanguage(["zh-Hant"]).text("导入录像", "Import") == "導入錄像")
        // The languages listed in Info.plist decide what the system picks.
        let info = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/Info.plist")
        let plist = try #require(NSDictionary(contentsOf: info))
        let listed = try #require(plist["CFBundleLocalizations"] as? [String])
        func menu(_ system: [String]) -> MenuLanguage { MenuLanguage(Bundle.preferredLocalizations(from: listed, forPreferences: system)) }
        #expect(menu(["en-TW", "zh-Hant-TW"]) == .english)
        #expect(menu(["zh-Hans-CN", "en-CN"]) == .simplified)
        #expect(menu(["zh-Hant-TW", "en-TW"]) == .traditional)
        #expect(menu(["de-DE"]) == .english)
        // The font order for the Chinese windows never changes the menu.
        for system in [["en-TW", "zh-Hant-TW"], ["zh-Hant-TW", "en-TW"], ["zh-Hans-CN"]] {
            #expect(menu(MenuLanguage.languages(system)) == menu(system))
        }
        #expect(MenuLanguage.languages(["en-TW", "zh-Hant-TW"]) == ["en-TW", "zh-Hans", "zh-Hant-TW"])
        // No Chinese is left in the English menu.
        let han = try Regex("[\u{4E00}-\u{9FFF}]")
        for item in ShortcutItem.all where MenuLanguage.current == .english { #expect(!item.menu.contains(han), "\(item.menu)") }
        #expect(SectionID.allCases.allSatisfy { !$0.menuTitle(.english).contains(han) })
    }

    @Test func theLanguageChoiceIsKeptWhereMacOSLooksForIt() throws {
        let (defaults, name) = try fresh()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(AppLanguage.saved(defaults, domain: name) == .system)
        for choice in [AppLanguage.english, .chinese] {
            choice.save(defaults)
            #expect(AppLanguage.saved(defaults, domain: name) == choice)
            let start = try #require(defaults.persistentDomain(forName: name)?["AppleLanguages"] as? [String])
            #expect(MenuLanguage(Bundle.preferredLocalizations(from: ["en", "zh-Hans", "zh-Hant"], forPreferences: start)) == (choice == .english ? .english : .simplified))
        }
        AppLanguage.system.save(defaults)
        #expect(AppLanguage.saved(defaults, domain: name) == .system)
    }

    /// The English text covers the settings and takes the same values.
    @Test func everyEnglishTextFitsItsChineseKey() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/menu-en.strings")
        let table = try #require(NSDictionary(contentsOf: file) as? [String: String])
        let han = try Regex("[\u{4E00}-\u{9FFF}]"), value = try Regex("%(?:\\d+\\$)?(?:lld|@|d)"), place = try Regex("\\d+\\$")
        func values(_ text: String) -> [String] { text.matches(of: value).map { String(text[$0.range]).replacing(place, with: "") }.sorted() }
        for (key, text) in table {
            #expect(!text.contains(han), "\(key)")
            #expect(values(key) == values(text), "\(key)")
        }
        // Every text of the settings has an entry.
        let source = file.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/David")
        let literal = try Regex("L\\(\"((?:[^\"\\\\]|\\\\.)*)\"\\)")
        for name in ["Settings/DavidSettingsView", "Settings/AppLanguage", "Shortcuts/ShortcutSettings", "Shortcuts/Shortcuts", "Shortcuts/KeyBindings", "AI/AISettingsView"] {
            let code = try String(contentsOf: source.appendingPathComponent(name + ".swift"), encoding: .utf8)
            for match in code.matches(of: literal) {
                let text = String(code[match.range].dropFirst(3).dropLast(2))
                if !text.contains("\\(") { #expect(table[text] != nil, "\(text)") }
            }
        }
    }
}
