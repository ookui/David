import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct TechniqueView: View {
    let clip: TechniqueClip
    let references: [TechniqueClip]
    @Binding var record: TechniqueRecord
    var onAnalyze: (String, [Data], Double) -> Void

    @StateObject private var session = TechniqueSession()
    @TechniqueState private var joints = true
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
                        HStack(alignment: .top, spacing: 10) {
                            pane(primary, right: false)
                            if let reference = session.reference { pane(reference, right: true) }
                        }
                        .frame(height: max(233, proxy.size.height - (focus == .speed ? 282 : 246)))
                        transport
                        TechniqueResults(lane: primary) { session.seek($0 - primary.origin) }
                        Divider()
                        inspection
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
            Picker("观察项目", selection: $record.focus) {
                ForEach(TechniqueFocus.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item.rawValue)
                }
            }
            .labelsHidden().frame(width: 115)
            comparisonMenu
            ExampleMenu(record: $record, pause: { session.pause() }) {
                // A cloud file may have just been restored at the same path.
                if session.reference == nil || session.error != nil { comparisonRevision += 1 }
            }
                .id(clip.id)
            Spacer(minLength: 4)
            Toggle("关节", isOn: $joints).toggleStyle(.button)
                .help("只显示与所选球员匹配的二维关节。")
            Toggle("轨迹", isOn: $trail).toggleStyle(.button)
                .help("显示与片段复盘一致的最近两秒冰刀轨迹，包含镜头移动。")
            Button {
                session.prepareAnalysis(record: record, callback: onAnalyze)
            } label: {
                if session.preparing { ProgressView().controlSize(.small) }
                else { Label("AI 技术分析", systemImage: "sparkles") }
            }
            .buttonStyle(.borderedProminent)
            .disabled(session.primary == nil || session.preparing)
            .help("准备当前动作及相邻时刻的画面和技术笔记")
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
                      measurement: right ? record.rightAngle : record.leftAngle) { point in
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

    private var inspection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(focus.question, systemImage: "scope").font(.headline)
            if focus == .speed { speed }
            TextField("记录看见的动作、与对照的差异或下次训练目标…", text: $record.notes, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...5)
            Text(session.reference == nil
                 ? (clip.boxes.isEmpty ? "点按髋部定位球员。若无法识别，请先在“轨迹修正”中框选球员全身。"
                    : "自动跟随片段中已追踪的球员。更换目标请到“轨迹修正”重新框选。关节不清时，可暂停后用「测角」标注。")
                 : "分别调整两侧起点，再同步播放。角度与轨迹来自二维画面，机位、遮挡和多人交叉会影响结果。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var speed: some View {
        HStack(spacing: 8) {
            Text("本人通过")
            TextField("距离", text: $record.distance).frame(width: 60).textFieldStyle(.roundedBorder)
            Text("米")
            Button("以当前帧为终点") {
                session.pause()
                record.measuredSeconds = session.elapsed
            }.disabled(session.elapsed <= 0)
            if let seconds = record.measuredSeconds {
                Text(String(format: "%.3f 秒", seconds)).monospacedDigit()
                if let speed = record.speed {
                    Text(String(format: "%.2f 米/秒 · %.1f 公里/时", speed, speed * 3.6))
                        .fontWeight(.semibold).monospacedDigit().foregroundStyle(.teal)
                }
                Button("清除") { record.measuredSeconds = nil }.buttonStyle(.link)
            }
        }
        .font(.callout)
    }
}

private struct TechniqueResults: View {
    @ObservedObject var lane: TechniqueLane
    let jump: (Double) -> Void
    var body: some View {
        if lane.summary.total > 0 {
            HStack(spacing: 10) {
                Image(systemName: "figure.ice.hockey").foregroundStyle(.teal)
                Text(lane.summary.text).font(.callout).monospacedDigit()
                Spacer(minLength: 2)
                if let time = lane.summary.bestTime, time >= lane.origin {
                    Button("查看清晰帧") { jump(time) }.buttonStyle(.link)
                }
            }
            .help("从全身可见的定位点中等间隔取样。角度是二维投影值，受拍摄方向影响。")
        }
    }
}

typealias TechniqueState<Value> = SwiftUI.State<Value>
