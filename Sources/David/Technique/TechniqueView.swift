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
    @TechniqueState private var detail = true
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
        .task(id: sourceKey) {
            assessment?.cancel()
            aiError = ""
            session.overlays(joints:joints,detail:detail)
            await session.load(clip: clip, reference: comparison, record: record)
        }
        .onChange(of: joints) { _, _ in session.overlays(joints:joints,detail:detail) }
        .onChange(of: detail) { _, _ in session.overlays(joints:joints,detail:detail) }
        .onDisappear { assessment?.cancel(); session.close() }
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
            Toggle("暂停特写", isOn: $detail).toggleStyle(.button)
                .help("暂停时在录像一角放大本人、冰刀和球杆，原画已够大时不重复显示。")
            Toggle("关节骨架", isOn: $joints).toggleStyle(.button)
                .help("用线连接目标球员当前帧的肩、髋、膝和踝等关节。遮挡或无法辨认时自动隐藏。")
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
                      joints: joints, detail: detail,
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
    /// Seeking to an evidence frame keeps its card open. A new assessment
    /// at another time must never overwrite that earlier movement.
    private var active: Int? {
        TechniqueObservation.active(in:moments, selected:momentID, at:now)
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
        let provider = ai.provider
        let model = provider.rawValue + " · " + ai.modelName
        let key = sourceKey
        aiError = ""
        session.prepareFrames { frames, time in
            guard sourceKey == key else { return }
            let mine = frames.filter { !$0.reference }
            let captions = frames.enumerated().map { $0.element.caption($0.offset + 1) }
            let request = TechniqueCoach.prompt(frames:captions,reference:mine.count < frames.count)
            let existing = TechniqueObservation.at(in:moments, selected:momentID, time:time).map { moments[$0].id }
            assessing = true
            assessment = Task {
                defer { assessing = false }
                do {
                    let answer = try await ai.analyze(request, images:frames.map(\.jpeg), using:provider)
                    try Task.checkCancellation()
                    guard sourceKey == key else { return }
                    let result = try TechniqueCoach.parse(answer, model:model, targetTimes:mine.map(\.seconds))
                    let preferred = (result.weakest ?? result.items.first { $0.rating != .unclear })?.focus
                    var updated = moments
                    let target: Int
                    if let existing {
                        guard let index = updated.firstIndex(where:{ $0.id == existing && $0.topic.kind == .technique }) else { return }
                        target = index
                    } else {
                        updated.append(Moment(time:time,topic:.posture))
                        target = updated.count - 1
                    }
                    let id = updated[target].id
                    if let preferred, let topic = Topic(rawValue:preferred.rawValue) {
                        updated[target].topic = topic
                        record.focus = preferred.rawValue
                    }
                    if updated[target].conclusion.isEmpty || updated[target].conclusion == updated[target].assessment?.priority {
                        updated[target].conclusion = result.priority
                    }
                    updated[target].assessment = result
                    moments = updated.sorted { $0.time < $1.time }
                    momentID = id
                    onRecord(AnalysisNote(time:time,module:"技术评判",model:model,
                                          question:"本人动作 \(mine.count) 帧 · 对照 \(frames.count-mine.count) 帧",
                                          reply:result.text, moment:id))
                } catch {
                    if !Task.isCancelled { aiError = error.localizedDescription }
                }
            }
        }
    }

    private var guide: some View {
        VStack(alignment:.leading,spacing:10) {
            ForEach(TechniqueFocus.core, id: \.self) { item in
                VStack(alignment:.leading,spacing:3) {
                    Text(item.title).font(.callout.bold())
                    Text(item.question).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
        }
    }

    private var checklistPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(clip.number.isEmpty ? "个人技术评判" : "个人技术评判 · \(clip.number) 号")
                    .font(.headline)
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
                    session.pause()
                    confirmAI = true
                } label: {
                    HStack {
                        if assessing || session.preparing { ProgressView().controlSize(.small) }
                        Text(assessing ? "AI 正在看动作…" : "AI 评判当前动作")
                    }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(assessing || session.preparing || session.primary == nil)
                Text("暂停在换脚或触球时刻，取前后各 1.2 秒内的本人画面。点击评语下的时间可回看动作。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !aiError.isEmpty {
                    Text(aiError).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if activeMoment?.assessment == nil { guide }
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
                        Text(checklistTitle(moments[i])).font(.headline)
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
            Text("将发送本人动作裁切画面最多 11 张\(session.reference == nil ? "" : "和对照最多 3 张")，范围包括身体、球杆和附近冰面。画面可能包含邻近的其他孩子，未经同意请勿发送。")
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
                            Text(item.focus?.title ?? item.item).fontWeight(.medium)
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
                if let cue = item.cue, !cue.isEmpty {
                    Text(cue).font(.callout).foregroundStyle(Color.rinkAccent)
                        .fixedSize(horizontal:false,vertical:true)
                }
                if let times = item.evidence, !times.isEmpty {
                    evidenceButtons(times)
                }
            }
            Divider()
            if !result.priority.isEmpty { labeled("动作重点", result.priority) }
            if !result.drill.isEmpty { labeled("练习", result.drill) }
            if !result.check.isEmpty { labeled("下次复看", result.check) }
            Text("\(result.model) · \(shortDate(result.date))").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(11)
        .background(Color.rinkAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .textSelection(.enabled)
    }

    private func evidenceButtons(_ times: [Double]) -> some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:75),spacing:4)],alignment:.leading,spacing:4) {
            ForEach(times, id: \.self) { seconds in
                let elapsed = seconds - (session.primary?.origin ?? clip.start)
                Button(TechniqueMath.clock(seconds)) {
                    session.seek(elapsed)
                }
                .font(.caption.monospacedDigit()).controlSize(.small)
                .disabled(elapsed < -0.001 || elapsed > session.span + 0.001)
                .help("回看该帧。若超出对齐范围，请先还原录像起点。")
            }
        }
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
    private func checklistTitle(_ moment: Moment) -> String {
        let judged = focus.checkpoints.compactMap { moment.result($0.id) }.filter { $0 != .unclear }
        guard !judged.isEmpty else { return focus.title + "要点" }
        return "\(focus.title)要点 · 对 \(judged.filter { $0 == .good }.count) / \(judged.count) 项"
    }

    private func checkpoints(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("技术项", selection: Binding(get: { record.focus }, set: { value in
                record.focus = value
                if moments[i].topic.kind != .tactic, let topic = Topic(rawValue: value) { moments[i].topic = topic }
            })) {
                ForEach(TechniqueFocus.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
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
