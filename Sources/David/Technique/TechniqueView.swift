import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct TechniqueView: View {
    let clip: TechniqueClip
    let references: [TechniqueClip]
    @Binding var record: TechniqueRecord
    /// The clip's moments: checklist results are stored on a technique moment.
    @Binding var moments: [Moment]
    @Binding var momentID: UUID?
    var goal: Goal = Goal()
    /// Keeps a copy of each AI verdict in the clip's question record.
    var onRecord: (AnalysisNote) -> Void

    @EnvironmentObject private var ai: AIService
    @StateObject private var session = TechniqueSession()
    @TechniqueState private var assessing = false
    @TechniqueState private var assessment: Task<Void, Never>?
    @TechniqueState private var aiError = ""
    @TechniqueState private var confirmAI = false
    @TechniqueState private var showPoints = false
    @TechniqueState private var joints = false
    @TechniqueState private var trail = true
    @TechniqueState private var comparisonRevision = 0

    private var focus: TechniqueFocus { TechniqueFocus(rawValue: record.focus) ?? .posture }
    private var external: TechniqueClip? {
        guard let path = record.externalPath else { return nil }
        let url = URL(fileURLWithPath: path)
        return TechniqueClip(id: "local:" + path, title: TechniqueExample.label(for: url),
                             url: url, start: 0, end: .greatestFiniteMagnitude)
    }
    private var comparison: TechniqueClip? {
        if external?.id == record.referenceID { return external }
        return references.first { $0.id == record.referenceID }
    }

    private struct SourceKey: Equatable {
        let id: String
        let url: URL
        let start, end: Double
        let boxes: [PlayerBox]
        let number: String
        let revision: Int
    }

    private var sourceKey: [SourceKey] {
        [clip, comparison].compactMap { $0 }.map {
            SourceKey(id: $0.id, url: $0.url, start: $0.start, end: $0.end, boxes: $0.boxes, number: $0.number, revision: comparisonRevision)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    tools
                    if let error = session.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout).foregroundStyle(.orange)
                    }
                    if let primary = session.primary {
                        HStack(alignment: .top, spacing: 14) {
                            VStack(spacing: 10) {
                                HStack(alignment: .top, spacing: 10) {
                                    pane(primary, right: false)
                                    if let reference = session.reference { pane(reference, right: true) }
                                }
                                .frame(height: max(260, proxy.size.height - 150))
                                transport
                            }
                            checklistPanel.frame(width: 310, height: max(260, proxy.size.height - 150) + 44)
                        }
                    } else if session.error == nil {
                        ProgressView("读取片段…").frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
                .disabled(session.preparing)
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .task(id: sourceKey) { await session.load(clip: clip, reference: comparison, record: record) }
        .onDisappear { session.close() }
    }

    private var tools: some View {
        HStack(spacing: 10) {
            comparisonMenu
            ExampleMenu(record: $record, pause: { session.pause() }) {
                // A cloud file may have just been restored at the same path.
                if session.reference == nil || session.error != nil { comparisonRevision += 1 }
            }
                .id(clip.id)
            Spacer(minLength: 4)
            Toggle("骨架", isOn: $joints).toggleStyle(.button)
                .help("叠加所选球员的身体线条，帮助看清动作。不显示角度。")
            Toggle("轨迹", isOn: $trail).toggleStyle(.button)
                .help("显示与片段复盘一致的最近两秒冰刀轨迹，包含镜头移动。")
        }
    }

    private var comparisonMenu: some View {
        Menu {
            Button("选择本地录像…", systemImage: "folder") { chooseFile() }
            if let external { Button(external.title) { record.chooseReference(external.id) } }
            if !references.isEmpty {
                Menu("历史片段") {
                    ForEach(references) { ref in
                        Button(ref.title) { record.chooseReference(ref.id) }
                    }
                }
            }
            if record.referenceID != nil {
                Divider()
                Button("关闭对照") { record.chooseReference(nil) }
            }
        } label: {
            Label(record.referenceID == nil ? "添加对照" : "切换对照", systemImage: "rectangle.split.2x1")
        }
        .fixedSize()
        .help("优先选择同一动作的个人历史录像、同龄优秀球员或教练示范。")
    }

    private func chooseFile() {
        session.pause()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video, .mpeg4Movie, .quickTimeMovie]
        panel.allowsMultipleSelection = false
        panel.message = "选取一段同龄球员、教练示范或个人历史录像作对照。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        record.externalPath = url.path
        record.chooseReference("local:" + url.path)
    }

    private func pane(_ lane: TechniqueLane, right: Bool) -> some View {
        TechniquePane(lane: lane, right: right, elapsed: session.elapsed, playing: session.playing,
                      joints: joints, trail: trail,
                      measurement: nil) { point in
            let value = point.map { TechniqueTarget(point: $0, seconds: lane.origin + session.elapsed) }
            if right { record.rightTarget = value } else { record.leftTarget = value }
            lane.select(value)
            session.pause()
        } onMeasure: { angle in
            if right { record.rightAngle = angle } else { record.leftAngle = angle }
        } onAlign: { time in
            session.align(lane, to: time)
            record.setOrigin(lane.origin - lane.start, right: right)
        } onPause: {
            session.pause()
        } onJump: { time in
            session.seek(time - lane.origin)
        }
    }

    private var transport: some View {
        transportRow.shortcuts("technique", refresh: 0) {
            [.playPause: { session.playing ? session.pause() : session.play() },
             .frameBack: { session.step(-1) },
             .frameForward: { session.step(1) }]
        }
    }

    private var transportRow: some View {
        HStack(spacing: 10) {
            Button { session.seek(0) } label: { Image(systemName: "backward.end.fill") }
                .help("回到对齐起点")
            Button { session.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                .keyboardShortcut(.leftArrow, modifiers: .option)
                .help("按本人录像后退一帧 ⌥←")
            Button { session.playing ? session.pause() : session.play() } label: {
                Image(systemName: session.playing ? "pause.fill" : "play.fill").frame(width: 20)
            }
            .help(session.playing ? "暂停" : "同步播放")
            Button { session.step(1) } label: { Image(systemName: "forward.frame.fill") }
                .keyboardShortcut(.rightArrow, modifiers: .option)
                .help("按本人录像前进一帧 ⌥→")
            Text(TechniqueMath.clock(session.elapsed)).monospacedDigit()
            Slider(value: Binding(get: { session.elapsed }, set: { session.seek($0) }),
                   in: 0...max(0.001, session.span))
                .accessibilityLabel("从对齐位置同步播放")
            Text(TechniqueMath.clock(session.span)).monospacedDigit().foregroundStyle(.secondary)
            Picker("播放速度", selection: $session.rate) {
                Text("⅛×").tag(0.125)
                Text("¼×").tag(0.25)
                Text("½×").tag(0.5)
                Text("1×").tag(1.0)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 155)
            .onChange(of: session.rate) { if session.playing { session.play() } }
        }
        .disabled(session.span <= 0 || session.preparing)
    }

    /// Current time in the source recording.
    private var now: Double { (session.primary?.origin ?? clip.start) + session.elapsed }
    /// The moment being judged: the one selected elsewhere if it is not tactical,
    /// otherwise the technique moment nearest to the playhead.
    private var active: Int? {
        if let id = momentID, let i = moments.firstIndex(where: { $0.id == id }), moments[i].topic.kind == .technique { return i }
        let candidates = moments.indices.filter { moments[$0].topic.kind == .technique }
        return candidates.min { abs(moments[$0].time - now) < abs(moments[$1].time - now) }
    }
    private var activeMoment: Moment? { active.map { moments[$0] } }
    private func newMoment() {
        session.pause()
        let topic = Topic(rawValue: focus.rawValue) ?? .posture
        let moment = Moment(time: min(clip.end, max(clip.start, now)), topic: topic)
        moments.append(moment)
        moments.sort { $0.time < $1.time }
        momentID = moment.id
    }

    private func evaluate() {
        if active == nil { newMoment() }
        guard let id = activeMoment?.id else { return }
        aiError = ""
        session.prepareFrames { lines, images, time, hasReference in
            assessing = true
            let provider = ai.provider
            let model = provider.rawValue + " · " + ai.modelName
            assessment = Task {
                defer { assessing = false }
                do {
                    let answer = try await ai.analyze(TechniqueCoach.prompt(frames: lines, reference: hasReference),
                                                      images: images, using: provider)
                    try Task.checkCancellation()
                    let result = try TechniqueCoach.parse(answer, model: model)
                    guard let i = moments.firstIndex(where: { $0.id == id }) else { return }
                    moments[i].assessment = result
                    if moments[i].topic.kind != .tactic, let focus = (result.weakest ?? result.items.first)?.focus,
                       let topic = Topic(rawValue: focus.rawValue) {
                        moments[i].topic = topic
                        record.focus = focus.rawValue
                    }
                    if moments[i].conclusion.isEmpty { moments[i].conclusion = result.priority }
                    onRecord(AnalysisNote(time: time, module: "技术评判", model: model,
                                          question: "连续画面 \(images.count) 张", reply: result.text, moment: id))
                } catch {
                    if !Task.isCancelled { aiError = error.localizedDescription }
                }
            }
        }
    }

    private var checklistPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Menu {
                        ForEach(moments.filter { $0.topic.kind == .technique }) { m in
                            Button("\(clock(m.time)) · \(m.topic.rawValue)\(m.assessment == nil ? "" : " · 已评判")") {
                                momentID = m.id
                                session.seek(max(0, m.time - (session.primary?.origin ?? clip.start)))
                            }
                        }
                        Divider()
                        Button("在 \(clock(now)) 新建观察点", action: newMoment)
                    } label: {
                        Text(activeMoment.map { "观察点 \(clock($0.time))" } ?? "当前时刻")
                    }.fixedSize()
                    Spacer()
                }
                Button {
                    confirmAI = true
                } label: {
                    HStack {
                        if assessing || session.preparing { ProgressView().controlSize(.small) }
                        Text(assessing ? "AI 正在看动作…" : (activeMoment?.assessment == nil ? "AI 评判这段动作" : "重新评判"))
                    }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(assessing || session.preparing || session.primary == nil)
                Text("取当前时刻前后约 2.5 秒的连续画面，AI 判断画面里出现的技术项，给出总评、最需要改的动作和练习。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !aiError.isEmpty {
                    Text(aiError).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let i = active {
                    if let result = moments[i].assessment { assessmentCard(result) }
                    if goal.topic.kind == .technique && goal.topic == moments[i].topic {
                        Label("本场目标 · " + goal.label, systemImage: "target").font(.callout).foregroundStyle(Color.rinkAccent)
                        Picker("做到了吗", selection: $moments[i].outcome) {
                            Text("未判断").tag(nil as MomentOutcome?)
                            ForEach(MomentOutcome.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                        }.pickerStyle(.segmented)
                    }
                    Text("结论").font(.headline)
                    TextField("下次只改一件事", text: $moments[i].conclusion, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(2...4)
                    DisclosureGroup(isExpanded: $showPoints) {
                        checkpoints(i).padding(.top, 6)
                    } label: {
                        Text("\(focus.rawValue)要点\(moments[i].checkSummary.map { " · " + $0 } ?? "")").font(.headline)
                    }
                } else {
                    Text("点上面的按钮，会在当前时刻建立观察点并保存评判。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text(session.reference == nil
                     ? "可添加个人历史片段或示范作对照，同步播放同一个动作阶段。"
                     : "分别调整两侧起点，再同步播放，对比同一个动作阶段。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .onChange(of: activeMoment?.id) { _, _ in
            if let topic = activeMoment?.topic, let item = topic.technique, item.rawValue != record.focus {
                record.focus = item.rawValue
            }
        }
        .onDisappear { assessment?.cancel() }
        .alert("用 \(ai.provider.rawValue) 评判这段动作？", isPresented: $confirmAI) {
            Button("取消", role: .cancel) {}
            Button("发送并评判", action: evaluate)
        } message: {
            Text("将发送本人前后约 2.5 秒的 6 张裁切画面\(session.reference == nil ? "" : "和对照 3 张")。画面可能包含邻近的其他孩子，未经同意请勿发送。")
        }
    }

    private func assessmentCard(_ result: TechniqueAssessment) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("AI 评判").font(.caption.bold()).foregroundStyle(.secondary)
            Text(result.summary).font(.headline).fixedSize(horizontal: false, vertical: true)
            ForEach(result.items) { item in
                Button {
                    record.focus = item.item
                    showPoints = true
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(item.item).fontWeight(.medium)
                            Spacer()
                            Text(item.rating.rawValue).font(.caption.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Self.tint(item.rating), in: Capsule())
                        }
                        if !item.comment.isEmpty {
                            Text(item.comment).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("查看这一项的逐条要点")
            }
            Divider()
            labeled("最需要改", result.priority)
            labeled("练习", result.drill)
            labeled("下次复看", result.check)
            Text("\(result.model) · \(shortDate(result.date))").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(11)
        .background(Color.rinkAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .textSelection(.enabled)
    }

    private func labeled(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.bold()).foregroundStyle(Color.rinkAccent)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }

    static func tint(_ rating: TechniqueRating) -> Color {
        switch rating {
        case .good: return Color(red: 0.16, green: 0.62, blue: 0.34)
        case .fair: return .teal
        case .work: return .orange
        case .unclear: return .secondary
        }
    }

    /// Points of the selected item: the AI's judgement with its reason, which a
    /// person can correct.
    private func checkpoints(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("技术项", selection: Binding(get: { record.focus }, set: { value in
                record.focus = value
                if moments[i].topic.kind != .tactic, let topic = Topic(rawValue: value) { moments[i].topic = topic }
            })) {
                ForEach(TechniqueFocus.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
            }.labelsHidden()
            ForEach(focus.checkpoints) { point in
                let reason = moments[i].assessment?.items.lazy.compactMap { $0.reasons[point.id] }.first
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(point.text).fontWeight(.medium)
                        Spacer()
                        if let value = moments[i].result(point.id) {
                            Text((moments[i].corrected(point.id) ? "人工 · " : "AI · ") + value.rawValue)
                                .font(.caption).foregroundStyle(value == .wrong ? Color.orange : Color.secondary)
                        }
                    }
                    Text(reason ?? point.look).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker(point.text, selection: Binding<CheckResult?>(
                        get: { moments[i].checks[point.id] },
                        set: { moments[i].checks[point.id] = $0 })) {
                        Text(moments[i].assessment == nil ? "未判断" : "按 AI").tag(nil as CheckResult?)
                        ForEach(CheckResult.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                }
            }
        }
    }
}

typealias TechniqueState<Value> = SwiftUI.State<Value>
