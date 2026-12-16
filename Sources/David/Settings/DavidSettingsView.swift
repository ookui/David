import SwiftUI
import AppKit

struct DavidSettingsView: View {
    @EnvironmentObject private var store: LibraryStore
    @AppStorage("David.showPlayerMarkers") private var markers = true
    @UIState private var storageError: String?

    var body: some View {
        TabView {
            Form {
                Section("识别与剪辑") {
                    Toggle("导入后自动识别背号", isOn: $store.preferences.autoScan)
                    Picker("采样间隔", selection: $store.preferences.scanInterval) {
                        Text("自动 · 短片 0.25 秒，长片 1 秒").tag(0.0)
                        ForEach([0.25, 0.5, 1.0, 2.0, 4.0], id: \.self) { seconds in
                            Text("\(seconds.formatted()) 秒").tag(seconds)
                        }
                    }
                    Stepper("识别片段前后各保留 \(store.preferences.padding) 秒", value: $store.preferences.padding, in: 1...20)
                }
                Section("播放") {
                    Toggle("播放时显示头顶号码和脚下圆圈", isOn: $markers)
                }
                Section("视频导出默认值") {
                    Toggle("导出时把号码和圆圈写入画面", isOn: $store.preferences.marked)
                    Toggle("模糊检测到的人脸，包括目标球员", isOn: $store.preferences.blurFaces)
                    Text("资料库中的分析片段保存时可模糊人脸，号码和圆圈随播放显示。另存 MP4 时可将标记写入画面。分享前请检查成片。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .tabItem { Label("通用", systemImage: "gearshape") }
            storage.tabItem { Label("存储", systemImage: "folder") }
            AISettingsView().tabItem { Label("AI 服务", systemImage: "sparkles") }
        }
        .frame(width: 660, height: 590)
        .alert("无法切换资料库", isPresented: Binding(get: { storageError != nil }, set: { if !$0 { storageError = nil } })) {
            Button("好") { storageError = nil }
        } message: { Text(storageError ?? "") }
    }

    private var storage: some View {
        Form {
            Section("剪出的视频 · MP4") {
                folder(store.outputFolder)
                HStack {
                    Button("选择片段目录…") {
                        guard let url = directory(prompt: "选择目录", message: "保存剪出的视频，可选择网盘中的文件夹。") else { return }
                        store.selectOutput(url)
                    }
                    Button(store.preferences.output != nil ? "跟随资料库" : "恢复 Clips 目录") { store.resetOutput() }
                        .disabled(store.preferences.output == nil && store.archive.sharedClips == nil)
                }
                .disabled(store.busy != nil || store.readFailure != nil)
                Toggle("核验为本人后自动保存分析片段", isOn: $store.preferences.saveOnConfirm)
                Toggle("自动保存新识别的待核验片段", isOn: $store.preferences.autoExport)
                Text("带球员定位的片段保存到资料库的 Clips 或指定子目录，换电脑时没有原片也能复盘。关闭第一项后，只在点“保存分析片段”或手动剪辑时保存。选库外目录时，开启自动保存会另外导出到本机指定位置。")
                    .font(.callout).foregroundStyle(.secondary)
                if store.outputFolder.path != store.analysisFolder.path {
                    Text("库内分析片段").font(.caption)
                    folder(store.analysisFolder)
                }
                Button("补存已核验为本人的片段") { store.saveConfirmed() }
                    .disabled(store.busy != nil || store.readFailure != nil)
                Text("比赛原片保留在原处。其他 Mac 可直接复盘已保存的片段，重新扫描整场时才需要原片。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("资料库 · 轨迹、观察点和战术白板") {
                folder(store.libraryFolder)
                HStack {
                    Button("打开资料库…") {
                        guard let url = directory(prompt: "打开", message: "选择包含 matches.json 的资料库文件夹。") else { return }
                        open(url)
                    }
                    Button("复制资料库与片段…") {
                        guard let url = directory(prompt: "复制并打开", message: "请选择新的文件夹。复制比赛记录、分析片段和示范视频，保留原资料库。原片仅记录位置。") else { return }
                        store.copyLibrary(to: url)
                    }.disabled(store.readFailure != nil)
                    Button("打开本机默认库") {
                        do { try store.openDefaultLibrary() }
                        catch { storageError = error.localizedDescription }
                    }.disabled(store.libraryFolder == LibraryStore.folder && store.readFailure == nil)
                }.disabled(!store.canSwitchLibrary)
                Text("用“复制资料库与片段”选择网盘目录。另一台 Mac 同步完成后，打开同一资料库即可。请避免同时编辑。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if store.busy != nil {
                    HStack {
                        ProgressView(value: store.progress)
                        Button("取消") { store.job?.cancel() }
                    }
                }
            }
        }.formStyle(.grouped)
    }

    private func folder(_ url: URL) -> some View {
        HStack {
            Text(url.path).lineLimit(2).truncationMode(.middle)
                .help(url.path).textSelection(.enabled)
            Spacer()
            Button("在访达中显示") { NSWorkspace.shared.open(url) }
                .disabled(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    private func directory(prompt: String, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func open(_ root: URL) {
        do { try store.openLibrary(root) }
        catch { storageError = error.localizedDescription }
    }
}
