import Foundation

// Usage: localize.swift menu-en.strings <Resources folder>
// Writes en.lproj, zh-Hans.lproj and zh-Hant.lproj. The Chinese folders list
// every key as well: a missing entry would fall back to English.
let table = NSDictionary(contentsOfFile: CommandLine.arguments[1]) as? [String: String] ?? [:]
guard !table.isEmpty else { fatalError("cannot read \(CommandLine.arguments[1])") }
let traditional = StringTransform("Hans-Hant")
let languages: [(String, (String) -> String)] = [
    ("en", { table[$0]! }), ("zh-Hans", { $0 }), ("zh-Hant", { $0.applyingTransform(traditional, reverse: false) ?? $0 })]
for (name, text) in languages {
    let folder = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name + ".lproj")
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let strings = Dictionary(uniqueKeysWithValues: table.keys.map { ($0, text($0)) })
    try PropertyListSerialization.data(fromPropertyList: strings, format: .binary, options: 0)
        .write(to: folder.appendingPathComponent("Menu.strings"))
}
