import SwiftUI

struct GrowthView: View {
    @EnvironmentObject var store:LibraryStore
    @Binding var game:Match
    @UIState var topic:Topic?
    @UIState var filter = 0
    var matches:[Match] {
        store.archive.matches.filter { $0.samePlayer(as:game) }.sorted { $0.date > $1.date }
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                HStack {
                    VStack(alignment:.leading,spacing:5) {
                        Text(game.identity).font(.title.bold())
                        Text("共 \(matches.count) 场 · 按球员名称关联，姓名为空时按球队与背号关联").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("主题",selection:$topic) {
                        Text("全部主题").tag(nil as Topic?)
                        ForEach(Topic.allCases,id:\.self) { t in Text(t.rawValue).tag(Optional(t)) }
                    }.frame(maxWidth:220)
                }
                VStack(alignment:.leading,spacing:10) {
                    Label("下一场只试一件事",systemImage:"target").font(.headline)
                    TextField("例如 队友控稳球，我先看传球线上有没有人。",text:$game.focus,axis:.vertical)
                        .textFieldStyle(.roundedBorder).font(.title3)
                    if let last = matches.first(where: { $0.date < game.date && !$0.focus.isEmpty }) {
                        Text("上次目标 · \(last.name)    \(last.focus)").foregroundStyle(.secondary)
                    }
                }.padding(18).background(Color.rinkAccent.opacity(0.1),in:RoundedRectangle(cornerRadius:14))
                let verified = game.kept.filter { $0.topic == .support && $0.opportunity }
                HStack(spacing:14) {
                    metric("接应机会",verified.count,1)
                    metric("滑出空当",verified.filter(\.action).count,2)
                    metric("接到球",verified.filter(\.received).count,3)
                    metric("画面不清",game.clips.filter { $0.status == .unclear }.count,4)
                }
                Text("以上为本场人工标记的回合数，每段计一次。接应统计只含已确认的无球接应机会。点击数字筛选，再次点击恢复。")
                    .font(.callout).foregroundStyle(.secondary)
                Divider()
                HStack {
                    Text(filter == 0 ? "跨场回看" : "本场回合").font(.title2.bold())
                    Spacer()
                    if filter != 0 || topic != nil { Button("清除筛选") { filter = 0; topic = nil } }
                }
                ForEach(matches) { g in
                    let rows = g.timeline.filter { selected($0,gameID:g.id) }
                    if !rows.isEmpty {
                        VStack(alignment:.leading,spacing:12) {
                            Text("\(shortDate(g.date))    \(g.name)").font(.headline)
                            if !g.focus.isEmpty { Text("练习目标    " + g.focus).foregroundStyle(.secondary) }
                            ForEach(rows) { c in
                                HStack(alignment:.center,spacing:13) {
                                    if let movie = g.playbackSource(c) {
                                        Poster(url:movie.url,seconds:c.keyTime).frame(width:106,height:62).clipShape(RoundedRectangle(cornerRadius:8))
                                    }
                                    VStack(alignment:.leading,spacing:4) {
                                        Text("\(c.favorite ? "★  " : "")\(c.topic.rawValue) · \(c.range) · \(c.status.rawValue)").fontWeight(.medium)
                                        if !c.childChoice.isEmpty { Text("我的选择    " + c.childChoice) }
                                        if !c.coachQuestion.isEmpty { Text("问题    " + c.coachQuestion) }
                                        if !c.coachReply.isEmpty { Text("教练    " + c.coachReply).foregroundStyle(Color.rinkAccent) }
                                        if !c.technique.notes.isEmpty { Text("\(c.technique.focus)    \(c.technique.notes)") }
                                        if let speed = c.technique.speed { Text(String(format:"区间平均速度    %.2f m/s",speed)) }
                                    }.textSelection(.enabled)
                                    Spacer()
                                    if let other = comparison(g,c) {
                                        Button("同类对照") {
                                            store.edit(g.id,c.id) { $0.technique.chooseReference(other.id.uuidString) }
                                            store.open(g,c,.technique)
                                        }.help("与另一场同主题的已确认片段并排回放")
                                    }
                                    Button("回看") { store.open(g,c) }
                                }
                                Divider()
                            }
                        }.padding(16).background(.background,in:RoundedRectangle(cornerRadius:14))
                    }
                }
                if !matches.contains(where:{ g in g.clips.contains { selected($0,gameID:g.id) } }) {
                    Text("没有符合条件的回合。可在个人回放中确认片段、选择主题并记录孩子的选择。").foregroundStyle(.secondary)
                }
            }.padding(26).frame(maxWidth:1240)
        }.onChange(of:topic) { _,_ in filter = 0 }
    }
    func selected(_ c:Highlight,gameID:UUID) -> Bool {
        if filter == 0 { return [.kept,.unclear].contains(c.status) && (topic == nil || topic == c.topic) }
        if gameID != game.id { return false }
        if filter == 4 { return c.status == .unclear }
        return c.status == .kept && c.topic == .support && c.opportunity && (filter == 1 || (filter == 2 && c.action) || (filter == 3 && c.received))
    }
    func comparison(_ g:Match,_ c:Highlight) -> Highlight? {
        guard c.topic != .none, c.status == .kept else { return nil }
        return matches.filter { $0.id != g.id }.flatMap(\.kept).first(where: { $0.topic == c.topic })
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
