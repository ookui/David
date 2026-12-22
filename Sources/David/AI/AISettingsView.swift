import SwiftUI
import AppKit

// Use the property wrapper directly on command-line SDKs without SwiftUIMacros.
private typealias AIFormState<Value> = SwiftUI.State<Value>

@MainActor
struct AISettingsView: View {
    @EnvironmentObject private var ai: AIService

    var body: some View {
        Form {
            Section(L("分析服务")) {
                Picker(L("默认服务"), selection: $ai.provider) {
                    ForEach(AIProvider.allCases) { provider in
                        Text(provider.rawValue).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            AIConnectionForm(option: ai.provider, config: ai.configuration(for: ai.provider))
                .id(ai.provider)
        }
        .formStyle(.grouped)
    }
}

@MainActor
private struct AIConnectionForm: View {
    @EnvironmentObject private var ai: AIService
    let option: AIProvider
    @AIFormState private var draft: AIConfiguration
    @AIFormState private var secret = ""
    @AIFormState private var hasKey = false
    @AIFormState private var showDelete = false
    @AIFormState private var status = ""
    @AIFormState private var failed = false
    @AIFormState private var operation: Task<Void, Never>?

    init(option: AIProvider, config: AIConfiguration) {
        self.option = option
        _draft = State(initialValue: config)
    }

    private var currentAddress: String { (try? draft.validated(for: option))?.baseURL ?? "" }
    private var cliPath: String? { try? CodexClient.executable(draft.executablePath).path }

    var body: some View {
        Section {
            if option == .codex {
                HStack {
                    TextField(L("CLI 路径"), text: $draft.executablePath, prompt: Text(L("自动查找 codex")))
                    Button(L("选择…")) {
                        let panel = NSOpenPanel()
                        panel.message = L("请选择可信的 codex 可执行文件")
                        panel.canChooseDirectories = false
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url { draft.executablePath = url.path }
                    }
                }
                if draft.executablePath.isEmpty {
                    LabeledContent(L("自动查找")) {
                        Text(cliPath ?? L("未找到 Codex CLI"))
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary).help(cliPath ?? L("请安装 Codex CLI 或手动选择路径"))
                    }
                }
            } else {
                TextField(L("接口根地址"), text: Binding(
                    get: { draft.baseURL }, set: { value in
                        if draft.baseURL != value { secret = ""; hasKey = false }
                        draft.baseURL = value
                    }
                )).autocorrectionDisabled().textContentType(.URL)
                HStack {
                    SecureField(L("API 密钥"), text: $secret, prompt: Text(hasKey ? L("已存入钥匙串，留空沿用") : L("粘贴密钥")))
                    if hasKey {
                        Button(L("移除"), role: .destructive) { showDelete = true }
                            .confirmationDialog(L("从钥匙串移除 \(option.rawValue) 的密钥？"), isPresented: $showDelete) {
                                Button(L("移除密钥"), role: .destructive) { removeKey() }
                                Button(L("取消"), role: .cancel) {}
                            } message: { Text(currentAddress) }
                    }
                }
            }
            TextField(L("模型"), text: $draft.model, prompt: Text(option == .codex ? L("留空使用 CLI 默认模型") : L("模型 ID")))
                .autocorrectionDisabled()
        } header: {
            Text(title)
        } footer: {
            Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(operation != nil)
        .onChange(of: draft) { _, value in if value != ai.configuration(for: option) { status = "" } }
        .onChange(of: secret) { _, value in if !value.isEmpty { status = "" } }
        .task(id: currentAddress) {
            let address = currentAddress
            guard option != .codex, !address.isEmpty else { hasKey = false; return }
            do {
                let saved = try await AIKeychain.shared.contains(option, address: address)
                if !Task.isCancelled { hasKey = saved }
            } catch {
                if !Task.isCancelled { report(menuText(of: error), error: true) }
            }
        }

        Section {
            HStack {
                Button(L("恢复默认值")) { draft = option.defaults; secret = ""; status = "" }.disabled(operation != nil)
                Spacer()
                if operation != nil {
                    ProgressView().controlSize(.small)
                    Button(L("取消")) { operation?.cancel() }
                } else {
                    Button(L("保存并测试")) { save(test: true) }
                    Button(L("保存")) { save(test: false) }.buttonStyle(.borderedProminent)
                }
            }
            if !status.isEmpty {
                Label(status, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                    .foregroundStyle(failed ? Color.orange : Color.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            Text(L("测试只发送一句问候，可能产生费用。分析时，所选服务将收到本次分析的文字和选定画面。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onDisappear { operation?.cancel() }
    }

    private var title: String {
        switch option {
        case .codex: return "Codex CLI"
        case .chatGPT: return "OpenAI Responses API"
        case .claude: return "Anthropic Messages API"
        case .gemini: return "Google Gemini API"
        }
    }

    private var hint: String {
        switch option {
        case .codex: return L("使用本机 Codex CLI 的登录凭据，在临时目录中启动只读会话。首次使用请先在终端运行 codex login。")
        case .chatGPT: return L("请使用 OpenAI API 密钥。根地址须包含版本路径，程序会追加 /responses。更换地址后需重新配置密钥。")
        case .claude: return L("根地址须包含版本路径，程序会追加 /messages。密钥按接口地址保存在系统钥匙串。")
        case .gemini: return L("根地址须包含版本路径，程序会追加 /models/模型名:generateContent。密钥按接口地址保存在系统钥匙串。")
        }
    }

    private func report(_ text: String, error: Bool = false) {
        status = text
        failed = error
    }

    private func save(test: Bool) {
        status = ""
        operation = Task {
            defer { operation = nil }
            do {
                let value = try draft.validated(for: option)
                let key = secret
                draft = value
                try await ai.save(value, for: option, newKey: key)
                if option != .codex && !key.isEmpty { hasKey = true }
                secret = ""
                if test {
                    _ = try await ai.analyze("你好，请只回复 OK。", images: [], using: option)
                }
                if !Task.isCancelled { report(test ? L("已保存，\(option.rawValue) 连接正常。") : L("已保存 \(option.rawValue) 设置。")) }
            } catch {
                if !Task.isCancelled { report(menuText(of: error), error: true) }
            }
        }
    }

    private func removeKey() {
        let address = currentAddress
        operation = Task {
            defer { operation = nil }
            do {
                try await AIKeychain.shared.delete(option, address: address)
                hasKey = false
                secret = ""
                report(L("已从钥匙串移除密钥。"))
            } catch { report(menuText(of: error), error: true) }
        }
    }
}
