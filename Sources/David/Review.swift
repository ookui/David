import SwiftUI

struct SourceView: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    let movie: MovieSource
    @UIState var time = 0.0
    private var interval: Double? { store.preferences.scanInterval == 0 ? nil : store.preferences.scanInterval }
    private var pad: Int { store.preferences.padding }
    @UIState var a:Double?
    @UIState var b:Double?
    @UIState private var trackedBoxes: [PlayerBox] = []
    private struct SourceTrack: Equatable {
        let id: UUID
        let start, end: Double
        let modified: Bool
        let boxes: [PlayerBox]
    }
    private var tracks: [SourceTrack] {
        game.clips.compactMap { clip in
            guard clip.sourceID == movie.id, clip.status != .excluded, !clip.boxes.isEmpty else { return nil }
            return SourceTrack(id: clip.id, start: clip.start, end: clip.end,
                               modified: clip.modified, boxes: clip.boxes)
        }
    }
    var strokes: Binding<[VideoStroke]> {
        Binding(get:{movie.strokes},set:{ value in store.update(game.id) { g in
            if let i = g.movies.firstIndex(where:{$0.id == movie.id}) { g.movies[i].strokes = value }
        } })
    }
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Picker("原片",selection:Binding<UUID>(get:{ movie.id },set:{store.seek = 0;store.movieID = $0})) {
                        ForEach(game.movies) { m in Text("\(m.label) · \(clock(m.duration))").tag(m.id) }
                    }.frame(maxWidth:230)
                    Text(movie.url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                ReviewPlayer(url:movie.url,start:0,end:movie.duration,time:$time,boxes:trackedBoxes,number:game.number,showTrail:false,ink:strokes,
                    onSeed:{ store.track(game,movie:movie,clip:nil,seed:$0) },
                    onBookmark:{ store.mark(game,movie,at:$0) },
                    onAsk:{ t in
                        // Ask about the clip that already covers this moment; cut one only if none does.
                        let c = store.covering(game,movie,at:t) ?? store.capture(game,movie,at:t)
                        store.ask(game,c,time:t)
                    }, advice: game.clips.filter { $0.sourceID == movie.id && $0.status != .excluded }.flatMap { $0.board.videoAdvice })
                HStack {
                    Button(a.map { "起点  " + clock($0) } ?? "设为起点") { a = time }
                    Button(b.map { "终点  " + clock($0) } ?? "设为终点") { b = time }
                    Button("保存选段") {
                        if let a, let b, b > a { store.capture(game,movie,at:(a+b)/2,bounds:a...b) }
                    }.disabled((b ?? 0)-(a ?? movie.duration) < 0.15)
                    Spacer()
                    Button("剪下前后 5 秒") { store.capture(game,movie,at:time) }
                }
                Text("背号看不清时，暂停并框选球员，可向前后各追踪 12 秒。播放器中的“标记”会在覆盖此刻的片段里加一个观察点，没有片段时先剪下前后 5 秒。")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text("查找球员").font(.title2.bold())
                    Text(game.identity).font(.headline)
                    Button("编辑信息与录像…") { store.editor = MatchDraft(value:game,urls:[],editing:true) }.disabled(store.busy != nil)
                    Divider()
                    Text("采样间隔 \((interval ?? movie.preferredInterval).formatted()) 秒 · 前后各留 \(pad) 秒")
                        .font(.callout).foregroundStyle(.secondary)
                    SettingsLink { Label("识别与剪辑设置",systemImage:"gearshape") }.buttonStyle(.link)
                    if game.number.isEmpty {
                        Text("没有填写背号，无法自动识别。可暂停后框选球员，或设起点和终点手动剪辑。在“编辑信息与录像”中补填背号后可自动识别。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    VStack(spacing:10) {
                        Button { store.scan(game,movies:[movie],interval:interval,pad:Double(pad)) } label:{
                            Label(movie.scanned ? "重新识别本段" : "识别当前录像",systemImage:"viewfinder").frame(maxWidth:.infinity)
                        }.controlSize(.large).buttonStyle(.borderedProminent)
                        if game.movies.count > 1 {
                            Button("识别全部 \(game.movies.count) 段录像") { store.scan(game,movies:game.movies,interval:interval,pad:Double(pad)) }
                        }
                    }.disabled(store.busy != nil || game.number.isEmpty)
                    Text("先按队服主色筛选，再读取背号。没有识别到目标时，可从下方候选中选择。")
                        .foregroundStyle(.secondary).font(.callout).lineSpacing(3)
                    CandidateView(game:game,movie:movie,time:$time)
                    Divider()
                    Text("已提取 \(game.clips.count) 段").font(.headline)
                    ForEach(game.timeline) { c in
                        Button { store.open(game,c) } label:{
                            HStack {
                                Text(game.source(c.sourceID)?.label ?? "")
                                Text(c.range).monospacedDigit()
                                Spacer()
                                Circle().fill(c.status.color).frame(width:8,height:8)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(c.status.rawValue)
                    }
                }.padding(18)
            }.frame(width:253)
        }
        .onChange(of: tracks, initial: true) { _, _ in
            let selected = game.clips.filter { $0.sourceID == movie.id && $0.status != .excluded }
            trackedBoxes = game.reel(selected).flatMap(\.boxes)
        }
        .onAppear { time = store.seek ?? 0; store.seek = nil }
    }
}

struct ReviewDesk: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    let movie: MovieSource
    @Binding var clip: Highlight
    @UIState var time:Double = 0
    @UIState var filter = "全部"
    @UIState var delete = false
    @UIState var detailOpen = true
    var visible:[Highlight] {
        game.timeline.filter { c in
            switch filter {
            case "全部": return c.status != .excluded
            case "收藏": return c.favorite && c.status != .excluded
            case "有观察点": return !c.moments.isEmpty && c.status != .excluded
            default: return filter == c.status.rawValue
            }
        }
    }
    /// The moment being edited: the one chosen in the list, otherwise the first.
    var selected: Int? {
        clip.moments.firstIndex { $0.id == store.momentID } ?? (clip.moments.isEmpty ? nil : 0)
    }
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:12) {
                ReviewPlayer(url:movie.url,start:clip.start,end:clip.end,time:$time,boxes:clip.boxes,number:game.number,
                             showTrail:store.section == .track,ink:$clip.ink,
                             onSeed:{ store.track(game,movie:movie,clip:clip,seed:$0) },
                             onBookmark:{ store.addMoment(game,clip,at:$0) },
                             onAsk:{ store.ask(game,clip,time:$0) }, advice:clip.board.videoAdvice).id(clip.id)
                HStack(spacing:10) {
                    Button { store.addMoment(game,clip,at:time) } label:{ Label("在 \(clock(time)) 添加观察点",systemImage:"plus.bubble") }
                    Button { time = clip.keyTime } label:{ Label(clock(clip.keyTime),systemImage:"scope") }.help("回到关键时刻")
                    Spacer()
                    Button { detailOpen.toggle() } label:{Image(systemName:"sidebar.right")}.help("显示或隐藏右侧面板")
                }
                strip
            }.padding(16)
            if detailOpen {
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        if store.section == .track { track }
                        else {
                            identity
                            Divider()
                            moments
                            Divider()
                            cutting
                        }
                    }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
                }.frame(width:290).textFieldStyle(.roundedBorder)
            }
        }
        .onChange(of:clip.id, initial:true) { _,_ in
            if let seek = store.seek { time = seek; store.seek = nil }
            else { time = clip.decision ?? (clip.status == .pending ? clip.keyTime : clip.start) }
        }
        .onChange(of:store.section) { _,_ in detailOpen = true }
        .confirmationDialog("删除这个片段及其记录？",isPresented:$delete) {
            Button("删除片段",role:.destructive) {
                let id = clip.id
                store.update(game.id) { $0.clips.removeAll { $0.id == id } }
                if let updated = store.current { store.open(updated) }
            }
        } message:{ Text("观察点和 AI 记录一并删除，原片保留。") }
    }
    var strip: some View {
        VStack(spacing:9) {
            HStack {
                Text("片段").font(.headline)
                Picker("筛选",selection:$filter) {
                    ForEach(["全部","收藏","有观察点"] + ReviewStatus.allCases.map(\.rawValue),id:\.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width:110)
                Text("\(visible.count) 段").foregroundStyle(.secondary)
                Spacer()
                Text("是本人 \(game.kept.count) 段").foregroundStyle(.secondary)
                Button("下一段待核验") { next() }.disabled(!game.clips.contains { $0.id != clip.id && $0.status == .pending })
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(spacing:10) {
                        ForEach(visible) { item in
                            if let src = game.playbackSource(item) {
                                Button { store.choose(game,clip:item) } label:{
                                    VStack(alignment:.leading,spacing:5) {
                                        Poster(url:src.url,seconds:item.keyTime).frame(width:128,height:68)
                                            .overlay(alignment:.topTrailing) {
                                                HStack(spacing:3) {
                                                    if !item.moments.isEmpty { Text("\(item.moments.count)").font(.caption2.bold()).padding(.horizontal,5).background(.ultraThinMaterial,in:Capsule()) }
                                                    if item.favorite { Image(systemName:"star.fill").foregroundStyle(.yellow) }
                                                }.padding(5)
                                            }.clipShape(RoundedRectangle(cornerRadius:7))
                                        HStack(spacing:5) {
                                            Circle().fill(item.status.color).frame(width:7,height:7)
                                            Text(src.label).lineLimit(1)
                                            Spacer()
                                            Text(clock(item.start)).monospacedDigit()
                                        }.font(.caption)
                                    }.padding(5).frame(width:138).background(item.id == clip.id ? Color.accentColor.opacity(0.13) : Color.clear,in:RoundedRectangle(cornerRadius:10))
                                        .overlay(RoundedRectangle(cornerRadius:10).stroke(item.id == clip.id ? Color.accentColor : .clear,lineWidth:1.5))
                                }.buttonStyle(.plain).help("\(item.status.rawValue) · \(item.topicLabel)").id(item.id)
                            }
                        }
                        if visible.isEmpty { Text("当前筛选下没有片段。").foregroundStyle(.secondary) }
                    }.padding(2)
                }.frame(height:107).onChange(of:clip.id,initial:true) { _,id in proxy.scrollTo(id,anchor:.center) }
            }
        }
    }
    func next() {
        let pending = game.timeline.filter { $0.status == .pending && $0.id != clip.id }
        let after = game.timeline.drop(while: { $0.id != clip.id }).dropFirst().first(where: { $0.status == .pending })
        if let c = after ?? pending.first { store.choose(game,clip:c) }
    }
    @ViewBuilder var identity: some View {
        Text("身份核验").font(.title3.bold())
        Text("只判断画面中标记的是不是孩子本人。值不值得复盘，用收藏和观察点表示。")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        Picker("核验",selection:$clip.status) {
            ForEach(ReviewStatus.allCases,id:\.self) { s in Text(s.rawValue).tag(s) }
        }.pickerStyle(.segmented).labelsHidden()
        if clip.status == .pending {
            Button("是本人，看下一段") { clip.status = .kept; next() }.buttonStyle(.borderedProminent)
        }
        if clip.confidence != nil {
            Text("背号候选共 \(clip.boxes.filter(\.numberSeen).count) 处。在播放器的更多菜单逐处查看，排除误识别和替补席画面。").font(.callout).foregroundStyle(.secondary)
        }
        if let saved = clip.analysis, saved.covers(clip) {
            Label("分析片段已保存", systemImage:"checkmark.circle").foregroundStyle(.secondary)
                .font(.caption).help(saved.url.path)
        } else if clip.status == .kept && !game.demo {
            if AnalysisMedia.eligible(game, clip) {
                Button("保存分析片段") { store.saveAnalysis(game, clip) }.disabled(store.busy != nil)
            } else {
                Text("在“轨迹修正”中框选球员后才能保存分析片段。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder var moments: some View {
        HStack {
            Text("观察点").font(.title3.bold())
            Spacer()
            Button { store.addMoment(game,clip,at:time) } label:{ Image(systemName:"plus") }.help("在当前时刻添加观察点")
        }
        if !game.goal.isEmpty {
            Label("本场目标 · " + game.goal.label,systemImage:"target").font(.callout).foregroundStyle(Color.rinkAccent)
                .fixedSize(horizontal:false,vertical:true)
        }
        if clip.moments.isEmpty {
            Text("播放到孩子做决定或做动作的时刻，点“添加观察点”或播放器的“标记”。一个片段可以有多个观察点。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        ForEach(clip.moments) { m in
            Button {
                store.momentID = m.id
                time = m.time
            } label: {
                HStack(spacing:8) {
                    Text(clock(m.time)).monospacedDigit()
                    Text(m.topic.rawValue).lineLimit(1)
                    Spacer()
                    if let o = m.outcome { Text(o.rawValue).font(.caption).foregroundStyle(o == .done ? Color.teal : Color.orange) }
                }.padding(.horizontal,7).padding(.vertical,5)
                    .background(clip.moments.firstIndex(where:{ $0.id == m.id }) == selected ? Color.accentColor.opacity(0.13) : Color.clear,in:RoundedRectangle(cornerRadius:7))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        if let i = selected { editor(i) }
        let loose = clip.notes.filter { note in !clip.moments.contains { $0.id == note.moment } }
        if !loose.isEmpty || !(clip.board.advice ?? []).isEmpty {
            Divider()
            Text("其他 AI 记录").font(.headline)
            ForEach(clip.board.advice ?? []) { advice in
                Button { store.showAdvice(match:game.id, clip:clip.id, id:advice.id) } label: {
                    Label("\(clock(advice.time)) · \(advice.label)", systemImage:"arrow.up.forward.circle")
                }.buttonStyle(.link)
            }
            ForEach(loose) { note in noteView(note) }
        }
    }
    @ViewBuilder func editor(_ i: Int) -> some View {
        let m = $clip.moments[i]
        let current = clip.moments[i]
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("\(clock(current.time)) 的观察").font(.headline)
                Spacer()
                Button("移到 \(clock(time))") { m.wrappedValue.time = time; clip.moments.sort { $0.time < $1.time } }
                    .buttonStyle(.link).disabled(abs(time - current.time) < 0.05)
            }
            Picker("主题",selection:m.topic) {
                Text(Topic.none.rawValue).tag(Topic.none)
                ForEach(TopicKind.allCases,id:\.self) { kind in
                    Section(kind.rawValue) { ForEach(kind.topics,id:\.self) { Text($0.rawValue).tag($0) } }
                }
            }
            Text(current.topic.question).font(.callout).lineSpacing(3).fixedSize(horizontal:false,vertical:true)
            if current.topic.kind == .technique || current.assessment != nil {
                if let result = current.assessment {
                    VStack(alignment:.leading,spacing:3) {
                        Text("AI 评判 · " + result.summary).font(.callout).fixedSize(horizontal:false,vertical:true)
                        Text("最需要改 · " + result.priority).font(.callout).foregroundStyle(Color.rinkAccent)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }
                HStack {
                    Text(current.checkSummary.map { "要点 · " + $0 } ?? (current.assessment == nil ? "尚未评判" : "")).font(.callout)
                    Spacer()
                    Button(current.assessment == nil ? "去技术分析评判" : "查看评判") { store.momentID = current.id; store.section = .technique }
                }
            }
            TextField("孩子先说自己的选择或感受",text:m.childChoice,axis:.vertical).lineLimit(2...6)
            TextField("本段位置与分工",text:$clip.role,prompt:Text(game.role.isEmpty ? "本段位置与分工" : game.role))
            Picker("做到了吗",selection:m.outcome) {
                Text("未判断").tag(nil as MomentOutcome?)
                ForEach(MomentOutcome.allCases,id:\.self) { Text($0.rawValue).tag(Optional($0)) }
            }.pickerStyle(.segmented)
            if current.topic != .none && current.topic == game.goal.topic {
                Text("计入本场目标的达成统计。").font(.caption).foregroundStyle(.secondary)
            }
            TextField("想问教练的问题",text:m.coachQuestion,axis:.vertical).lineLimit(1...5)
            TextField("教练的回答",text:m.coachReply,axis:.vertical).lineLimit(2...6)
            Button { store.ask(game,clip,time:current.time) } label:{ Label("就这一刻问 AI",systemImage:"sparkles") }
            ForEach(clip.notes.filter { $0.moment == current.id }) { note in noteView(note) }
            Text("结论").font(.headline).padding(.top,4)
            TextField("从孩子、教练或 AI 的话里采纳一句：下次要做到什么",text:m.conclusion,axis:.vertical).lineLimit(2...5)
            HStack {
                Button("设为下次目标") {
                    guard let player = game.playerID else { return }
                    store.setNextGoal(Goal(topic:current.topic,criterion:current.conclusion),for:player)
                    store.notice = "已设为下次目标。导入这名球员的下一段录像时会自动带入。"
                }.disabled(current.conclusion.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || game.playerID == nil)
                Spacer()
                Button("删除",role:.destructive) { store.removeMoment(game,clip,current.id) }
            }
        }.padding(12).background(Color.rinkAccent.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
    }
    @ViewBuilder func noteView(_ note: AnalysisNote) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Button("\(note.module) · \(clock(note.time))") { time = note.time }.buttonStyle(.link)
            Text(note.model).font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("查看原问题") { Text(note.question).textSelection(.enabled).font(.callout) }
            Text(note.reply).textSelection(.enabled).lineSpacing(4).font(.callout)
        }
    }
    @ViewBuilder var cutting: some View {
        Text("剪辑").font(.title3.bold())
        HStack {
            Button("设为起点") { clip.start = time; clip.modified = true }.disabled(time >= clip.end-0.2)
            Button("设为终点") { clip.end = time; clip.modified = true }.disabled(time <= clip.start+0.2)
        }
        HStack {
            let lower = game.source(movie.id)?.url == movie.url ? 0 : (clip.analysis?.start ?? clip.start)
            Button("向前加 5 秒") { clip.start = max(lower,clip.start-5); clip.modified = true }.disabled(clip.start <= lower)
            Button("向后加 5 秒") { clip.end = min(movie.duration,clip.end+5); clip.modified = true }.disabled(clip.end >= movie.duration)
        }
        Button("删除片段…",role:.destructive) { delete = true }.disabled(store.busy != nil)
    }
    @ViewBuilder var track: some View {
        Text("修正球员轨迹").font(.title3.bold())
        Text("圆圈标出球员脚下位置。只看到上身时，仅显示头顶号码。轨迹显示最近 3 秒画面内的移动，包含镜头移动。").foregroundStyle(.secondary)
        Text("\(clip.boxes.count) 个定位点").font(.headline)
        Text("标错或丢失时，暂停后在播放器中选择框选工具，拖框圈住球员全身，自动向前、向后追踪。").font(.callout)
        let available = clip.boxes.filter { (clip.start...clip.end).contains($0.time) && $0.confidence >= 0.55 }
        let anchors = available.filter { $0.numberSeen || $0.selected == true }
        if let seed = (anchors.isEmpty ? available : anchors).min(by: { abs($0.time-time) < abs($1.time-time) }) {
            Button("从定位点重新追踪") { store.track(game,movie:movie,clip:clip,seed:seed) }.disabled(store.busy != nil)
        }
        if let previous = store.undoBoxes[clip.id] {
            Button("撤销轨迹修正") {
                clip.boxes = previous.boxes
                clip.modified = previous.modified
                clip.decision = previous.decision
                store.undoBoxes[clip.id] = nil
            }.disabled(store.busy != nil)
        }
    }
}
