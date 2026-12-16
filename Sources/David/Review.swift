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
                    onBookmark:{ store.capture(game,movie,at:$0) },
                    onAsk:{ t in
                        let c = store.capture(game,movie,at:t,favorite:false)
                        store.ask(game,c,time:t)
                    }, advice: game.clips.filter { $0.sourceID == movie.id && $0.status != .excluded }.flatMap { $0.board.videoAdvice })
                HStack {
                    Button(a.map { "起点  " + clock($0) } ?? "设为起点") { a = time }
                    Button(b.map { "终点  " + clock($0) } ?? "设为终点") { b = time }
                    Button("保存选段") {
                        if let a, let b, b > a { store.capture(game,movie,at:(a+b)/2,favorite:false,bounds:a...b) }
                    }.disabled((b ?? 0)-(a ?? movie.duration) < 0.15)
                    Spacer()
                    Button("收藏前后 5 秒") { store.capture(game,movie,at:time) }
                }
                Text("背号看不清时，暂停并框选球员，可向前后各追踪 12 秒。也可以先设起点和终点，再到个人回放中校正。")
                    .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal:false,vertical:true)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text("查找球员").font(.title2.bold())
                    Text(game.identity).font(.headline)
                    Button("编辑比赛与录像…") { store.editor = MatchDraft(value:game,urls:[],editing:true) }.disabled(store.busy != nil)
                    Divider()
                    Text("采样间隔 \((interval ?? movie.preferredInterval).formatted()) 秒 · 前后各留 \(pad) 秒")
                        .font(.callout).foregroundStyle(.secondary)
                    SettingsLink { Label("识别与剪辑设置",systemImage:"gearshape") }.buttonStyle(.link)
                    VStack(spacing:10) {
                        Button { store.scan(game,movies:[movie],interval:interval,pad:Double(pad)) } label:{
                            Label(movie.scanned ? "重新识别本段" : "识别当前录像",systemImage:"viewfinder").frame(maxWidth:.infinity)
                        }.controlSize(.large).buttonStyle(.borderedProminent)
                        if game.movies.count > 1 {
                            Button("识别全部 \(game.movies.count) 段录像") { store.scan(game,movies:game.movies,interval:interval,pad:Double(pad)) }
                        }
                    }.disabled(store.busy != nil)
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
            default: return filter == c.status.rawValue
            }
        }
    }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Text(game.identity).font(.headline)
                Text(movie.label).foregroundStyle(.secondary)
                Text(clip.range).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("查看原片") { store.movieID = movie.id; store.seek = time; store.section = .source }
                Button { clip.favorite.toggle() } label:{ Image(systemName:clip.favorite ? "star.fill" : "star") }.help("收藏当前片段")
                Button { detailOpen.toggle() } label:{Image(systemName:"sidebar.right")}.help("显示或隐藏复盘笔记")
            }.padding(.horizontal,18).padding(.vertical,11)
            Divider()
            HStack(spacing:0) {
                VStack(alignment:.leading,spacing:12) {
                    ReviewPlayer(url:movie.url,start:clip.start,end:clip.end,time:$time,boxes:clip.boxes,number:game.number,
                                 showTrail:store.section == .track,ink:$clip.ink,
                                 onSeed:{ store.track(game,movie:movie,clip:clip,seed:$0) },
                                 onBookmark:{ store.capture(game,movie,at:$0) },
                                 onAsk:{ store.ask(game,clip,time:$0) }, advice:clip.board.videoAdvice).id(clip.id)
                    HStack(spacing:10) {
                        Button("记为决策点") { clip.decision = time }
                        Button { time = clip.keyTime } label:{ Label(clock(clip.keyTime),systemImage:"scope") }
                        Spacer()
                        Button("战术白板") { store.seek = time; store.section = .rink }
                        Button("个人技术分析") { store.section = .technique }
                    }
                    strip
                }.padding(16)
                if detailOpen {
                    Divider()
                    ScrollView {
                        VStack(alignment:.leading,spacing:14) {
                            if store.section == .track { track }
                            else { confirmation }
                            Divider()
                            reviewNotes
                            Divider(); coach
                        }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(width:265).textFieldStyle(.roundedBorder)
                }
            }
        }
        .onChange(of:clip.id, initial:true) { _,_ in time = clip.decision ?? (clip.status == .pending ? clip.keyTime : clip.start) }
        .onChange(of:store.section) { _,_ in detailOpen = true }
        .confirmationDialog("删除这个片段及其记录？",isPresented:$delete) {
            Button("删除片段",role:.destructive) {
                let id = clip.id
                store.update(game.id) { $0.clips.removeAll { $0.id == id } }
                if let updated = store.current { store.open(updated) }
            }
        } message:{ Text("保留原片。") }
    }
    var strip: some View {
        VStack(spacing:9) {
            HStack {
                Text("片段").font(.headline)
                Picker("筛选",selection:$filter) {
                    ForEach(["全部","收藏"] + ReviewStatus.allCases.map(\.rawValue),id:\.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width:106)
                Text("\(visible.count) 段").foregroundStyle(.secondary)
                Spacer()
                Text("已确认 \(game.kept.count) 段").foregroundStyle(.secondary)
                Button("下一段待确认") { next() }.disabled(!game.clips.contains { $0.id != clip.id && $0.status == .pending })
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
                                                if item.favorite { Image(systemName:"star.fill").foregroundStyle(.yellow).padding(5) }
                                            }.clipShape(RoundedRectangle(cornerRadius:7))
                                        HStack(spacing:5) {
                                            Circle().fill(item.status.color).frame(width:7,height:7)
                                            Text(src.label).lineLimit(1)
                                            Spacer()
                                            Text(clock(item.start)).monospacedDigit()
                                        }.font(.caption)
                                    }.padding(5).frame(width:138).background(item.id == clip.id ? Color.accentColor.opacity(0.13) : Color.clear,in:RoundedRectangle(cornerRadius:10))
                                        .overlay(RoundedRectangle(cornerRadius:10).stroke(item.id == clip.id ? Color.accentColor : .clear,lineWidth:1.5))
                                }.buttonStyle(.plain).help("\(item.status.rawValue) · \(item.topic.rawValue)").id(item.id)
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
    @ViewBuilder var confirmation: some View {
        Text("片段确认").font(.title3.bold())
        if let saved = clip.analysis, saved.covers(clip) {
            Label("分析片段已保存", systemImage:"checkmark.circle").foregroundStyle(.secondary)
                .font(.caption).help(saved.url.path)
        } else if clip.status == .kept && !game.demo {
            if AnalysisMedia.eligible(game, clip) {
                Button("保存分析片段") { store.saveAnalysis(game, clip) }.disabled(store.busy != nil)
            } else {
                Text("在“运动轨迹”中框选球员后才能保存分析片段。").font(.caption).foregroundStyle(.secondary)
            }
        }
        Picker("状态",selection:$clip.status) {
            ForEach(ReviewStatus.allCases,id:\.self) { s in Text(s.rawValue).tag(s) }
        }
        if clip.status == .pending {
            Button("确认并看下一段") { clip.status = .kept; next() }.buttonStyle(.borderedProminent)
        }
        if clip.confidence != nil {
            Text("背号候选共 \(clip.boxes.filter(\.numberSeen).count) 处。在播放器的更多菜单逐处查看，排除误识别和替补席画面。").font(.callout).foregroundStyle(.secondary)
        }
        HStack {
            Button("设为起点") { clip.start = time; clip.modified = true }.disabled(time >= clip.end-0.2)
            Button("设为终点") { clip.end = time; clip.modified = true }.disabled(time <= clip.start+0.2)
        }
        HStack {
            let lower = game.source(movie.id)?.url == movie.url ? 0 : (clip.analysis?.start ?? clip.start)
            Button("向前加 5 秒") { clip.start = max(lower,clip.start-5) }.disabled(clip.start <= lower)
            Button("向后加 5 秒") { clip.end = min(movie.duration,clip.end+5) }.disabled(clip.end >= movie.duration)
        }
        Button("查看或修正轨迹") { store.section = .track }
        Button("删除片段…",role:.destructive) { delete = true }.disabled(store.busy != nil)
    }
    @ViewBuilder var track: some View {
        Text("画面中的滑行路线").font(.title3.bold())
        Text("圆圈标出球员脚下位置。只看到上身时，仅显示头顶号码。轨迹显示最近 3 秒的连续移动，包含镜头移动。").foregroundStyle(.secondary)
        Text("\(clip.boxes.count) 个定位点").font(.headline)
        Text("暂停后在播放器中选择框选工具，拖框圈住球员全身，自动向前、向后追踪。").font(.callout)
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
        Button("在白板上校准冰场") { store.section = .rink }
    }
    @ViewBuilder var reviewNotes: some View {
        Text("这一回合").font(.headline)
        Picker("主题",selection:$clip.topic) { ForEach(Topic.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
        TextField("本段位置与分工",text:$clip.role,prompt:Text(game.role.isEmpty ? "本段位置与分工" : game.role))
        Text(clip.topic.question).font(.callout).lineSpacing(3)
        TextField("孩子的选择",text:$clip.childChoice,axis:.vertical).lineLimit(2...6)
        if clip.topic == .support {
            Toggle("有主动接应机会",isOn:$clip.opportunity).onChange(of:clip.opportunity) { _,new in if !new { clip.action = false; clip.received = false } }
            Toggle("滑出空当",isOn:$clip.action).disabled(!clip.opportunity)
            Toggle("接到球",isOn:$clip.received).disabled(!clip.opportunity)
        }
        TextField("想问教练的问题",text:$clip.coachQuestion,axis:.vertical).lineLimit(1...5)
        TextField("教练的回答",text:$clip.coachReply,axis:.vertical).lineLimit(2...6)
    }
    @ViewBuilder var coach: some View {
        Text("AI 战术复盘").font(.title3.bold())
        Text("分段对照实际滑行和建议路线。选择进攻方向和各段球权，再让 AI 解释哪一步值得调整。").foregroundStyle(.secondary).font(.callout)
        Button("对比各段滑行路线") { store.seek = time; store.section = .coach }.buttonStyle(.borderedProminent)
        ForEach(clip.board.advice ?? []) { advice in
            Button { store.showAdvice(match:game.id, clip:clip.id, id:advice.id) } label: {
                Label("\(clock(advice.time)) · \(advice.label)", systemImage:"arrow.up.forward.circle")
            }.buttonStyle(.link)
        }
        ForEach(clip.notes) { note in
            Divider()
            Button("\(note.module) · \(clock(note.time))") { time = note.time }
            Text(note.model).font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("查看原问题") { Text(note.question).textSelection(.enabled).font(.callout) }
            Text(note.reply).textSelection(.enabled).lineSpacing(4)
        }
    }
}
