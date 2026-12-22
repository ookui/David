import SwiftUI

/// The language of the menu bar. macOS translates its own menus (File, Edit,
/// Window…) into the first language of the system that the app lists in
/// Info.plist; David's own items follow the same choice, so that one menu bar
/// never mixes two languages.
enum MenuLanguage: Equatable {
    case english, simplified, traditional

    static let current = MenuLanguage(Bundle.main.preferredLocalizations)

    init(_ localizations: [String]) {
        let first = localizations.first ?? "en"
        self = !first.hasPrefix("zh") ? .english : (first.hasPrefix("zh-Hant") ? .traditional : .simplified)
    }

    func text(_ chinese: String, _ english: String) -> String {
        switch self {
        case .english: english
        case .simplified: chinese
        case .traditional: chinese.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? chinese
        }
    }
}

extension MenuLanguage {
    /// The windows are written in simplified Chinese whatever the menu speaks.
    /// macOS takes the Chinese font from the list of preferred languages: on
    /// an English system with traditional Chinese second it would set commas
    /// in mid-line. Put simplified Chinese right behind the first language,
    /// for this run of the app only.
    static func preferSimplifiedGlyphs(_ defaults: UserDefaults = .standard) {
        let list = Locale.preferredLanguages
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        domain["AppleLanguages"] = languages(list)
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    }

    static func languages(_ list: [String]) -> [String] {
        guard let first = list.first, !first.hasPrefix("zh-Hans") else { return list }
        return [first, "zh-Hans"] + list.dropFirst().filter { !$0.hasPrefix("zh-Hans") }
    }
}

extension View {
    /// Dates and numbers of the Chinese windows.
    func chineseText() -> some View {
        environment(\.locale, Locale(identifier: "zh-Hans"))
    }
}
