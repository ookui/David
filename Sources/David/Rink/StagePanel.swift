import SwiftUI

struct StagePanel: View {
    let report: StageReport
    let time: Double
    let number: String
    let busy: Bool
    let preparing: Bool
    let message: String
    let replaying: Bool
    let onChange: (ReviewSettings) -> Void
    let onSelect: (ReviewStage, Bool) -> Void
    let onReview: () -> Void
    let onCancel: () -> Void
    @EnvironmentObject private var ai: AIService
    @RinkState private var explain = false
    @RinkState private var confirm = false

    private var stage: ReviewStage? { report.current(at:time) }
    private var possible: Int { report.stages.filter { !$0.options.isEmpty }.count }
    private var verdicts: Int { report.settings.response?.decisions.count ?? 0 }
    private var identity: String { number.isEmpty ? "目标球员" : "#"+number }

    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:7) {
                Text(identity + " 分段复盘").fontWeight(.semibold)
                ForEach(report.stages) { candidate in
                    Button {
                        onSelect(candidate,false)
                    } label: {
                        HStack(spacing:4) {
                            Text("\(candidate.id)").fontWeight(.bold)
                            Text(candidate.start.formatted(.number.precision(.fractionLength(1)))+"s")
                                .monospacedDigit().font(.caption)
                        }
                        .foregroundStyle(candidate.id == stage?.id ? Color.white : Color.primary)
                        .padding(.horizontal,7).padding(.vertical,4)
                        .background(candidate.id == stage?.id ? Color.rinkAccent : Color.secondary.opacity(0.11),
                                    in:RoundedRectangle(cornerRadius:5))
                    }
                    .buttonStyle(.plain)
                    .help(String(format:"%.2f–%.2f 秒 · ",candidate.start,candidate.end) + candidate.title)
                }
                Spacer(minLength:0)
                if let stage {
                    Button(replaying ? "暂停本段" : "回放本段",systemImage:replaying ? "pause.fill" : "play.fill") {
                        onSelect(stage,true)
                    }
                }
                if busy {
                    ProgressView().controlSize(.small)
                    Button("取消分析",action:onCancel)
                } else {
                    Button(verdicts == 0 ? "AI 分析各段" : "重新分析",systemImage:"sparkles") { confirm = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(preparing || possible == 0)
                }
            }.lineLimit(1)
            HStack(spacing:8) {
                Picker("我方",selection:Binding(get:{report.settings.direction},set:{ direction in
                    var value = report.settings
                    value.direction = direction
                    value.response = nil
                    onChange(value)
                })) {
                    ForEach(AttackDirection.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.frame(width:134)
                if let stage {
                    Picker("本段球权",selection:Binding(get:{report.settings.possessions[stage.id] ?? .unknown},set:{ possession in
                        var value = report.settings
                        value.possessions[stage.id] = possession
                        value.response = nil
                        onChange(value)
                    })) {
                        ForEach(RinkPossession.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.frame(width:162)
                    let verdict = report.decision(stage)
                    Text(verdict == nil ? "本机推演" : "AI 建议")
                        .font(.caption.bold()).padding(.vertical,3).padding(.horizontal,6)
                        .background(Color.rinkAccent.opacity(0.14),in:RoundedRectangle(cornerRadius:4))
                    Text(verdict?.cue ?? stage.title).fontWeight(.semibold)
                    Spacer(minLength:0)
                    Button("看站位与理由") { explain = true }
                        .buttonStyle(.link)
                        .popover(isPresented:$explain) { explanation(stage) }
                }
            }.disabled(busy || preparing).lineLimit(1)
            if !message.isEmpty {
                Text(message).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            } else if let stage {
                let verdict = report.decision(stage)
                Text(verdict?.comparison ?? stage.comparison)
                    .lineLimit(2).fixedSize(horizontal:false,vertical:true)
                    .help(verdict?.reason ?? stage.reason)
            } else {
                Text(report.stages.isEmpty ? "未找到连续滑行的片段。请在“轨迹修正”中框选目标并追踪。" :
                     "当前不在连续轨迹内。点上方任一阶段，查看实际滑行和建议路线。").foregroundStyle(.secondary)
            }
        }
        .font(.callout).frame(maxWidth:.infinity,alignment:.leading)
        .padding(.horizontal,12).padding(.vertical,9)
        .background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:10))
        .alert("用 \(ai.provider.rawValue) 复盘 \(possible) 个阶段？",isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button("分析各段",action:onReview)
        } message: {
            Text("将发送匿名站位、路线、球权和进攻方向。录像、球员姓名和号码留在本机。AI 会为各段选路，说明和实际滑行的差别。球权或方向不清楚时可保留未确认。")
        }
    }

    private func explanation(_ stage: ReviewStage) -> some View {
        let verdict = report.decision(stage)
        return ScrollView {
            VStack(alignment:.leading,spacing:10) {
                Text(String(format:"第 %d 段   %.2f – %.2f 秒",stage.id,stage.start,stage.end))
                    .font(.headline).monospacedDigit()
                Text("实际滑行").fontWeight(.semibold).foregroundStyle(.teal)
                Text(stage.observation)
                Text("建议 · "+stage.title).fontWeight(.semibold)
                Text(verdict?.reason ?? stage.reason)
                Text(verdict?.comparison ?? stage.comparison)
                if let verdict {
                    Divider()
                    Text(verdict.cue).font(.headline)
                    Text((report.settings.response?.model ?? "AI") + " · 已复盘 \(verdicts) / \(possible) 段").foregroundStyle(.secondary)
                } else {
                    Text("这是本机根据站位推演的备选路线。核对阵营、方向和球权后，点“AI 分析各段”查看教练点评。").foregroundStyle(.secondary)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
             .textSelection(.enabled).lineLimit(nil).padding()
        }.frame(width:375,height:300)
    }
}
