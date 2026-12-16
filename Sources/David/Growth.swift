import SwiftUI

/// The player's record across games and practices: the next goal, how each
/// session's goal went, and every moment with its conclusion.
struct GrowthView: View {
    @EnvironmentObject var store:LibraryStore
    @UIState var chosen:UUID?
    @UIState var topic:Topic?
    @UIState var kind:SessionKind?
    /// Tactics and technique are reviewed separately and read separately here.
    @UIState var lens:TopicKind? = .tactic
    @UIState var filter = 0
    @UIState var renaming = false
    @UIState var newName = ""
    var players:[Player] {
        store.archive.players.filter { p in store.archive.matches.contains { $0.playerID == p.id } }
    }
    var playerID:UUID? {
        if let chosen, players.contains(where: { $0.id == chosen }) { return chosen }
        if let id = store.current?.playerID { return id }
        return store.current?.demo == true ? nil : players.first?.id
    }
    var player:Player? { store.archive.player(playerID) }
    var sessions:[Match] {
        let all: [Match]
        if let id = playerID { all = store.archive.sessions(of:id) }
        else if let g = store.current { all = store.archive.matches.filter { $0.samePlayer(as:g) }.sorted { $0.date > $1.date } }
        else { all = [] }
        return all.filter { kind == nil || $0.kind == kind }
    }
    var items:[(game:Match,clip:Highlight,moment:Moment)] {
        sessions.flatMap { g in g.moments.map { (g,$0.clip,$0.moment) } }
            .filter { lens == nil || $0.moment.topic.kind == lens || (lens == .tactic && $0.moment.topic == .none) }
            .filter { topic == nil || $0.moment.topic == topic }
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                header
                if let player { nextGoal(player) }
                goals
                metrics
                Divider()
                HStack {
                    Picker("类别",selection:$lens) {
                        Text("战术决策").tag(TopicKind.tactic as TopicKind?)
                        Text("技术评判").tag(TopicKind.technique as TopicKind?)
                        Text("全部").tag(nil as TopicKind?)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:260)
                    Spacer()
                    if filter != 0 || topic != nil || kind != nil { Button("清除筛选") { filter = 0; topic = nil; kind = nil } }
                }
                ForEach(sessions) { g in
                    let rows = items.filter { $0.game.id == g.id && selected($0.moment) }
                    if !rows.isEmpty {
                        VStack(alignment:.leading,spacing:12) {
                            HStack {
                                Text("\(shortDate(g.date))    \(g.name)").font(.headline)
                                Text(g.kind.rawValue).font(.caption).padding(.horizontal,6).padding(.vertical,2)
                                    .background(Color.rinkAccent.opacity(0.12),in:Capsule())
                            }
                            if !g.goal.isEmpty { Text("本场目标    " + g.goal.label).foregroundStyle(.secondary) }
                            ForEach(rows,id:\.moment.id) { row in momentRow(row.game,row.clip,row.moment); Divider() }
                        }.padding(16).background(.background,in:RoundedRectangle(cornerRadius:14))
                    }
                }
                if !items.contains(where:{ selected($0.moment) }) {
                    Text("没有符合条件的观察点。在片段复盘中播放到关键时刻，点“添加观察点”，选好主题并记录孩子的回答。").foregroundStyle(.secondary)
                }
            }.padding(26).frame(maxWidth:1240)
        }
        .onChange(of:topic) { _,_ in filter = 0 }
        .onChange(of:lens) { _,_ in filter = 0; topic = nil }
    }
    var header: some View {
        HStack(alignment:.firstTextBaseline) {
            VStack(alignment:.leading,spacing:5) {
                HStack(spacing:10) {
                    if players.count > 1 {
                        Picker("球员",selection:Binding<UUID?>(get:{ playerID },set:{ chosen = $0 })) {
                            ForEach(players) { Text($0.name).tag(Optional($0.id)) }
                        }.labelsHidden().frame(maxWidth:220)
                    } else {
                        Text(player?.name ?? store.current?.identity ?? "成长档案").font(.title.bold())
                    }
                    if let player {
                        Button("重命名…") { newName = player.name; renaming = true }.buttonStyle(.link)
                            .popover(isPresented:$renaming) {
                                HStack {
                                    TextField("球员名称",text:$newName).frame(width:200).onSubmit(rename)
                                    Button("保存",action:rename)
                                }.padding()
                            }
                    }
                }
                let games = sessions.filter { $0.kind == .game }.count
                Text("比赛 \(games) 场 · 训练 \(sessions.count - games) 次 · 观察点 \(items.count) 个").foregroundStyle(.secondary)
            }
            Spacer()
            Picker("类型",selection:$kind) {
                Text("比赛与训练").tag(nil as SessionKind?)
                ForEach(SessionKind.allCases,id:\.self) { Text($0.rawValue).tag(Optional($0)) }
            }.frame(maxWidth:160)
            TopicPicker(title:"全部主题",topic:$topic).frame(maxWidth:200)
        }
    }
    func rename() {
        if let id = playerID { store.renamePlayer(id,to:newName) }
        renaming = false
    }
    func nextGoal(_ player:Player) -> some View {
        let goal = Binding<Goal>(get:{ store.archive.player(player.id)?.nextGoal ?? Goal() },
                                 set:{ store.setNextGoal($0,for:player.id) })
        return VStack(alignment:.leading,spacing:10) {
            Label("下次只试一件事",systemImage:"target").font(.headline)
            HStack(alignment:.top) {
                TopicPicker(title:"选择主题",topic:Binding(get:{ goal.wrappedValue.topic == .none ? nil : goal.wrappedValue.topic },
                                                       set:{ goal.wrappedValue.topic = $0 ?? .none })).frame(width:190)
                TextField("判据，例如 队友控稳球时，先抬头看传球线上有没有人。",text:goal.criterion,axis:.vertical)
                    .textFieldStyle(.roundedBorder).font(.title3)
            }
            Text("导入这名球员的下一段比赛或训练录像时，自动设为那一场的目标。复盘时在同主题的观察点上选“做到了 / 没做到”，下面会统计达成情况。")
                .font(.callout).foregroundStyle(.secondary)
        }.padding(18).background(Color.rinkAccent.opacity(0.1),in:RoundedRectangle(cornerRadius:14))
    }
    @ViewBuilder var goals: some View {
        let rows = sessions.filter { !$0.goal.isEmpty }
        if !rows.isEmpty {
            VStack(alignment:.leading,spacing:10) {
                Text("目标检验").font(.title2.bold())
                Grid(alignment:.leading,horizontalSpacing:18,verticalSpacing:9) {
                    ForEach(rows) { g in
                        GridRow {
                            Text(shortDate(g.date)).monospacedDigit().foregroundStyle(.secondary)
                            Text(g.name).lineLimit(1)
                            Text(g.goal.label).lineLimit(2)
                            if let p = g.goalProgress {
                                Text(p.label).fontWeight(.medium).foregroundStyle(p.judged == 0 ? Color.secondary : Color.rinkAccent)
                            } else {
                                Text("未选主题，无法统计").foregroundStyle(.secondary)
                            }
                            Button("编辑") { store.choose(g); store.editor = MatchDraft(value:g,urls:[],editing:true) }
                                .buttonStyle(.link).disabled(store.busy != nil)
                        }
                    }
                }.padding(16).background(.background,in:RoundedRectangle(cornerRadius:14))
            }
        }
    }
    var metrics: some View {
        let all = items.map(\.moment)
        return VStack(alignment:.leading,spacing:8) {
            HStack(spacing:14) {
                metric("观察点",all.count,1)
                metric("做到了",all.filter { $0.outcome == .done }.count,2)
                metric("没做到",all.filter { $0.outcome == .missed }.count,3)
                metric("已有结论",all.filter { !$0.conclusion.isEmpty }.count,4)
            }
            Text((topic.map { "主题“\($0.rawValue)”下" } ?? "全部主题") + "的人工判断，每个观察点计一次。点击数字筛选，再次点击恢复。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
    func selected(_ m:Moment) -> Bool {
        switch filter {
        case 2: return m.outcome == .done
        case 3: return m.outcome == .missed
        case 4: return !m.conclusion.isEmpty
        default: return true
        }
    }
    func momentRow(_ g:Match,_ c:Highlight,_ m:Moment) -> some View {
        HStack(alignment:.center,spacing:13) {
            if let movie = g.playbackSource(c) {
                Poster(url:movie.url,seconds:m.time).frame(width:106,height:62).clipShape(RoundedRectangle(cornerRadius:8))
            }
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:8) {
                    Text("\(c.favorite ? "★  " : "")\(m.topic.label) · \(clock(m.time))").fontWeight(.medium)
                    if let o = m.outcome { Text(o.rawValue).font(.caption).foregroundStyle(o == .done ? Color.teal : Color.orange) }
                    if c.status != .kept { Text(c.status.rawValue).font(.caption).foregroundStyle(.secondary) }
                }
                if let result = m.assessment {
                    let weak = result.items.filter { $0.rating == .work }.map(\.item)
                    Text("AI 评判    " + result.summary + (weak.isEmpty ? "" : " · 需改进：" + weak.joined(separator: "、")))
                }
                if let summary = m.checkSummary {
                    let wrong = m.checklist.filter { m.result($0.id) == .wrong }.map(\.text)
                    Text("清单    " + summary + (wrong.isEmpty ? "" : " · 需改：" + wrong.joined(separator: "、")))
                }
                if !m.childChoice.isEmpty { Text("孩子    " + m.childChoice) }
                if !m.coachQuestion.isEmpty { Text("问题    " + m.coachQuestion) }
                if !m.coachReply.isEmpty { Text("教练    " + m.coachReply) }
                let ai = c.notes.filter { $0.moment == m.id }.count
                if ai > 0 { Text("AI 回答 \(ai) 条").font(.caption).foregroundStyle(.secondary) }
                if !m.conclusion.isEmpty { Text("结论    " + m.conclusion).fontWeight(.medium).foregroundStyle(Color.rinkAccent) }
            }.textSelection(.enabled)
            Spacer()
            if let other = comparison(g,c,m) {
                Button("同类对照") {
                    store.edit(g.id,c.id) {
                        $0.technique.chooseReference(other.id.uuidString)
                        $0.technique.focus = m.topic.rawValue
                    }
                    store.open(g,c,.technique,moment:m)
                }.help("与另一次同一技术项的片段并排回放")
            }
            Button("回看") {
                store.open(g,c,m.topic.kind == .technique ? .technique : (g.kind == .practice ? .review : .coach),moment:m)
            }
        }
    }
    /// Side-by-side comparison measures technique. Tactical moments are compared by watching them.
    func comparison(_ g:Match,_ c:Highlight,_ m:Moment) -> Highlight? {
        guard m.topic.kind == .technique, c.status == .kept else { return nil }
        return sessions.filter { $0.id != g.id }.flatMap(\.kept).first { $0.topics.contains(m.topic) }
    }
    func metric(_ name:String,_ value:Int,_ index:Int) -> some View {
        Button { filter = filter == index ? 0 : index } label:{
            VStack(alignment:.leading,spacing:6) {
                Text(name).foregroundStyle(.secondary)
                Text("\(value)").font(.system(size:30,weight:.semibold,design:.rounded))
            }.padding(15).frame(maxWidth:.infinity,alignment:.leading)
                .background(.background,in:RoundedRectangle(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).stroke(filter == index ? Color.rinkAccent : .clear,lineWidth:2))
        }.buttonStyle(.plain)
    }
}

/// Topic menu grouped into tactics and technique.
struct TopicPicker: View {
    let title: String
    @Binding var topic: Topic?
    var body: some View {
        Picker("主题",selection:$topic) {
            Text(title).tag(nil as Topic?)
            ForEach(TopicKind.allCases,id:\.self) { kind in
                Section(kind.rawValue) { ForEach(kind.topics,id:\.self) { Text($0.rawValue).tag(Optional($0)) } }
            }
        }.labelsHidden()
    }
}
