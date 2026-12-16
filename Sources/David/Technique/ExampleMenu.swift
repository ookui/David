import SwiftUI
import UniformTypeIdentifiers

struct ExampleMenu: View {
    @EnvironmentObject private var store: LibraryStore
    @Binding var record: TechniqueRecord
    let pause: () -> Void
    let reopen: () -> Void

    private struct Request: Identifiable {
        let id = UUID()
        let library: ExampleLibrary
        var items: [TechniqueExample] = []
        var file: URL?
        var select = true
    }

    @TechniqueState private var entries = [URL]()
    @TechniqueState private var request: Request?
    @TechniqueState private var status = ""
    @TechniqueState private var failure: String?

    private var library: ExampleLibrary { ExampleLibrary(root:store.libraryFolder) }
    private func saved(_ item: TechniqueExample) -> Bool {
        entries.contains { $0.lastPathComponent == item.filename }
    }
    private var imported: [URL] {
        entries.filter { url in !TechniqueExample.list.contains { $0.filename == url.lastPathComponent } }
    }

    var body: some View {
        Group {
            if request != nil {
                HStack(spacing:5) {
                    ProgressView().controlSize(.small)
                    Text(status).font(.caption).lineLimit(1)
                    Button("取消") { request = nil }.buttonStyle(.link)
                }
            } else {
                menu
            }
        }
        .fixedSize()
        .onChange(of:store.libraryFolder, initial:true) { _,_ in
            request = nil
            refresh()
        }
        .onDisappear { request = nil }
        .task(id:request?.id) {
            guard let job = request else { return }
            await run(job)
        }
        .alert("示范视频",isPresented:Binding(get:{ failure != nil },set:{ if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private var menu: some View {
        Menu {
            Section("NHL 个人训练参考 · 选中后与本人对照") {
                ForEach(TechniqueExample.list) { item in
                    Button {
                        start(Request(library:library,items:[item]))
                    } label: {
                        Label("\(item.name) · \(item.title)",systemImage:saved(item) ? "checkmark.circle" : "arrow.down.circle")
                    }
                }
            }
            if !imported.isEmpty {
                Section("我的示范") {
                    ForEach(imported,id:\.self) { file in
                        Button(TechniqueExample.label(for:file)) { start(Request(library:library,file:file)) }
                    }
                }
            }
            Divider()
            let missing = TechniqueExample.list.filter { !saved($0) }
            if !missing.isEmpty {
                Button("下载其余 \(missing.count) 段示范", systemImage:"arrow.down.to.line") {
                    start(Request(library:library,items:missing,select:false))
                }
            }
            Button("导入本地示范…",systemImage:"plus") { choose() }
            Button("在访达中管理示范",systemImage:"folder") {
                do { NSWorkspace.shared.open(try library.directory(create:true)) }
                catch { failure = error.localizedDescription }
            }
            Button("刷新列表",systemImage:"arrow.clockwise") { refresh() }
            Menu("NHL 原视频页面") {
                ForEach(TechniqueExample.list) { item in Link(item.name,destination:item.page) }
            }
        } label: {
            Label("动作示范",systemImage:"play.rectangle.on.rectangle")
        }
        .help("勾号表示示范已保存到资料库的 Examples 文件夹。未保存的示范在首次选择时下载。")
    }

    private func refresh() {
        do { entries = try library.entries() }
        catch { entries = []; failure = error.localizedDescription }
    }

    private func choose() {
        pause()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.mpeg4Movie,.quickTimeMovie,.init(filenameExtension:"m4v") ?? .mpeg4Movie]
        panel.allowsMultipleSelection = false
        panel.message = "将此示范复制到当前资料库的 Examples 文件夹并打开对照。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        start(Request(library:library,file:url))
    }

    private func start(_ job: Request) {
        if job.select { pause() }
        status = "准备示范…"
        request = job
    }

    @MainActor
    private func run(_ job: Request) async {
        let oldSelection = record.referenceID
        var result: URL?
        defer {
            if request?.id == job.id {
                request = nil
                refresh()
            }
        }
        do {
            if let file = job.file {
                status = "读取示范…"
                result = try await job.library.importExample(file)
            }
            for (index,item) in job.items.enumerated() {
                try Task.checkCancellation()
                status = saved(item) ? "读取示范…" : "下载示范 \(index+1)/\(job.items.count)"
                result = try await job.library.cached(item)
            }
            try Task.checkCancellation()
            guard request?.id == job.id, store.libraryFolder == job.library.root,
                  job.select, let result, record.referenceID == oldSelection else { return }
            // Reopening the same clip must preserve its alignment and manual measurements.
            let id = "local:" + result.path
            if id != record.referenceID {
                record.externalPath = result.path
                record.chooseReference(id)
            } else {
                reopen()
            }
        } catch {
            guard !Task.isCancelled, request?.id == job.id else { return }
            failure = error.localizedDescription + "\n可在「动作示范」中重新选择，或导入本地文件。"
        }
    }
}
