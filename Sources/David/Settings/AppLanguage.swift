import AppKit
import Foundation

/// The menu bar, the settings and the shortcut window follow the chosen
/// language; the pages of the app are written in Chinese. `Menu.strings` in
/// the app holds the other languages, keyed by the Chinese text; without an
/// entry (and in tests) the Chinese text itself is shown.
typealias LocalizedText = String.LocalizationValue

/// Text of the settings in the chosen language.
func L(_ text: LocalizedText) -> String { String(localized: text, table: "Menu") }

/// An error reported inside the settings.
func menuText(of error: Error) -> String {
    if let error = error as? AIConnectionError { return error.menuText }
    let text = error.localizedDescription
    return Bundle.main.localizedString(forKey: text, value: text, table: "Menu")
}

/// The language chosen in Settings. macOS reads it from the same place as
/// System Settings › Language & Region › Applications, when the app starts,
/// so that its own menus agree with ours.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, chinese, english
    var id: Self { self }
    private static let key = "AppleLanguages"
    /// Read once at launch.
    static let running = saved()

    /// The two languages are always written in themselves.
    var title: String {
        switch self {
        case .system: L("跟随系统")
        case .chinese: "中文"
        case .english: "English"
        }
    }

    init(languages: [String]?) {
        guard let first = languages?.first else { self = .system; return }
        self = first.hasPrefix("zh") ? .chinese : .english
    }

    static func saved(_ defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) -> AppLanguage {
        AppLanguage(languages: domain.flatMap { defaults.persistentDomain(forName: $0)?[key] as? [String] })
    }

    func save(_ defaults: UserDefaults = .standard) {
        switch self {
        case .system: defaults.removeObject(forKey: Self.key)
        case .chinese: defaults.set(["zh-Hans"], forKey: Self.key)
        case .english: defaults.set(["en"], forKey: Self.key)
        }
    }

    /// Quit, and open again once this copy has written the library and gone.
    @MainActor static func reopen() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while /bin/kill -0 $0 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$1\"",
                          String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        guard (try? task.run()) != nil else { return }
        NSApp.terminate(nil)
    }
}
