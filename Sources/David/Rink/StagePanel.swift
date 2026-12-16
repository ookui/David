import SwiftUI

/// The stages of the staged review as a list in the inspector. The stage under
/// the playhead is expanded with its explanation, so it can be read beside the
/// video or board without covering either.
struct StageList: View {
    let report: StageReport
    let time: Double
    let busy: Bool
    let preparing: Bool
    let message: String
    let onChange: (ReviewSettings) -> Void
    let onSelect: (ReviewStage) -> Void
    let onReview: () -> Void
    let onCancel: () -> Void
    @EnvironmentObject private var ai: AIService
    @RinkState private var confirm = false

    private var current: ReviewStage? { report.current(at:time) }
    private var possible: Int { report.stages.filter { !$0.options.isEmpty }.count }
    private var verdicts: Int { report.settings.response?.decisions.count ?? 0 }
    private var states: [Int: RinkPossession] { report.settings.effective() }

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("分段").font(.headline)
            if report.stages.isEmpty {
                Text(preparing ? "正在按滑行方向和轨迹中断划分阶段…" :
                     (message.isEmpty ? "未找到连续滑行。请在“片段核验 · 修正轨迹”中框选球员并追踪。" : message))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            ForEach(report.stages) { stage in
                let state = states[stage.id] ?? .unknown
                let open = stage.id == current?.id
                VStack(alignment:.leading,spacing:6) {
                    Button { onSelect(stage) } label: {
                        HStack(alignment:.firstTextBaseline,spacing:6) {
                            Text("\(stage.id)").fontWeight(.bold).frame(width:16)
                            Circle().fill(state.tint).frame(width:8,height:8)
                            Text(report.decision(stage)?.cue ?? stage.title)
                                .fontWeight(open ? .semibold : .regular)
                                .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                            Spacer(minLength:0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(String(format:"%.1f–%.1f 秒",stage.start,stage.end))
                    if open { detail(stage,state:state) }
                }
                .padding(8)
                .background(open ? Color.accentColor.opacity(0.10) : Color.clear,in:RoundedRectangle(cornerRadius:8))
            }
            if !report.stages.isEmpty {
                if busy {
                    HStack { ProgressView().controlSize(.small); Text("正在分析…"); Spacer(); Button("取消",action:onCancel) }
                } else {
                    Button { confirm = true } label: {
                        Label(verdicts == 0 ? "AI 分析各段" : "重新分析",systemImage:"sparkles").frame(maxWidth:.infinity)
                    }
                    .disabled(preparing || possible == 0 || report.settings.direction == .unknown)
                    if report.settings.direction == .unknown {
                        Text("先确认我方进攻方向，再让 AI 分析。").font(.caption).foregroundStyle(.orange)
                    }
                }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
        }
        .font(.callout)
        .alert("用 \(ai.provider.rawValue) 复盘 \(possible) 个阶段？",isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button("分析各段",action:onReview)
        } message: {
            Text("将发送匿名站位、路线、各段场上状态和进攻方向。录像、球员姓名和号码留在本机。")
        }
    }

    @ViewBuilder private func detail(_ stage: ReviewStage, state: RinkPossession) -> some View {
        let verdict = report.decision(stage)
        Picker("场上状态",selection:Binding(get:{ state },set:{ value in
            var settings = report.settings
            settings.possessions[stage.id] = value
            settings.response = nil
            onChange(settings)
        })) {
            ForEach(RinkPossession.allCases,id:\.self) { Text($0.detail).tag($0) }
        }
        Text((report.settings.inherited(stage.id) ? "沿用上一段。" : "") + state.priority)
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        Text(verdict == nil ? "本机推演" : "AI 建议 · " + (report.settings.response?.model ?? ""))
            .font(.caption2).foregroundStyle(.secondary)
        row("局面",stage.observation,StageDrawing.actualColor)
        if let verdict {
            row("为什么这样滑",verdict.reason,.secondary)
            row("到目标点的好处",verdict.target ?? verdict.reason,Color(red:0.78,green:0.52,blue:0))
        } else {
            row("到目标点的好处",stage.reason,Color(red:0.78,green:0.52,blue:0))
        }
        RouteContrast(text: stage.comparison, hasSuggestion: !stage.suggested.isEmpty)
        if let verdict, !verdict.comparison.isEmpty {
            row("AI 对两条路线的看法",verdict.comparison,.secondary)
        }
    }

    private func row(_ title: String, _ text: String, _ color: Color) -> some View {
        VStack(alignment:.leading,spacing:2) {
            Text(title).font(.caption.bold()).foregroundStyle(color)
            Text(text).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
        }
    }
}

/// Stages as coloured segments of the timeline: the colour is the game state.
struct StageStrip: View {
    let report: StageReport
    let start: Double
    let end: Double
    let time: Double
    let onSelect: (ReviewStage) -> Void
    var body: some View {
        GeometryReader { geo in
            let span = max(0.001, end - start)
            let states = report.settings.effective()
            ZStack(alignment:.leading) {
                Capsule().fill(Color.secondary.opacity(0.12))
                ForEach(report.stages) { stage in
                    let x = CGFloat((stage.start - start) / span) * geo.size.width
                    let w = max(4, CGFloat((stage.end - stage.start) / span) * geo.size.width)
                    let on = report.current(at:time)?.id == stage.id
                    RoundedRectangle(cornerRadius:3)
                        .fill((states[stage.id] ?? .unknown).tint.opacity(on ? 0.95 : 0.55))
                        .overlay(Text("\(stage.id)").font(.caption2.bold()).foregroundStyle(.white))
                        .frame(width:w,height:on ? 16 : 12)
                        .offset(x:x)
                        .onTapGesture { onSelect(stage) }
                        .help("第 \(stage.id) 段 · " + (states[stage.id] ?? .unknown).rawValue)
                }
            }
        }
        .frame(height:16)
    }
}

/// Own route and suggested route side by side, keyed to the line styles on
/// the video and the board: solid green is what he did, dashed gold the plan.
struct RouteContrast: View {
    let text: String
    let hasSuggestion: Bool
    var body: some View {
        let lines = text.split(separator: "\n").map(String.init)
        VStack(alignment:.leading,spacing:6) {
            Text("自己的路线 vs 推荐路线").font(.caption.bold())
            ForEach(Array(lines.enumerated()),id:\.offset) { _, line in
                if line.hasPrefix("实际：") {
                    item(String(line.dropFirst(3)), label:"自己", color:StageDrawing.actualColor, dashed:false)
                } else if line.hasPrefix("建议：") {
                    item(String(line.dropFirst(3)), label:"推荐", color:StageDrawing.suggestedColor, dashed:true)
                } else if line.hasPrefix("差别：") {
                    item(String(line.dropFirst(3)), label:"差别", color:.primary, dashed:nil)
                } else {
                    Text(line).fixedSize(horizontal:false,vertical:true)
                }
            }
            if !hasSuggestion {
                Text("这一段没有找到可行的推荐路线，只显示实际路线。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:7))
    }

    private func item(_ text: String, label: String, color: Color, dashed: Bool?) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:6) {
            VStack(spacing:2) {
                Text(label).font(.caption2.bold()).foregroundStyle(dashed == nil ? Color.secondary : color)
                if let dashed {
                    Path { p in p.move(to:CGPoint(x:0,y:2)); p.addLine(to:CGPoint(x:26,y:2)) }
                        .stroke(color,style:StrokeStyle(lineWidth:3,lineCap:.round,dash:dashed ? [4,3] : []))
                        .frame(width:26,height:4)
                }
            }
            .frame(width:30)
            Text(text).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
        }
    }
}
