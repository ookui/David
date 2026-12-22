import Foundation
import Combine
import Security

enum AIProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case codex = "Codex"
    case chatGPT = "ChatGPT"
    case claude = "Claude"
    case gemini = "Gemini"
    var id: String { rawValue }

    var defaults: AIConfiguration {
        switch self {
        case .codex:   return .init(model: "", baseURL: "")
        case .chatGPT: return .init(model: "gpt-5.4-mini", baseURL: "https://api.openai.com/v1")
        case .claude:  return .init(model: "claude-sonnet-4-6", baseURL: "https://api.anthropic.com/v1")
        case .gemini:  return .init(model: "gemini-3.5-flash-lite", baseURL: "https://generativelanguage.googleapis.com/v1beta")
        }
    }
}

struct AIConnectionError: LocalizedError {
    let errorDescription: String?
    /// The same in the language of the settings, where connections are tested.
    let menuText: String
    init(_ text: LocalizedText, reason: LocalizedText? = nil) {
        errorDescription = String(localized: text) + (reason.map { String(localized: $0) } ?? "")
        menuText = L(text) + (reason.map(L) ?? "")
    }
}

struct AIConfiguration: Codable, Equatable, Sendable {
    var model: String
    var baseURL: String
    var executablePath = ""

    func validated(for provider: AIProvider) throws -> Self {
        var value = self
        value.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        value.executablePath = executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        value.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.baseURL.hasSuffix("/") { value.baseURL.removeLast() }
        guard !value.model.hasPrefix("-"), !value.model.contains(where: { $0.isWhitespace }) else {
            throw AIConnectionError("模型名称格式有误。")
        }
        if provider == .codex {
            if !value.executablePath.isEmpty {
                _ = try CodexClient.executable(value.executablePath)
            }
            return value
        }
        guard !value.model.isEmpty else { throw AIConnectionError("请填写模型名称。") }
        if provider == .gemini && value.model.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_.-]*$", options: .regularExpression) == nil {
            throw AIConnectionError("Gemini 模型名称只需填写模型 ID，无需添加 models/。")
        }
        guard let url = URLComponents(string: value.baseURL),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              !value.baseURL.contains(where: { $0.isWhitespace }) else {
            throw AIConnectionError("请填写 HTTPS 接口根地址，包含版本路径，去掉密钥和查询参数。")
        }
        return value
    }
}

@MainActor
final class AIService: ObservableObject {
    @Published var provider: AIProvider {
        didSet { preferences.set(provider.rawValue, forKey: Self.choice) }
    }
    @Published private var configurations: [AIProvider: AIConfiguration]
    private let preferences: UserDefaults
    private static let choice = "MacDavid.AI.service"
    private static func settingsKey(_ provider: AIProvider) -> String { "MacDavid.AI.settings." + provider.rawValue }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        provider = preferences.string(forKey: Self.choice).flatMap(AIProvider.init(rawValue:)) ?? .codex
        var loaded: [AIProvider: AIConfiguration] = [:]
        for option in AIProvider.allCases {
            if let data = preferences.data(forKey: Self.settingsKey(option)) {
                loaded[option] = try? JSONDecoder().decode(AIConfiguration.self, from: data)
            }
        }
        configurations = loaded
    }

    func configuration(for option: AIProvider) -> AIConfiguration { configurations[option] ?? option.defaults }
    var modelName: String {
        let model = configuration(for: provider).model
        return model.isEmpty ? "CLI 默认模型" : model
    }

    func save(_ draft: AIConfiguration, for option: AIProvider, newKey: String) async throws {
        let config = try draft.validated(for: option)
        let data = try JSONEncoder().encode(config)
        if option != .codex && !newKey.isEmpty {
            let key = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, key.unicodeScalars.allSatisfy({ (33...126).contains($0.value) }) else {
                throw AIConnectionError("请检查 API 密钥是否完整，并移除空白字符。")
            }
            try await AIKeychain.shared.save(key, for: option, address: config.baseURL)
        }
        preferences.set(data, forKey: Self.settingsKey(option))
        configurations[option] = config
    }

    func analyze(_ prompt: String) async throws -> String {
        try await analyze(prompt, images: [])
    }

    func analyze(_ prompt: String, images: [Data]) async throws -> String {
        try await analyze(prompt, images: images, using: provider)
    }

    func analyze(_ prompt: String, images: [Data], using option: AIProvider) async throws -> String {
        let config = try configuration(for: option).validated(for: option)
        let frames = try AIFrame.validate(images)
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIConnectionError("请先填写分析问题。")
        }
        try Task.checkCancellation()
        if option == .codex {
            return try await CodexClient.analyze(prompt, frames: frames, config: config)
        }
        guard let key = try await AIKeychain.shared.read(for: option, address: config.baseURL) else {
            throw AIConnectionError("请在「设置」中为 \(option.rawValue) 的当前接口保存 API 密钥。")
        }
        try Task.checkCancellation()
        return try await AIHTTPClient.analyze(prompt, frames: frames, provider: option, config: config, key: key)
    }
}

/// Bind each secret to the configured address so editing a gateway never forwards the previous key.
actor AIKeychain {
    static let shared = AIKeychain()

    private func query(_ provider: AIProvider, _ address: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "MacDavid.AI." + provider.rawValue,
         kSecAttrAccount as String: address]
    }

    private func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
        throw AIConnectionError("无法访问系统钥匙串。\(detail)")
    }

    func contains(_ provider: AIProvider, address: String) throws -> Bool {
        let status = SecItemCopyMatching(query(provider, address) as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        try check(status)
        return true
    }

    func read(for provider: AIProvider, address: String) throws -> String? {
        var attributes = query(provider, address)
        attributes[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ key: String, for provider: AIProvider, address: String) throws {
        let identity = query(provider, address)
        let content = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(identity as CFDictionary, content as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(identity.merging(content) { _, new in new } as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    func delete(_ provider: AIProvider, address: String) throws {
        let status = SecItemDelete(query(provider, address) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
}

struct AIFrame: Sendable {
    let bytes: Data
    let mime: String
    var fileExtension: String { mime == "image/jpeg" ? "jpg" : "png" }

    static func validate(_ images: [Data]) throws -> [Self] {
        guard images.allSatisfy({ $0.count <= 4_000_000 }),
              images.reduce(0, { $0 + $1.count }) <= 12_000_000 else {
            throw AIConnectionError("请减少选中的画面或降低分辨率。每张限 4 MB，合计限 12 MB。")
        }
        return try images.map { data in
            if data.starts(with: [0xff, 0xd8, 0xff]) { return Self(bytes: data, mime: "image/jpeg") }
            if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) { return Self(bytes: data, mime: "image/png") }
            throw AIConnectionError("分析画面仅支持 JPEG 和 PNG 格式。")
        }
    }
}
