import SwiftUI

/// Tactical decision points of a clip: the child's own answer first, then the
/// coach and AI, then one conclusion that can become the next goal.
struct TacticalMoments: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    @Binding var clip: Highlight
    let time: Double
    let seek: (Double) -> Void
    @UIState private var opinions = false

    private var indices: [Int] { clip.moments.indices.filter { clip.moments[$0].topic.kind != .technique } }
    private var selected: Int? {
        if let id = store.momentID, let i = clip.moments.firstIndex(where: { $0.id == id }), indices.contains(i) { return i }
        return indices.first
    }

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("决策点").font(.headline)
                Spacer()
                Button("在 \(clock(time)) 添加") {
                    store.addMoment(game,clip,at:time,topic:game.goal.topic.kind == .tactic ? game.goal.topic : Topic.none)
                }
            }
            if indices.isEmpty {
                Text("停在孩子做决定的一刻，添加决策点。先让他说自己的选择，再看教练和 AI 的意见。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            ForEach(indices,id:\.self) { i in
                let m = clip.moments[i]
                Button {
                    store.momentID = m.id
                    seek(m.time)
                } label: {
                    HStack(spacing:6) {
                        Text(clock(m.time)).monospacedDigit()
                        Text(m.topic.rawValue).lineLimit(1)
                        Spacer(minLength:0)
                        if let o = m.outcome { Text(o.rawValue).font(.caption).foregroundStyle(o == .done ? Color.teal : Color.orange) }
                    }
                    .padding(.horizontal,6).padding(.vertical,4)
                    .background(i == selected ? Color.accentColor.opacity(0.12) : Color.clear,in:RoundedRectangle(cornerRadius:6))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if let i = selected { editor(i) }
        }
        .font(.callout)
        .textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private func editor(_ i: Int) -> some View {
        let m = $clip.moments[i]
        let current = clip.moments[i]
        VStack(alignment:.leading,spacing:8) {
            Picker("主题",selection:m.topic) {
                Text(Topic.none.rawValue).tag(Topic.none)
                ForEach(Topic.tactics,id:\.self) { Text($0.rawValue).tag($0) }
            }
            Text(current.topic.question).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            TextField("孩子先说自己的选择",text:m.childChoice,axis:.vertical).lineLimit(2...5)
            if !game.goal.isEmpty && game.goal.topic == current.topic {
                Text("本场目标 · " + game.goal.label).font(.caption).foregroundStyle(Color.rinkAccent)
                    .fixedSize(horizontal:false,vertical:true)
            }
            Picker("做到了吗",selection:m.outcome) {
                Text("未判断").tag(nil as MomentOutcome?)
                ForEach(MomentOutcome.allCases,id:\.self) { Text($0.rawValue).tag(Optional($0)) }
            }.pickerStyle(.segmented)
            Text("判断后会进入“本场小结 · 给孩子看”。").font(.caption).foregroundStyle(.secondary)
            TextField("一句结论：下次要做到什么",text:m.conclusion,axis:.vertical).lineLimit(1...4)
            DisclosureGroup("教练和 AI 的意见",isExpanded:$opinions) {
              VStack(alignment:.leading,spacing:8) {
            TextField("想问教练的问题",text:m.coachQuestion,axis:.vertical).lineLimit(1...4)
            TextField("教练的回答",text:m.coachReply,axis:.vertical).lineLimit(1...5)
            Button { store.ask(game,clip,time:current.time,moment:current.id) } label: {
                Label("就这一刻问 AI",systemImage:"sparkles")
            }
            ForEach(clip.tacticalNotes.filter { $0.moment == current.id }) { note in
                VStack(alignment:.leading,spacing:3) {
                    Text("\(note.module) · \(note.model)").font(.caption2).foregroundStyle(.secondary)
                    Text(note.reply).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }
            }
              }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,6)
            }
            HStack {
                Button("设为下次目标") {
                    guard let player = game.playerID else { return }
                    store.setNextGoal(Goal(topic:current.topic,criterion:current.conclusion),for:player)
                    store.notice = "已设为下次目标。导入这名球员的下一段录像时会自动带入。"
                }.disabled(current.conclusion.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || game.playerID == nil)
                Spacer()
                Button("删除",role:.destructive) { store.removeMoment(game,clip,current.id) }
            }
        }
        .padding(10)
        .background(Color.rinkAccent.opacity(0.06),in:RoundedRectangle(cornerRadius:8))
    }
}
