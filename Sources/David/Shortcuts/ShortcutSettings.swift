import SwiftUI
import AppKit

/// Listens for the next key press while a shortcut is being set.
@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var recording: ShortcutItem?
    @Published private(set) var problem: (item: String, text: String)?
    /// The chosen key belongs to another command; the user decides.
    @Published var conflict: (item: ShortcutItem, combo: KeyCombo, other: ShortcutItem)?
    private let bindings: KeyBindings
    private var monitor: Any?

    init(_ bindings: KeyBindings) { self.bindings = bindings }

    func start(_ item: ShortcutItem) {
        stop()
        problem = nil
        recording = item
        // Before the menus and the focused control see it.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recording != nil else { return event }
            self.capture(event)
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }

    func capture(_ event: NSEvent) {
        guard let item = recording, !event.isARepeat, let combo = KeyCombo(event) else { return }
        if event.keyCode == 53, combo.modifiers.isEmpty { stop(); return }
        if event.keyCode == 51, combo.modifiers.isEmpty { stop(); bindings.set(.none, for: item); return }
        if let text = KeyBindings.problem(combo, for: item) { problem = (item.id, text); return }
        stop()
        propose(combo, for: item)
    }

    func propose(_ combo: KeyCombo, for item: ShortcutItem) {
        problem = nil
        if let other = bindings.owner(of: combo, except: item) { conflict = (item, combo, other) }
        else { bindings.set(combo, for: item) }
    }

    func resolve() {
        if let conflict { bindings.set(conflict.combo, for: conflict.item) }
        conflict = nil
    }
}

struct ShortcutSettings: View {
    @ObservedObject private var bindings = KeyBindings.shared
    @StateObject private var recorder = ShortcutRecorder(.shared)
    @UIState private var confirmReset = false

    var body: some View {
        Form {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("点右侧的按键，再按下新的组合。按 Esc 取消，按 ⌫ 清除。"))
                        .font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("全部恢复默认…")) { recorder.stop(); confirmReset = true }.disabled(bindings.chosen.isEmpty)
                }
            }
            ForEach(ShortcutItem.groups) { group in
                Section(group.title) { ForEach(group.items) { row($0) } }
            }
        }
        .formStyle(.grouped)
        .onDisappear { recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in recorder.stop() }
        .alert(L("全部恢复默认快捷键？"), isPresented: $confirmReset) {
            Button(L("取消"), role: .cancel) {}
            Button(L("恢复默认"), role: .destructive) { bindings.resetAll() }
        }
        .alert(L("\(recorder.conflict?.combo.menuLabel ?? "") 已在使用"),
               isPresented: Binding(get: { recorder.conflict != nil }, set: { if !$0 { recorder.conflict = nil } }),
               presenting: recorder.conflict) { _ in
            Button(L("取消"), role: .cancel) { recorder.conflict = nil }
            Button(L("替换")) { recorder.resolve() }
        } message: { c in
            Text(L("它现在用于“\(c.other.title)”。替换后，“\(c.other.title)”将没有快捷键。"))
        }
    }

    private func row(_ item: ShortcutItem) -> some View {
        let active = recorder.recording == item, label = bindings.combo(item).menuLabel
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(item.title)
                Spacer()
                if !bindings.isStandard(item) {
                    Button { recorder.stop(); recorder.propose(item.standard, for: item) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless).help(L("恢复默认  \(item.standard.menuLabel)"))
                        .accessibilityLabel(L("恢复“\(item.title)”的默认快捷键"))
                }
                Button { if active { recorder.stop() } else { recorder.start(item) } } label: {
                    Text(active ? L("按下新快捷键…") : (label.isEmpty ? L("未设置") : label))
                        .font(.system(.callout, design: .rounded).weight(active || label.isEmpty ? .regular : .semibold))
                        .foregroundStyle(active ? Color.rinkAccent : (label.isEmpty ? Color.secondary : Color.primary))
                        .frame(minWidth: 104).padding(.horizontal, 8).padding(.vertical, 3)
                        .background(active ? Color.rinkAccent.opacity(0.12) : Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(active ? Color.rinkAccent : .clear, lineWidth: 1.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false)
                .accessibilityLabel("\(item.title)，\(label.isEmpty ? L("未设置快捷键") : label)")
            }
            if recorder.problem?.item == item.id, let text = recorder.problem?.text {
                Text(text).font(.callout).foregroundStyle(.red)
            }
        }
    }
}
