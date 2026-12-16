import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct ImportDialog: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss
    @UIState var draft: MatchDraft
    @UIState var error = ""
    @UIState var loading = false
    @UIState var autoScan = true
    var body: some View {
        VStack(spacing:0) {
            HStack {
                Text(draft.editing ? "\(draft.value.kind.rawValue)信息" : "导入录像").font(.title2.bold())
                Spacer()
                Button("选择录像…") {
                    let files = store.pickMovies()
                    if draft.value.name.isEmpty { draft.value.name = files.first?.deletingPathExtension().lastPathComponent ?? "" }
                    for f in files where !draft.urls.contains(f) && !draft.value.movies.contains(where: { $0.url == f }) { draft.urls.append(f) }
                }
            }.padding(20)
            Divider()
            Form {
                Section {
                    Picker("类型",selection:$draft.value.kind) {
                        ForEach(SessionKind.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    TextField("名称",text:$draft.value.name,prompt:Text(practice ? "例如 周三技术课 · 转向" : "例如 周末联赛 · 第一轮"))
                    DatePicker("日期",selection:$draft.value.date,displayedComponents:.date)
                }
                Section("球员") {
                    HStack {
                        TextField("球员",text:$draft.value.player,prompt:Text("同一名称的录像归入同一份成长档案"))
                        if !store.archive.players.isEmpty {
                            Menu("选择") {
                                ForEach(store.archive.players) { p in
                                    Button(p.name) {
                                        draft.value.player = p.name
                                        draft.value.playerID = p.id
                                        if !draft.editing, draft.value.goal.isEmpty, let next = p.nextGoal { draft.value.goal = next }
                                    }
                                }
                            }.fixedSize()
                        }
                    }
                    TextField("球队",text:$draft.value.team)
                    TextField("背号",text:$draft.value.number,prompt:Text(practice ? "训练可不填，不填时不自动识别" : "1–3 位数字"))
                    Picker("队服主色",selection:$draft.value.color) { ForEach(JerseyColor.allCases) { Text($0.rawValue).tag($0) } }
                    if !practice {
                        TextField("位置与分工",text:$draft.value.role,prompt:Text("例如 左翼，进攻时在侧面接应"))
                    }
                }
                Section("本场目标") {
                    TopicPicker(title:"未选主题",topic:Binding(get:{ draft.value.goal.topic == .none ? nil : draft.value.goal.topic },
                                                              set:{ draft.value.goal.topic = $0 ?? .none }))
                    TextField("判据",text:$draft.value.goal.criterion,prompt:Text("例如 队友控稳球时，先抬头看传球线"),axis:.vertical)
                    Text("复盘时在同主题的观察点上判断“做到了 / 没做到”，成长档案按此统计。").font(.caption).foregroundStyle(.secondary)
                }
                Section("原片 · 按播放顺序排列") {
                    ForEach($draft.value.movies) { $movie in
                        TextField(movie.url.lastPathComponent,text:$movie.label)
                    }
                    if draft.urls.isEmpty && draft.value.movies.isEmpty { Text("选择一段完整录像，或依次添加第一节至第三节的文件。").foregroundStyle(.secondary) }
                    ForEach(Array(draft.urls.enumerated()),id:\.element) { i,url in
                        HStack {
                            Text(period(i)).frame(width:75,alignment:.leading)
                            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button { draft.urls.swapAt(i-1,i) } label:{ Image(systemName:"arrow.up") }.disabled(i==0)
                            Button { draft.urls.remove(at:i) } label:{ Image(systemName:"xmark") }
                        }
                    }
                    if !draft.urls.isEmpty && !draft.value.number.isEmpty { Toggle("导入后在本机识别背号，前后各保留 \(store.preferences.padding) 秒",isOn:$autoScan) }
                }
            }.formStyle(.grouped)
            if !error.isEmpty { Text(error).foregroundStyle(.red).padding(10).fixedSize(horizontal:false,vertical:true) }
            Divider()
            HStack {
                Text("只记录原片位置，确认球员后保存分析片段。").foregroundStyle(.secondary)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(draft.editing ? "保存" : "导入") { submit() }.keyboardShortcut(.defaultAction)
            }.padding(18)
        }.disabled(loading).interactiveDismissDisabled(loading).frame(width:570,height:700)
        .onAppear { autoScan = store.preferences.autoScan }
    }
    var practice: Bool { draft.value.kind == .practice }
    func period(_ i:Int) -> String {
        let n = draft.value.movies.count + i
        if practice { return draft.urls.count == 1 && n == 0 ? "整段" : "录像 \(n+1)" }
        if draft.urls.count == 1 && n == 0 { return "整场" }
        return n < 3 ? ["第一节","第二节","第三节"][n] : "录像 \(n+1)"
    }
    func submit() {
        guard !draft.urls.isEmpty || !draft.value.movies.isEmpty else { error = "请先选择录像。"; return }
        let typed = draft.value.number.trimmingCharacters(in:.whitespacesAndNewlines)
        if typed.isEmpty && practice {
            draft.value.number = ""
        } else {
            guard let number = ShiftDetector.jerseyNumber(typed) else {
                error = practice ? "背号应为 1 至 3 位数字，训练录像也可以留空。" : "请输入 1 至 3 位数字的背号。"; return
            }
            draft.value.number = number
        }
        draft.value.player = draft.value.player.trimmingCharacters(in:.whitespacesAndNewlines)
        draft.value.name = draft.value.name.trimmingCharacters(in:.whitespacesAndNewlines)
        if draft.value.name.isEmpty {
            draft.value.name = [shortDate(draft.value.date), practice ? "训练" : draft.value.team, draft.value.number.isEmpty ? "" : "#" + draft.value.number]
                .filter { !$0.isEmpty }.joined(separator:" · ")
        }
        loading = true
        Task {
            defer { loading = false }
            do {
                var movies:[MovieSource] = []
                for (i,url) in draft.urls.enumerated() { movies.append(try await MovieSource.load(url,label:period(i))) }
                let options = store.preferences
                store.add(draft,movies:movies)
                if autoScan, !movies.isEmpty, let game = store.current, !game.number.isEmpty {
                    store.scan(game, movies: movies, interval: options.scanInterval == 0 ? nil : options.scanInterval,
                               pad: Double(options.padding))
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct ExportDialog: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss
    let game: Match
    @UIState var all = false
    @UIState var marked = true
    @UIState var blur = false
    var selected:[Highlight] { all ? game.kept : [store.clip].compactMap { $0 } }
    var cuts:[VideoCut] { game.reel(selected) }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("导出个人回放").font(.title2.bold())
            Picker("范围",selection:$all) {
                Text("当前片段").tag(false)
                Text("全部本人片段 · \(game.kept.count) 段").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            Text("MP4   ·   \(clock(cuts.reduce(0) { $0 + $1.end - $1.start }))   ·   另存为单个视频时会合并重叠区间")
                .foregroundStyle(.secondary)
            Label(store.outputFolder.path, systemImage: "folder").lineLimit(2).truncationMode(.middle)
                .textSelection(.enabled).help(store.outputFolder.path)
            Toggle("显示头顶号码和脚下圆圈",isOn:$marked)
            Toggle("模糊所有检测到的人脸（含目标球员）",isOn:$blur)
            Text("人脸检测可能遗漏远处或被头盔遮挡的脸。分享前请检查成片。画线与战术板保存在资料库中。")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(all ? "合并另存为…" : "另存为…") { export() }.disabled(cuts.isEmpty)
                Button(all ? "逐段保存到片段目录" : "保存到片段目录") {
                    let items = selected.compactMap { SavedCut(game: game, clip: $0) }
                    dismiss()
                    store.exportFiles(items, marked: marked, blur: blur)
                }.keyboardShortcut(.defaultAction).disabled(cuts.isEmpty)
            }
        }.frame(width:485).padding(22)
        .onAppear {
            marked = store.preferences.marked
            blur = store.preferences.blurFaces
        }
    }
    func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        let folder = store.outputFolder
        if store.preferences.output == nil { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        if FileManager.default.fileExists(atPath: folder.path) { panel.directoryURL = folder }
        panel.nameFieldStringValue = SavedCut.safeName("\(game.name)-\(game.number)-\(all ? "个人回放" : "片段")") + ".mp4"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let items = cuts, mark = marked, hide = blur
        dismiss()
        let sources = store.archive.matches.flatMap { game in
            game.movies.map(\.url) + game.clips.compactMap { $0.analysis?.url }
        }
        guard !sources.contains(where: { $0.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }) else {
            store.message = "请更换文件名，保留比赛原片和可编辑片段。"; return
        }
        store.run("正在导出回放") { progress in
            try await VideoExporter.export(items,to:url,marked:mark,blurFaces:hide,progress:progress)
            store.notice = "导出完成 · \(url.path)"
        }
    }
}
struct AIReviewDialog: View {
    @EnvironmentObject var ai: AIService
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss
    @UIState var draft: PromptDraft
    @UIState private var include = true
    @UIState private var loading = false
    @UIState private var error = ""
    @UIState private var history: [CoachTurn] = []
    @UIState private var followup = ""
    @UIState private var work: Task<Void,Never>?
    @UIState private var preview = false
    @UIState private var previewConclusion = true
    @UIState private var sessionService: AIProvider?
    @UIState private var sessionConfig: AIConfiguration?
    @UIState private var saveFailure = ""
    private var busy: Bool { work != nil || loading }
    private var question: String { followup.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var attached: [Data] { include ? draft.images : [] }
    private var clip: Highlight? {
        store.archive.matches.first { $0.id == draft.match }?.clips.first { $0.id == draft.clip }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(draft.title).font(.title2.bold())
                Text(ReviewPlayer.timestamp(draft.time)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                SettingsLink { Text("设置…") }.disabled(work != nil)
            }
            Text("发送后，\(ai.provider.rawValue) · \(ai.modelName) 将收到预览中的文字和选定画面。")
                .font(.callout).lineLimit(2).foregroundStyle(.secondary)
            if history.isEmpty { firstQuestion } else { conversation }
            if !draft.images.isEmpty && (history.isEmpty || !draft.technique) {
                Toggle("本轮附上 \(draft.images.count) 张画面，可能含其他球员", isOn: $include).disabled(work != nil)
            }
            if !error.isEmpty {
                Text(error).foregroundStyle(.orange).textSelection(.enabled).lineLimit(4)
            }
            Divider()
            actions
        }
        .padding(22).frame(width: 700, height: 598)
        .task {
            guard let url = draft.movie else { return }
            loading = true
            defer { loading = false }
            let frames = await DecisionFrames.extract(url: url, from: draft.start, to: draft.time)
            guard !Task.isCancelled else { return }
            draft.images = frames.map(\.1)
            if frames.isEmpty {
                error = "未取得可用画面。可补充场上情况后发送文字。"
            } else {
                let stamps = frames.map { String(format: "%.2f", $0.0) }.joined(separator: "、")
                draft.text += "\n可选附图按先后排列，对应原片第 \(stamps) 秒。"
            }
        }
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder private var firstQuestion: some View {
        if draft.technique {
            Text("核对测量值和附图后再发送。").font(.callout).foregroundStyle(.secondary)
        } else if let context = draft.tactical {
            Label(context.description, systemImage: "scope").font(.callout).foregroundStyle(Color.rinkAccent)
            Text("先让教练看站位。回答追问后，点“生成建议”可在白板和原片查看路线。")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            Label("此时没有可靠的脚下位置，可先交流。要画路线，请在原片框选球员或在白板标明位置后再提问。",
                  systemImage: "person.crop.rectangle").font(.callout).foregroundStyle(.secondary)
        }
        TextEditor(text: $draft.text).font(.body).padding(8)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .disabled(work != nil)
        if loading { ProgressView("正在提取决策前的画面…").controlSize(.small) }
        if !draft.images.isEmpty {
            HStack {
                ForEach(draft.images.indices, id: \.self) { i in
                    if let image = NSImage(data: draft.images[i]) {
                        Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 92)
                    }
                }
            }.opacity(include ? 1 : 0.35)
        }
    }

    @ViewBuilder private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(history) { turn in
                        VStack(alignment: .leading, spacing: 7) {
                            if turn.id != history.first?.id {
                                Text(turn.question).fontWeight(.medium).foregroundStyle(Color.rinkAccent)
                            }
                            Text(turn.reply).lineSpacing(5).textSelection(.enabled)
                            if let advice = turn.advice, let clip {
                                let projected = advice.canShowInMovie(on: clip.board)
                                HStack {
                                    Label(advice.label, systemImage: advice.pass ? "arrow.right" : "figure.ice.hockey")
                                    Spacer()
                                    Button(projected ? "在白板和原片查看" : "在白板查看") {
                                        dismiss()
                                        store.showAdvice(match: draft.match, clip: draft.clip, id: advice.id)
                                    }.disabled(work != nil)
                                }.foregroundStyle(Color.rinkAccent)
                                if !projected {
                                    Text("当前校准无法将整条路线投影到画面内。建议仅显示在白板上。")
                                        .font(.callout).foregroundStyle(.secondary)
                                }
                            } else if !turn.notice.isEmpty {
                                Text(turn.notice).font(.callout).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).id(turn.id)
                    }
                }
            }
            .onChange(of: history.count, initial: true) { _, _ in
                if let id = history.last?.id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
        if !draft.technique {
            TextField("回答教练，或补充谁在控球、进攻方向和防守位置…", text: $followup, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).disabled(work != nil)
            Text("发送补充或生成建议时，会附上本次问答的文字。")
                .font(.caption).foregroundStyle(.secondary)
        }
        if saveFailure.isEmpty {
            Label("已记入当前片段的 AI 记录", systemImage: "checkmark.circle")
                .font(.callout).foregroundStyle(Color.rinkAccent)
        } else {
            Text("未能保存回答，请先复制文字。\(saveFailure)").font(.callout).foregroundStyle(.orange)
        }
    }

    private var actions: some View {
        HStack {
            if work != nil {
                ProgressView().controlSize(.small)
                Text("正在分析…")
            } else if history.isEmpty || !draft.technique {
                Button("预览发送内容") { preview = true }.disabled(loading)
                    .popover(isPresented: $preview) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("\(ai.provider.rawValue) · \(attached.count) 张附图").font(.headline)
                            if !history.isEmpty {
                                Picker("操作", selection: $previewConclusion) {
                                    Text("发送补充").tag(false)
                                    Text("生成建议").tag(true)
                                }.pickerStyle(.segmented)
                            }
                            ScrollView {
                                Text(request(conclude: !history.isEmpty && previewConclusion)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.padding(18).frame(width: 490, height: 360)
                    }
            }
            Spacer()
            Button(work != nil || history.isEmpty ? "取消" : "完成") {
                let route = work == nil ? history.last?.advice : nil
                work?.cancel()
                dismiss()
                if let route, saveFailure.isEmpty {
                    store.showAdvice(match:draft.match,clip:draft.clip,id:route.id)
                }
            }.keyboardShortcut(.cancelAction)
            if history.isEmpty {
                Button(draft.technique ? "发送分析" : "发送提问") { send(conclude: false) }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else if !draft.technique {
                Button("发送补充") { send(conclude: false) }.disabled(busy || question.isEmpty)
                Button("生成建议") { send(conclude: true) }.buttonStyle(.borderedProminent).disabled(busy)
            }
        }
    }

    private func request(conclude: Bool) -> String {
        if draft.technique {
            return draft.text + (attached.isEmpty ? "\n本次只有文字，请勿推断画面中未描述的内容。" : "")
        }
        return TacticalCoach.request(initial: draft.text, history: history, question: question,
                                     context: draft.tactical, attachments: !attached.isEmpty, conclude: conclude)
    }

    private func send(conclude: Bool) {
        guard !busy else { return }
        let option = ai.provider
        let configuration = ai.configuration(for: option)
        guard sessionService == nil || (sessionService == option && sessionConfig == configuration) else {
            error = "本轮 AI 设置已更改。请先恢复原设置，或关闭对话重新提问。"
            return
        }
        let model = option.rawValue + " · " + ai.modelName
        let inputs = attached, text = request(conclude: conclude)
        let noteQuestion = history.isEmpty ? draft.text : (question.isEmpty ? "请根据以上问答给出建议。" : question)
        error = ""
        work = Task {
            defer { work = nil }
            do {
                let answer = try await ai.analyze(text, images: inputs, using: option)
                try Task.checkCancellation()
                let turn = draft.technique
                    ? CoachTurn(id: UUID(), question: noteQuestion, reply: answer, advice: nil, notice: "")
                    : TacticalCoach.parse(answer, question: noteQuestion, context: draft.tactical, time: draft.time)
                sessionService = option
                sessionConfig = configuration
                history.append(turn)
                followup = ""
                do {
                    try store.recordCoachTurn(turn, draft: draft, model: model)
                    saveFailure = ""
                } catch {
                    saveFailure = error.localizedDescription
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

enum DecisionFrames {
    static func extract(url:URL,from a:Double,to b:Double) async -> [(Double,Data)] {
        guard let asset = try? await AnalysisMedia.asset(url) else { return [] }
        let g = AVAssetImageGenerator(asset:asset)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width:1280,height:1024)
        g.requestedTimeToleranceBefore = CMTime(seconds:0.15,preferredTimescale:600)
        g.requestedTimeToleranceAfter = .zero
        var result:[(Double,Data)] = []
        for time in [b-2,b-1,b] where time >= a && !Task.isCancelled {
            if let (image,actual) = try? await g.image(at:CMTime(seconds:time,preferredTimescale:60000)),
               actual.seconds <= b + 0.00001,
               let data = NSBitmapImageRep(cgImage:image).representation(using:.jpeg,properties:[.compressionFactor:0.82]) {
                result.append((actual.seconds,data))
            }
        }
        return result
    }
}
