import SwiftUI
import AppKit

/// Every playback, tactics, review and clip command. The menu bar, the
/// shortcut settings and overview and the pages all read this one table.
enum DavidCommand: String, CaseIterable, Identifiable {
    case playPause, frameBack, frameForward, back5, forward5, slower, faster
    case previousStage, nextStage, playThrough, toggleBoard
    case syncBack, syncForward
    case mark, askAI, boxSelect, draw, markers
    case setStart, setEnd
    case isPlayer, unclear, notPlayer, pending, confirmNext, nextPending
    case previousClip, nextClip, favorite

    var id: String { rawValue }

    enum Group: String, CaseIterable {
        case playback = "播放", tactics = "战术复盘", technique = "技术复盘", tools = "画面工具", clip = "剪辑", review = "片段核验", clips = "片段"

        var menuTitle: String {
            let english = switch self {
            case .playback: "Playback"
            case .tactics: "Tactical Review"
            case .technique: "Technique Review"
            case .tools: "Video Tools"
            case .clip: "Trim"
            case .review: "Clip Review"
            case .clips: "Clips"
            }
            return MenuLanguage.current.text(rawValue, english)
        }
    }

    var group: Group {
        switch self {
        case .playPause, .frameBack, .frameForward, .back5, .forward5, .slower, .faster: .playback
        case .previousStage, .nextStage, .playThrough, .toggleBoard: .tactics
        case .syncBack, .syncForward: .technique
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
        case .syncBack: "按本人录像后退一帧"
        case .syncForward: "按本人录像前进一帧"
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

    /// The text of the menu item.
    var menuTitle: String {
        let english = switch self {
        case .playPause: "Play / Pause"
        case .frameBack: "Previous Frame"
        case .frameForward: "Next Frame"
        case .back5: "Back 5 Seconds"
        case .forward5: "Forward 5 Seconds"
        case .slower: "Slower"
        case .faster: "Faster"
        case .previousStage: "Previous Stage"
        case .nextStage: "Next Stage"
        case .playThrough: "Play Through (Don’t Pause Between Stages)"
        case .toggleBoard: "Switch Video / Whiteboard"
        case .syncBack: "Previous Frame of Player Video"
        case .syncForward: "Next Frame of Player Video"
        case .mark: "Mark a Moment Here"
        case .askAI: "Pause and Ask AI"
        case .boxSelect: "Select Player and Track"
        case .draw: "Draw Line / Arrow"
        case .markers: "Show / Hide Number and Ring"
        case .setStart: "Set Start"
        case .setEnd: "Set End"
        case .isPlayer: "Mark as “This Player”"
        case .unclear: "Mark as “Unclear”"
        case .notPlayer: "Mark as “Not This Player”"
        case .pending: "Back to “To Review”"
        case .confirmNext: "This Player, Next Clip"
        case .nextPending: "Next Clip to Review"
        case .previousClip: "Previous Clip"
        case .nextClip: "Next Clip"
        case .favorite: "Add / Remove Favorite"
        }
        return MenuLanguage.current.text(title, english)
    }

    /// The key used until the user chooses another one.
    var standard: KeyCombo {
        switch self {
        case .playPause: KeyCombo(.space)
        case .frameBack: KeyCombo(.leftArrow)
        case .frameForward: KeyCombo(.rightArrow)
        case .back5: KeyCombo(.leftArrow, .shift)
        case .forward5: KeyCombo(.rightArrow, .shift)
        case .slower: KeyCombo("-")
        case .faster: KeyCombo("=")
        case .previousStage: KeyCombo(.tab, .shift)
        case .nextStage: KeyCombo(.tab)
        case .playThrough: KeyCombo("p")
        case .toggleBoard: KeyCombo("b", .command)
        case .syncBack: KeyCombo(.leftArrow, .option)
        case .syncForward: KeyCombo(.rightArrow, .option)
        case .mark: KeyCombo("m")
        case .askAI: KeyCombo("a")
        case .boxSelect: KeyCombo("s")
        case .draw: KeyCombo("d")
        case .markers: KeyCombo("h")
        case .setStart: KeyCombo("i")
        case .setEnd: KeyCombo("o")
        case .isPlayer: KeyCombo("1")
        case .unclear: KeyCombo("2")
        case .notPlayer: KeyCombo("3")
        case .pending: KeyCombo("0")
        case .confirmNext: KeyCombo(.return)
        case .nextPending: KeyCombo("n")
        case .previousClip: KeyCombo("[", .command)
        case .nextClip: KeyCombo("]", .command)
        case .favorite: KeyCombo("f")
        }
    }

    var item: ShortcutItem { ShortcutItem(id: rawValue, title: menuTitle, menu: menuTitle, standard: standard) }

    /// The command a key press stands for, if any.
    @MainActor static func matching(_ event: NSEvent, _ bindings: KeyBindings? = nil) -> DavidCommand? {
        KeyCombo(event).flatMap((bindings ?? .shared).command)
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
    @ObservedObject private var bindings = KeyBindings.shared
    @Environment(\.openSettings) private var openSettings
    @AppStorage(DavidSettingsView.tabKey) private var tab = DavidSettingsView.Tab.general
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(L("快捷键")).font(.title2.bold())
                    Spacer()
                    Button(L("自定义…")) { tab = .shortcuts; openSettings() }
                }
                Text(L("所有快捷键也在菜单栏“\(DavidCommands.menuTitle)”菜单中。在文字框里输入时，空格、字母和 Tab 照常输入文字。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(ShortcutItem.groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title).font(.headline)
                        ForEach(group.items) { item in row(item.title, bindings.combo(item).menuLabel) }
                    }
                }
            }
            .padding(24)
        }
        .frame(width: 420, height: 640)
    }

    private func row(_ title: String, _ key: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            if key.isEmpty { Text(L("未设置")).font(.callout).foregroundStyle(.secondary) }
            else {
                Text(key).font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit()
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            }
        }
    }
}
