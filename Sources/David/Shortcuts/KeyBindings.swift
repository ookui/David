import SwiftUI
import AppKit

/// A key with its modifiers, as saved in the preferences.
struct KeyCombo: Codable, Hashable {
    /// The character SwiftUI and AppKit use for the key, in lower case.
    /// Empty when the user removed the shortcut.
    var key: String
    /// Raw value of `EventModifiers`, limited to ⇧⌃⌥⌘.
    var flags: Int

    static let none = KeyCombo(key: "", flags: 0)
    static let modifiers: EventModifiers = [.shift, .control, .option, .command]

    private init(key: String, flags: Int) { self.key = key; self.flags = flags }
    init(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) {
        self.init(key: String(key.character).lowercased(), flags: modifiers.intersection(Self.modifiers).rawValue)
    }

    var modifiers: EventModifiers { EventModifiers(rawValue: flags) }
    var shortcut: KeyboardShortcut? {
        key.first.map { KeyboardShortcut(KeyEquivalent($0), modifiers: modifiers) }
    }

    private static let special: [UInt16: Character] = [
        49: " ", 48: "\t", 36: "\r", 76: "\r", 51: "\u{8}", 117: "\u{F728}", 53: "\u{1B}",
        123: "\u{F702}", 124: "\u{F703}", 126: "\u{F700}", 125: "\u{F701}",
        115: "\u{F729}", 119: "\u{F72B}", 116: "\u{F72C}", 121: "\u{F72D}",
        122: "\u{F704}", 120: "\u{F705}", 99: "\u{F706}", 118: "\u{F707}", 96: "\u{F708}", 97: "\u{F709}",
        98: "\u{F70A}", 100: "\u{F70B}", 101: "\u{F70C}", 109: "\u{F70D}", 103: "\u{F70E}", 111: "\u{F70F}"]

    /// The key press as it would be written in a menu.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        if let character = Self.special[event.keyCode] {
            self.init(KeyEquivalent(character), EventModifiers(flags))
            return
        }
        // Shift changes a symbol or digit into another one: ⇧1 is not "!".
        let plain = flags.contains(.shift) ? event.characters(byApplyingModifiers: []) : nil
        guard let character = (plain.flatMap { $0.isEmpty ? nil : $0 } ?? event.charactersIgnoringModifiers)?.lowercased().first,
              !character.isWhitespace, character.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else { return nil }
        self.init(KeyEquivalent(character), EventModifiers(flags))
    }

    /// Written the way the menu shows it, for the pages and for the settings.
    var label: String { label(space: "空格") }
    var menuLabel: String { label(space: L("空格")) }
    private func label(space: String) -> String {
        guard let character = key.first else { return "" }
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        switch character {
        case " ": text += space
        case "\t": text += "Tab"
        case "\r": text += "↩"
        case "\u{8}": text += "⌫"
        case "\u{F728}": text += "⌦"
        case "\u{1B}": text += "Esc"
        case "\u{F702}": text += "←"
        case "\u{F703}": text += "→"
        case "\u{F700}": text += "↑"
        case "\u{F701}": text += "↓"
        case "\u{F729}": text += "↖"
        case "\u{F72B}": text += "↘"
        case "\u{F72C}": text += "⇞"
        case "\u{F72D}": text += "⇟"
        case "\u{F704}"..."\u{F70F}": text += "F\(Int(character.unicodeScalars.first!.value) - 0xF703)"
        default: text += key.uppercased()
        }
        return text
    }
}

/// One line of the shortcut settings and of the "操作" menu.
struct ShortcutItem: Identifiable, Hashable {
    let id: String
    /// Name in the settings, and the text of the menu item.
    let title: String, menu: String
    let standard: KeyCombo
    /// These run through the menu only, which looks at a key before a text
    /// field does. A plain letter would make typing impossible.
    var needsCommand = false

    struct Group: Identifiable { let id: String; let title: String; let items: [ShortcutItem] }

    static let importVideo = ShortcutItem(id: "app.import", title: MenuLanguage.current.text("导入比赛或训练录像", "Import Game or Practice Video"),
                                          menu: MenuLanguage.current.text("导入比赛或训练录像…", "Import Game or Practice Video…"),
                                          standard: KeyCombo("o", .command), needsCommand: true)
    static let exportReplay = ShortcutItem(id: "app.export", title: MenuLanguage.current.text("导出个人回放", "Export Player Replay"),
                                           menu: MenuLanguage.current.text("导出个人回放…", "Export Player Replay…"),
                                           standard: KeyCombo("e", .command), needsCommand: true)
    static let overview = ShortcutItem(id: "app.shortcuts", title: MenuLanguage.current.text("快捷键一览", "Keyboard Shortcuts"),
                                       menu: MenuLanguage.current.text("快捷键一览", "Keyboard Shortcuts"),
                                       standard: KeyCombo("/", .command), needsCommand: true)
    static func page(_ s: SectionID) -> ShortcutItem { pages[SectionID.allCases.firstIndex(of: s)!] }
    static let pages: [ShortcutItem] = SectionID.allCases.enumerated().map { i, s in
        ShortcutItem(id: "page.\(s)", title: s.menuTitle(MenuLanguage.current), menu: s.menuTitle(MenuLanguage.current),
                     standard: KeyCombo(KeyEquivalent(Character(String(i + 1))), .command), needsCommand: true)
    }
    static let groups: [Group] = [Group(id: "app", title: L("导入与导出"), items: [importVideo, exportReplay, overview]),
                                  Group(id: "pages", title: L("页面"), items: pages)]
        + DavidCommand.Group.allCases.map { group in
            Group(id: group.rawValue, title: group.menuTitle, items: DavidCommand.allCases.filter { $0.group == group }.map(\.item))
        }
    static let all = groups.flatMap(\.items)
}

extension SectionID {
    func menuTitle(_ language: MenuLanguage) -> String {
        let english = switch self {
        case .library: "Library"
        case .growth: "Growth Record"
        case .source: "Source Video & Recognition"
        case .review: "Clip Review"
        case .track: "Clip Review – Fix Track"
        case .coach: "Tactical Review"
        case .simulate: "Tactical Review – Simulation"
        case .technique: "Technique Review"
        case .summary: "Game Summary"
        }
        return language.text(title, english)
    }
}

/// The key of every command: the standard one unless the user chose another.
@MainActor
final class KeyBindings: ObservableObject {
    static let shared = KeyBindings(.standard)
    static let defaultsKey = "David.shortcuts"
    @Published private(set) var chosen: [String: KeyCombo]
    private let defaults: UserDefaults?

    init(_ defaults: UserDefaults?) {
        self.defaults = defaults
        let saved = defaults?.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode([String: KeyCombo].self, from: $0) } ?? [:]
        chosen = saved.filter { id, _ in ShortcutItem.all.contains { $0.id == id } }
    }

    func combo(_ item: ShortcutItem) -> KeyCombo { chosen[item.id] ?? item.standard }
    func combo(_ command: DavidCommand) -> KeyCombo { combo(command.item) }
    func isStandard(_ item: ShortcutItem) -> Bool { chosen[item.id] == nil }

    func command(for combo: KeyCombo) -> DavidCommand? {
        guard combo != .none else { return nil }
        return DavidCommand.allCases.first { self.combo($0) == combo }
    }

    /// Who uses this key already.
    func owner(of combo: KeyCombo, except item: ShortcutItem) -> ShortcutItem? {
        guard combo != .none else { return nil }
        return ShortcutItem.all.first { $0.id != item.id && self.combo($0) == combo }
    }

    /// Gives the key to `item`. Whoever had it is left without one.
    func set(_ combo: KeyCombo, for item: ShortcutItem) {
        var next = chosen
        if let other = owner(of: combo, except: item) { next[other.id] = KeyCombo.none }
        next[item.id] = combo == item.standard ? nil : combo
        chosen = next
        save()
    }

    func resetAll() {
        chosen = [:]
        save()
    }

    /// Write the current keys into the menu bar.
    func apply(to menu: NSMenu?) {
        guard let items = menu?.items.first(where: { $0.title == DavidCommands.menuTitle || $0.submenu?.title == DavidCommands.menuTitle })?
            .submenu?.items.filter({ !$0.isSectionHeader && !$0.isSeparatorItem }) else { return }
        for item in ShortcutItem.all {
            guard let line = items.first(where: { $0.title == item.menu }) else { continue }
            let combo = combo(item)
            line.keyEquivalent = combo.key
            line.keyEquivalentModifierMask = NSEvent.ModifierFlags(combo.modifiers)
        }
    }

    private func save() {
        guard let defaults else { return }
        if chosen.isEmpty { defaults.removeObject(forKey: Self.defaultsKey) }
        else if let data = try? JSONEncoder().encode(chosen) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    /// Why this key cannot be used for `item`, or nil.
    static func problem(_ combo: KeyCombo, for item: ShortcutItem) -> String? {
        if item.needsCommand, combo.modifiers.isDisjoint(with: [.command, .control]) {
            return L("这一项要包含 ⌘ 或 ⌃，否则打字时会误触发。")
        }
        if system.contains(combo) { return L("\(combo.menuLabel) 由系统使用，请换一个。") }
        return nil
    }

    /// Keys of the standard menus and of macOS.
    private static let system: Set<KeyCombo> = {
        var all = Set("qwmhacvxz,`".map { KeyCombo(KeyEquivalent($0), .command) })
        all.formUnion("345z`".map { KeyCombo(KeyEquivalent($0), [.command, .shift]) })
        all.formUnion("hwm".map { KeyCombo(KeyEquivalent($0), [.command, .option]) })
        all.formUnion("fsq ".map { KeyCombo(KeyEquivalent($0), [.command, .control]) })
        all.formUnion([KeyCombo(.space, .command), KeyCombo(.space, .control), KeyCombo(.space, [.command, .option]),
                       KeyCombo(.tab, .command), KeyCombo(.tab, [.command, .shift])])
        return all
    }()
}

extension NSEvent.ModifierFlags {
    init(_ modifiers: EventModifiers) {
        self = []
        if modifiers.contains(.shift) { insert(.shift) }
        if modifiers.contains(.command) { insert(.command) }
        if modifiers.contains(.option) { insert(.option) }
        if modifiers.contains(.control) { insert(.control) }
    }
}

/// A tooltip that ends with the current key of the command.
private struct KeyHelp: ViewModifier {
    @ObservedObject private var bindings = KeyBindings.shared
    let text: String
    let item: ShortcutItem
    func body(content: Content) -> some View {
        let label = bindings.combo(item).label
        content.help(label.isEmpty ? text : text + "  " + label)
    }
}

extension View {
    func help(_ text: String, key item: ShortcutItem) -> some View { modifier(KeyHelp(text: text, item: item)) }
    @ViewBuilder func help(_ text: String, key command: DavidCommand?) -> some View {
        if let command { help(text, key: command.item) } else { help(text) }
    }
}
