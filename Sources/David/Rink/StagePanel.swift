import SwiftUI

/// Controls for the staged review: which stage, how to play it, the game state
/// and our attack direction. The explanation itself is shown on the board.
struct StagePanel: View {
    let report: StageReport
    let time: Double
    let number: String
    let busy: Bool
    let preparing: Bool
    let message: String
    let replaying: Bool
    @Binding var playAll: Bool
    let onChange: (ReviewSettings) -> Void
    let onSelect: (ReviewStage, Bool) -> Void
    let onStep: (Int) -> Void
    let onReview: () -> Void
    let onCancel: () -> Void
    @EnvironmentObject private var ai: AIService
    @RinkState private var confirm = false

    private var stage: ReviewStage? { report.current(at:time) }
    private var possible: Int { report.stages.filter { !$0.options.isEmpty }.count }
    private var verdicts: Int { report.settings.response?.decisions.count ?? 0 }
    private var states: [Int: RinkPossession] { report.settings.effective() }

    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:7) {
                Text("分段").fontWeight(.semibold)
                ForEach(report.stages) { candidate in
                    let state = states[candidate.id] ?? .unknown
                    Button {
                        onSelect(candidate,false)
                    } label: {
                        HStack(spacing:4) {
                            Circle().fill(state.tint).frame(width:7,height:7)
                            Text("\(candidate.id)").fontWeight(.bold)
                        }
                        .foregroundStyle(candidate.id == stage?.id ? Color.white : Color.primary)
                        .padding(.horizontal,8).padding(.vertical,4)
                        .background(candidate.id == stage?.id ? Color.rinkAccent : Color.secondary.opacity(0.11),
                                    in:RoundedRectangle(cornerRadius:5))
                    }
                    .buttonStyle(.plain)
                    .help(String(format:"%.1f–%.1f 秒 · ",candidate.start,candidate.end) + state.rawValue + " · " + candidate.title)
                }
                Divider().frame(height:18)
                Button { onStep(-1) } label: { Image(systemName:"backward.end.fill") }
                    .help("上一段").disabled(report.stages.first.map { $0.id == stage?.id || time < $0.start } ?? true)
                Button {
                    if let stage { onSelect(stage,true) } else { onStep(1) }
                } label: {
                    Label(replaying ? "暂停" : "播放本段",systemImage:replaying ? "pause.fill" : "play.fill")
                }.help("从本段起点播放，到段尾自动暂停")
                Button { onStep(1) } label: { Label("下一段",systemImage:"forward.end.fill") }
                    .disabled(report.stages.last.map { $0.id == stage?.id || time > $0.end } ?? true)
                    .help("跳到下一段并播放，到段尾暂停")
                Toggle("连续播放全程",isOn:$playAll).toggleStyle(.checkbox)
                    .help("打开后从头到尾连续播放，不在段尾暂停；说明卡随播放切换。")
                Spacer(minLength:0)
                if busy {
                    ProgressView().controlSize(.small)
                    Button("取消分析",action:onCancel)
                } else {
                    Button(verdicts == 0 ? "AI 分析各段" : "重新分析",systemImage:"sparkles") { confirm = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(preparing || possible == 0)
                }
            }.lineLimit(1)
            HStack(spacing:10) {
                Picker("我方进攻",selection:Binding(get:{report.settings.direction},set:{ direction in
                    var value = report.settings
                    value.direction = direction
                    value.response = nil
                    onChange(value)
                })) {
                    ForEach(AttackDirection.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.frame(width:170)
                if let stage {
                    Picker("第 \(stage.id) 段状态",selection:Binding(get:{ states[stage.id] ?? .unknown },set:{ state in
                        var value = report.settings
                        value.possessions[stage.id] = state
                        value.response = nil
                        onChange(value)
                    })) {
                        ForEach(RinkPossession.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.frame(width:200)
                    if report.settings.inherited(stage.id) {
                        Text("沿用上一段").font(.caption).foregroundStyle(.secondary)
                    }
                    Text((states[stage.id] ?? .unknown).priority).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
            }.disabled(busy || preparing).lineLimit(1)
            if !message.isEmpty {
                Text(message).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            } else if report.stages.isEmpty {
                Text("未找到连续滑行的片段。请在“轨迹修正”中框选目标并追踪。").foregroundStyle(.secondary)
            }
        }
        .font(.callout).frame(maxWidth:.infinity,alignment:.leading)
        .padding(.horizontal,12).padding(.vertical,9)
        .background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:10))
        .alert("用 \(ai.provider.rawValue) 复盘 \(possible) 个阶段？",isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button("分析各段",action:onReview)
        } message: {
            Text("将发送匿名站位、路线、各段场上状态和进攻方向。录像、球员姓名和号码留在本机。AI 会为各段选路，说明目标点的好处和与实际滑行的差别。状态不清楚时可保留未确认。")
        }
    }
}

/// The current stage's explanation, placed on the board away from the play so
/// it can be read while the video runs.
struct StageCard: View {
    let stage: ReviewStage
    let verdict: StageVerdict?
    let state: RinkPossession
    @RinkState private var open = true

    var body: some View {
        // The board stays visible through the card, and clicks reach the board
        // except on the collapse button.
        ZStack(alignment:.topTrailing) {
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:6) {
                    Text("第 \(stage.id) 段").fontWeight(.bold)
                    Text(state.rawValue).font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal,6).padding(.vertical,2).background(state.tint.opacity(0.85),in:Capsule())
                    Text(verdict == nil ? "本机推演" : "AI 建议").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength:22)
                }
                if open {
                    Text(verdict?.cue ?? stage.title).font(.headline).fixedSize(horizontal:false,vertical:true)
                    row("局面",stage.observation,color:StageDrawing.actualColor)
                    if let verdict {
                        row("为什么这样滑",verdict.reason,color:.primary)
                        row("到目标点的好处",verdict.target ?? verdict.reason,color:Color(red:0.78,green:0.52,blue:0))
                    } else {
                        row("到目标点的好处",stage.reason,color:Color(red:0.78,green:0.52,blue:0))
                    }
                    row("和实际相比",verdict?.comparison ?? stage.comparison,color:.secondary)
                }
            }
            .allowsHitTesting(false)
            Button { open.toggle() } label: {
                Image(systemName:open ? "chevron.up" : "chevron.down").frame(width:20,height:20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(open ? "收起说明" : "展开说明")
        }
        .font(.callout)
        .padding(10)
        .frame(width:290,alignment:.leading)
        .background(Color(nsColor:.windowBackgroundColor).opacity(0.55),in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(state.tint.opacity(0.45),lineWidth:1))
    }

    private func row(_ title: String, _ text: String, color: Color) -> some View {
        VStack(alignment:.leading,spacing:2) {
            Text(title).font(.caption.bold()).foregroundStyle(color == .primary ? Color.secondary : color)
            Text(text).fixedSize(horizontal:false,vertical:true).lineSpacing(2)
        }
    }

    /// Put the card in the board corner farthest from the routes of this stage.
    static func corner(for stage: ReviewStage) -> Alignment {
        let points = stage.actual + stage.suggested
        guard !points.isEmpty else { return .topTrailing }
        let x = points.map(\.x).reduce(0,+) / CGFloat(points.count)
        let y = points.map(\.y).reduce(0,+) / CGFloat(points.count)
        return Alignment(horizontal: x < 0.5 ? .trailing : .leading, vertical: y < 0.5 ? .bottom : .top)
    }
}
