import SwiftUI
import AppKit

/// Every keyboard command in David. The menu bar "操作" menu, the shortcut
/// overview and the pages all read this one table.
enum DavidCommand: String, CaseIterable, Identifiable {
    case playPause, frameBack, frameForward, back5, forward5, slower, faster
    case previousStage, nextStage, playThrough, toggleBoard
    case mark, askAI, boxSelect, draw, markers
    case setStart, setEnd
    case isPlayer, unclear, notPlayer, pending, confirmNext, nextPending
    case previousClip, nextClip, favorite

    var id: String { rawValue }

    enum Group: String, CaseIterable {
        case playback = "播放", tactics = "战术复盘", tools = "画面工具", clip = "剪辑", review = "片段核验", clips = "片段"
    }

    var group: Group {
        switch self {
        case .playPause, .frameBack, .frameForward, .back5, .forward5, .slower, .faster: .playback
        case .previousStage, .nextStage, .playThrough, .toggleBoard: .tactics
        case .mark, .askAI, .boxSelect, .draw, .markers: .tools
        case .setStart, .setEnd: .clip
        case .isPlayer, .unclear, .notPlayer, .pending, .confirmNext, .nextPending: .review
        case .previousClip, .nextClip, .favorite: .clips
        }
    }

    var title: String {
        switch self {
        case .playPause: "播放 / 暂停"
        case .frameBack: "后退一帧"
        case .frameForward: "前进一帧"
        case .back5: "后退 5 秒"
        case .forward5: "前进 5 秒"
        case .slower: "减慢播放"
        case .faster: "加快播放"
        case .previousStage: "上一阶段"
        case .nextStage: "下一阶段"
        case .playThrough: "连续播放（不在段尾暂停）"
        case .toggleBoard: "切换录像 / 白板"
        case .mark: "在此刻标记观察点"
        case .askAI: "暂停并向 AI 提问"
        case .boxSelect: "框选球员并追踪"
        case .draw: "画线 / 箭头"
        case .markers: "显示 / 隐藏号码和脚下圆圈"
        case .setStart: "设为起点"
        case .setEnd: "设为终点"
        case .isPlayer: "标为“是本人”"
        case .unclear: "标为“看不清”"
        case .notPlayer: "标为“非本人”"
        case .pending: "恢复“待核验”"
        case .confirmNext: "是本人，下一段"
        case .nextPending: "下一段待核验"
        case .previousClip: "上一个片段"
        case .nextClip: "下一个片段"
        case .favorite: "收藏 / 取消收藏片段"
        }
    }

    var key: KeyEquivalent {
        switch self {
        case .playPause: .space
        case .frameBack, .back5: .leftArrow
        case .frameForward, .forward5: .rightArrow
        case .slower: "-"
        case .faster: "="
        case .previousStage, .nextStage: .tab
        case .playThrough: "p"
        case .toggleBoard: "b"
        case .mark: "m"
        case .askAI: "a"
        case .boxSelect: "s"
        case .draw: "d"
        case .markers: "h"
        case .setStart: "i"
        case .setEnd: "o"
        case .isPlayer: "1"
        case .unclear: "2"
        case .notPlayer: "3"
        case .pending: "0"
        case .confirmNext: .return
        case .nextPending: "n"
        case .previousClip: "["
        case .nextClip: "]"
        case .favorite: "f"
        }
    }

    var modifiers: EventModifiers {
        switch self {
        case .back5, .forward5, .previousStage: .shift
        case .toggleBoard, .previousClip, .nextClip: .command
        default: []
        }
    }

    /// The command a key press stands for, if any.
    static func matching(_ event: NSEvent) -> DavidCommand? {
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        let key: KeyEquivalent?
        switch event.keyCode {
        case 49: key = .space
        case 48: key = .tab
        case 123: key = .leftArrow
        case 124: key = .rightArrow
        case 36, 76: key = .return
        default:
            key = (event.charactersIgnoringModifiers?.lowercased().first).map { KeyEquivalent($0) }
        }
        guard let key else { return nil }
        return allCases.first { command in
            command.key == key && EventModifiers(flags) == command.modifiers
        }
    }

    /// How the key is written in the overview, the way the menu shows it.
    var keyLabel: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        switch key {
        case .space: text += "空格"
        case .leftArrow: text += "←"
        case .rightArrow: text += "→"
        case .tab: text += "Tab"
        case .return: text += "↩"
        default: text += String(key.character).uppercased()
        }
        return text
    }
}

extension EventModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        var value: EventModifiers = []
        if flags.contains(.shift) { value.insert(.shift) }
        if flags.contains(.command) { value.insert(.command) }
        if flags.contains(.option) { value.insert(.option) }
        if flags.contains(.control) { value.insert(.control) }
        self = value
    }
}

/// Pages install the commands they can perform while they are on screen.
/// The most recently installed page wins, so a page can override a player
/// it contains. Menu items without a handler are disabled.
@MainActor
final class Shortcuts: ObservableObject {
    static let shared = Shortcuts()
    @Published private(set) var available: Set<DavidCommand> = []
    weak var mainWindow: NSWindow?

    /// The David window (SwiftUI names it after the scene id "home"), as
    /// opposed to Settings, the shortcut overview or a sheet.
    func isMain(_ window: NSWindow) -> Bool {
        if let mainWindow { return window === mainWindow }
        if window.identifier?.rawValue.hasPrefix("home") == true { mainWindow = window; return true }
        return false
    }
    private var layers: [(owner: String, actions: [DavidCommand: () -> Void])] = []

    private var monitors: [Any] = []

    /// SwiftUI gives a text field the keyboard when a page opens and keeps it
    /// there when the user clicks the video or a button. While a text field
    /// holds the keyboard, keys belong to it, so the shortcuts look dead.
    /// End editing on a click outside any text field, and on Esc.
    func startMonitoring() {
        guard monitors.isEmpty else { return }
        if let down = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { event in
            Shortcuts.shared.endEditingIfOutside(event)
            return event
        }) { monitors.append(down) }
        // Keys reach the focused control before the menu: Tab moves the focus
        // ring and Space presses a button. Run our commands first, unless the
        // user is typing or a dialog or another window has the keyboard.
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { event in
            Shortcuts.shared.handle(event) ? nil : event
        }) { monitors.append(keys) }
    }

    /// True when the key press was a command and has been performed.
    func handle(_ event: NSEvent) -> Bool {
        if ProcessInfo.processInfo.environment["DAVID_KEYS"] != nil || UserDefaults.standard.bool(forKey: "David.debugKeys") {
            NSLog("DAVIDKEY code=%d window=%@ main=%@ key=%d responder=%@ match=%@ available=%@",
                  event.keyCode, String(describing: event.window), String(describing: mainWindow),
                  event.window?.isKeyWindow == true ? 1 : 0, String(describing: event.window?.firstResponder),
                  String(describing: DavidCommand.matching(event)), available.map(\.rawValue).sorted().joined(separator: ","))
        }
        guard let window = event.window, isMain(window), window.isKeyWindow,
              window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        if window.firstResponder is NSText {
            if event.keyCode == 53 { window.makeFirstResponder(nil); return true }   // Esc ends typing
            return false
        }
        guard let command = DavidCommand.matching(event), available.contains(command) else { return false }
        perform(command)
        return true
    }

    private func perform(_ command: DavidCommand) {
        for layer in layers.reversed() {
            if let action = layer.actions[command] { action(); return }
        }
    }

    private func endEditingIfOutside(_ event: NSEvent) {
        guard let window = event.window, isMain(window), window.firstResponder is NSText,
              let frame = window.contentView?.superview ?? window.contentView else { return }
        var view = frame.hitTest(event.locationInWindow)
        while let current = view {
            if current is NSTextField || current is NSText { return }
            view = current.superview
        }
        window.makeFirstResponder(nil)
    }

    /// After a page or clip opens, take the keyboard back from a text field
    /// that SwiftUI focused on its own.
    func endEditingSoon() {
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let window = Shortcuts.shared.mainWindow ?? NSApp.windows.first(where: { Shortcuts.shared.isMain($0) }),
                      window.attachedSheet == nil,
                      window.firstResponder is NSText else { return }
                window.makeFirstResponder(nil)
            }
        }
    }

    func install(_ owner: String, _ actions: [DavidCommand: () -> Void]) {
        layers.removeAll { $0.owner == owner }
        layers.append((owner, actions))
        publish()
    }

    func remove(_ owner: String) {
        layers.removeAll { $0.owner == owner }
        publish()
    }

    private func publish() {
        let next = Set(layers.flatMap { $0.actions.keys })
        if next != available { available = next }
    }

    func run(_ command: DavidCommand) {
        run(command, event: NSApp.currentEvent, keyWindow: NSApp.keyWindow)
    }

    func run(_ command: DavidCommand, event: NSEvent?, keyWindow: NSWindow?) {
        // A typed space, Tab or letter belongs to the text being edited, and
        // Return belongs to a dialog's default button. Hand those back.
        if let event, event.type == .keyDown, let window = keyWindow,
           window.firstResponder is NSText || !isMain(window) || window.attachedSheet != nil {
            if !window.performKeyEquivalent(with: event) { window.firstResponder?.keyDown(with: event) }
            return
        }
        perform(command)
    }
}

extension View {
    /// Install `actions` while this view is on screen. Handlers are rebuilt
    /// whenever `refresh` changes, so they always see the current values.
    func shortcuts<Key: Equatable>(_ owner: String, refresh: Key, _ actions: @escaping () -> [DavidCommand: () -> Void]) -> some View {
        self
            .onAppear { Shortcuts.shared.install(owner, actions()); Shortcuts.shared.endEditingSoon() }
            .onChange(of: refresh) { _, _ in Shortcuts.shared.install(owner, actions()) }
            .onDisappear { Shortcuts.shared.remove(owner) }
    }
}

/// Remembers the main window so commands know when another window, a sheet
/// or the Settings window has the keyboard.
struct MainWindowReader: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            Shortcuts.shared.mainWindow = window
            Shortcuts.shared.startMonitoring()
            Shortcuts.shared.endEditingSoon()
        }
    }
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// The overview window: every command, grouped, with its key.
struct ShortcutOverview: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("快捷键").font(.title2.bold())
                Text("所有快捷键也在菜单栏“操作”菜单中。在文字框里输入时，空格、字母和 Tab 照常输入文字。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                section("页面", rows: SectionID.allCases.enumerated().map { ($0.element.title, "⌘\($0.offset + 1)") }
                    + [("导入录像", "⌘O"), ("导出个人回放", "⌘E"), ("快捷键一览", "⌘/")])
                ForEach(DavidCommand.Group.allCases, id: \.self) { group in
                    section(group.rawValue, rows: DavidCommand.allCases.filter { $0.group == group }.map { ($0.title, $0.keyLabel) })
                }
            }
            .padding(24)
        }
        .frame(width: 420, height: 640)
    }

    private func section(_ title: String, rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack {
                    Text(row.0)
                    Spacer()
                    Text(row.1).font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit()
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                }
            }
        }
    }
}
