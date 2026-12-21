import SwiftUI

/// Keep the current decision in a fixed spot, even on long shifts.
struct StageList: View {
    let report: StageReport
    let time: Double
    let busy: Bool
    let preparing: Bool
    let message: String
    let onChange: (ReviewSettings) -> Void
    let onSelect: (ReviewStage) -> Void
    let onAction: (TacticalAction) -> Void
    let onReview: () -> Void
    let onCancel: () -> Void
    @EnvironmentObject private var ai: AIService
    @RinkState private var confirm = false

    private var current: ReviewStage? { report.current(at:time) }
    private var possible: Int { report.isFilm ? report.batches.count : report.stages.filter(\.canReview).count }
    private var analyzed: Bool { report.settings.film != nil || report.settings.response != nil }
    private var images: Int { report.batches.reduce(0) { $0 + $1.times.count } }
    private var generateLabel: String {
        if report.isFilm { return analyzed ? "重新生成战术路线" : "AI 分析回合并生成路线" }
        return analyzed ? "重新分析" : "AI 分析各段"
    }


    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(report.isFilm ? (analyzed ? "战术回合" : "待分析片段") : "分段").font(.headline)
            if report.isFilm && !analyzed {
                Text("AI 将根据比赛画面判断球权和分工，在同一回合内分别标出接应、接球、持球等动作。").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if report.stages.isEmpty {
                Text(preparing ? "正在核对球员和录像时刻…" :
                     (message.isEmpty ? "未找到连续滑行。请在“片段核验 · 修正轨迹”中框选球员并追踪。" : message))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if !report.stages.isEmpty {
                let active = current
                Menu {
                    ForEach(report.stages) { stage in
                        let state = report.state(stage)
                        Button("第 \(stage.id) 段 · \(clock(stage.start)) · \(stage.actions.isEmpty ? state.rawValue : stage.title)") { onSelect(stage) }
                    }
                } label: {
                    Text(active.map { "第 \($0.id) 段 / \(report.stages.count) · \(clock($0.start))–\(clock($0.end))" }
                         ?? "选择复盘阶段 · 共 \(report.stages.count) 段")
                }
                if let stage = active {
                    detail(stage,state:report.state(stage))
                } else {
                    Text("此刻没有连续的冰刀轨迹，录像会按选定倍速播放。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if busy {
                    HStack { ProgressView().controlSize(.small); Text("正在分析…"); Spacer(); Button("取消",action:onCancel) }
                } else {
                    Button { confirm = true } label: {
                        Label(generateLabel,systemImage:"sparkles").frame(maxWidth:.infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(preparing || possible == 0 || (!report.isFilm && report.settings.direction == .unknown))
                    if !report.isFilm && report.settings.direction == .unknown {
                        Text("先确认我方进攻方向，再让 AI 分析。").font(.caption).foregroundStyle(.orange)
                    } else if preparing {
                        Text("正在更新球员和冰面定位…").font(.caption).foregroundStyle(.secondary)
                    } else if possible == 0 {
                        Text("确认场上状态后，AI 可复核站位和起步证据充足的阶段。")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
        }
        .font(.callout)
        .alert("用 \(ai.provider.rawValue) 分析这段录像？",isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button("开始分析",action:onReview)
        } message: {
            if report.isFilm {
                Text("将分 \(possible) 次发送共 \(images) 张比赛画面及站位、进攻方向和任务标注。画面可能包含其他球员的面部和背号。请确认有权分享。")
            } else {
                Text("将发送演示回合的匿名站位、动作和进攻方向。")
            }
        }
    }

    @ViewBuilder private func detail(_ stage: ReviewStage, state: RinkPossession) -> some View {
        let verdict = report.decision(stage)
        if stage.isFilm && !stage.actions.isEmpty {
            filmDetail(stage)
        } else {
            Picker(stage.isFilm ? "起始球权（可选）" : "场上状态",selection:Binding(get:{ state },set:{ value in
                var settings = report.settings
                settings.possessions[stage.id] = value
                if value.side != .home { settings.tasks?[stage.id] = nil }
                settings.response = nil
                onChange(settings)
            })) {
                ForEach(RinkPossession.allCases,id:\.self) { Text($0.detail).tag($0) }
            }
        }
        if let gain = report.settings.marking(.gained,at:time,in:stage),
           let loss = report.settings.marking(.lost,at:time,in:stage) {
            Menu("从此刻开始新阶段") {
                Button("守转攻") { onChange(gain) }
                Button("攻转守") { onChange(loss) }
            }.help("在球权转换时暂停，按实际起步时刻分段。前后各需至少 1 秒连续轨迹。")
        }
        if report.settings.splits?.contains(stage.start) == true {
            Button("取消此处分段") {
                var settings = report.settings
                settings.splits?.removeAll { $0 == stage.start }
                settings.response = nil
                onChange(settings)
            }.buttonStyle(.link)
        }
        if state.side == .home && stage.actions.isEmpty {
            Picker("本段任务",selection:Binding(get:{ report.settings.tasks?[stage.id] ?? .unknown },set:{ value in
                var settings = report.settings
                if settings.tasks == nil { settings.tasks = [:] }
                settings.tasks?[stage.id] = value
                settings.response = nil
                onChange(settings)
            })) {
                ForEach(AttackTask.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
        }
        if !stage.isFilm && report.settings.inherited(stage.id) {
            Text("沿用上一段的球权。若球权发生变化，请在这里改选。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        if !stage.isFilm { row(stage.reliableIce ? "实际跑位" : "画面定位",stage.observation,StageDrawing.actualColor) }
        if let assessment = stage.assessment, verdict == nil {
            row(assessment.judgment.rawValue,assessment.basis,.primary)
            row(assessment.judgment == .check ? "回看重点" : "下一步",assessment.cue,.secondary)
        }
        if !stage.suggested.isEmpty {
            row("参考路线",stage.comparison + (verdict == nil ? stage.reason : ""),Color(red:0.78,green:0.52,blue:0))
        } else if stage.assessment?.judgment == .adjust && verdict == nil {
            Text("当前画面没有可核对的安全路线，仅提示调整方向。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        if let verdict {
            row("AI 复盘 · " + (report.settings.response?.model ?? ""),verdict.reason + " " + verdict.comparison,.secondary)
            row("给球员的提示",verdict.cue,.primary)
        }
    }

    @ViewBuilder private func filmDetail(_ stage:ReviewStage) -> some View {
        Text(stage.title).font(.headline).fixedSize(horizontal:false,vertical:true)
        Text(stage.observation).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
        ForEach(stage.actions) { action in
            let current = stage.action(at:time)?.time == action.time
            VStack(alignment:.leading,spacing:5) {
                Button { onAction(action) } label: {
                    HStack {
                        Image(systemName:action.video.isEmpty ? "pause.circle" : "arrow.up.right.circle.fill")
                        Text(action.label).bold().lineLimit(2)
                        Spacer(minLength:2)
                        Text(clock(action.time)).monospacedDigit()
                    }
                }
                .buttonStyle(.link)
                .help(action.video.isEmpty ? "定格查看这个动作" : "定格查看金色建议路线")
                Text(action.reason).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                Text(action.cue).fontWeight(.medium).foregroundStyle(.teal).fixedSize(horizontal:false,vertical:true)
                if action.video.isEmpty {
                    Text("仅有文字建议，未取得可用的冰面路线。").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(8)
            .background(current ? Color.accentColor.opacity(0.09) : Color.secondary.opacity(0.05),in:RoundedRectangle(cornerRadius:8))
        }
        if let model = report.settings.film?.model {
            Text("AI 复盘 · " + model).font(.caption).foregroundStyle(.secondary)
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
            ZStack(alignment:.leading) {
                Capsule().fill(Color.secondary.opacity(0.12))
                let active = report.current(at:time)?.id
                ForEach(report.stages) { stage in
                    let x = CGFloat((stage.start - start) / span) * geo.size.width
                    let w = max(4, CGFloat((stage.end - stage.start) / span) * geo.size.width)
                    let on = active == stage.id
                    RoundedRectangle(cornerRadius:3)
                        .fill((report.state(stage)).tint.opacity(on ? 0.95 : 0.55))
                        .overlay {
                            if w >= (stage.id < 10 ? 10 : 17) {
                                Text("\(stage.id)").font(.caption2.bold()).foregroundStyle(.white)
                            }
                        }
                        .frame(width:w,height:on ? 16 : 12)
                        .overlay(alignment:.leading) {
                            ForEach(stage.actions) { action in
                                Circle().fill(action.video.isEmpty ? .white : StageDrawing.suggestedColor)
                                    .frame(width:5,height:5)
                                    .offset(x:max(0,min(w-5,CGFloat((action.time-stage.start)/span)*geo.size.width-2.5)),y:10)
                            }
                        }
                        .offset(x:x)
                        .onTapGesture { onSelect(stage) }
                        .help("第 \(stage.id) 段 · " + (report.state(stage)).rawValue)
                }
            }
        }
        .frame(height:16)
    }
}
