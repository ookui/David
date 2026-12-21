import SwiftUI

struct SourceView: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    let movie: MovieSource
    @UIState var time = 0.0
    private var interval: Double? { store.preferences.scanInterval == 0 ? nil : store.preferences.scanInterval }
    private var pad: Int { store.preferences.padding }
    private var resumeTime: Double { game.scanStart(for: movie) }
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
                    Button(a.map { "起点  " + clock($0) } ?? "设为起点") { a = time }.help("设为起点  I")
                    Button(b.map { "终点  " + clock($0) } ?? "设为终点") { b = time }.help("设为终点  O")
                    Button("保存选段") {
                        if let a, let b, b > a { store.capture(game,movie,at:(a+b)/2,bounds:a...b) }
                    }.disabled((b ?? 0)-(a ?? movie.duration) < 0.15)
                    Spacer()
                    Button("剪下前后 5 秒") { store.capture(game,movie,at:time) }
                }
                Text("背号看不清时，暂停并框选球员，自动向前后追踪。播放器中的“标记”会在覆盖此刻的片段里加一个观察点，没有片段时先剪下前后 5 秒。")
                    .foregroundStyle(.secondary).font(.callout).lineLimit(3)
                    .help("背号看不清时，暂停并框选球员，自动向前后追踪。")
            }.padding(18).frame(maxWidth:.infinity,maxHeight:.infinity)
            .shortcuts("source", refresh:movie.id) { [.setStart: { a = time }, .setEnd: { b = time }] }
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text("查找球员").font(.title2.bold())
                    Text(game.identity).font(.headline)
                    Button("编辑信息与录像…") { store.editor = MatchDraft(value:game,urls:[],editing:true) }.disabled(store.busy != nil)
                    RemoveSourceButton(game: game, movie: movie)
                    Divider()
                    Text("采样间隔 \((interval ?? movie.preferredInterval).formatted()) 秒 · 前后各留 \(pad) 秒")
                        .font(.callout).foregroundStyle(.secondary)
                    SettingsLink { Label("识别与剪辑设置",systemImage:"gearshape") }.buttonStyle(.link)
                    if game.number.isEmpty {
                        Text("没有填写背号，无法自动识别。可暂停后框选球员，或设起点和终点手动剪辑。在“编辑信息与录像”中补填背号后可自动识别。")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    VStack(spacing:10) {
                        if resumeTime > 0 {
                            Text(resumeTime >= movie.duration ? "已核验至片尾" : "从 \(clock(resumeTime)) 继续，保留此前的核验结果。")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                        if resumeTime > 0 || !movie.scanned {
                            Button { store.scan(game,movies:[movie],interval:interval,pad:Double(pad)) } label:{
                                Label(resumeTime > 0 ? "继续识别本段" : "识别当前录像", systemImage:"viewfinder")
                                    .frame(maxWidth:.infinity)
                            }.controlSize(.large).buttonStyle(.borderedProminent).disabled(resumeTime >= movie.duration)
                        }
                        Button {
                            store.scan(game, movies: [movie], interval: interval, pad: Double(pad), mode: .full)
                        } label: {
                            Label("重新识别本段", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                        }
                        .controlSize(.large)
                        .help("从 00:00 扫描当前整段录像，更新自动候选。保留核验结果、手选位置和笔记。")
                        if game.movies.count > 1 {
                            Button("识别全部录像的剩余部分") { store.scan(game,movies:game.movies,interval:interval,pad:Double(pad)) }
                                .disabled(game.movies.allSatisfy { game.scanStart(for: $0) >= $0.duration })
                        }
                    }.disabled(store.busy != nil || game.number.isEmpty)
                    Text("重新识别会从头扫描这段录像，保留已核验和手工编辑的片段。")
                        .foregroundStyle(.secondary).font(.caption).fixedSize(horizontal:false,vertical:true)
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

/// Step 2: is the marked skater our player? Trim the clip and fix the track.
/// Tactics and technique are reviewed on their own pages.
struct ReviewDesk: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    let movie: MovieSource
    @Binding var clip: Highlight
    @UIState var time:Double = 0
    @UIState var filter = "全部"
    @UIState var delete = false
    var visible:[Highlight] {
        game.timeline.filter { c in
            switch filter {
            case "全部": return true
            case "收藏": return c.favorite
            default: return filter == c.status.rawValue
            }
        }
    }
    private var tracking: Bool { store.section == .track }
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:10) {
                ReviewPlayer(url:movie.url,start:clip.start,end:clip.end,time:$time,boxes:clip.boxes,number:game.number,
                             showTrail:tracking,ink:$clip.ink,
                             onSeed:{ store.track(game,movie:movie,clip:clip,seed:$0) },
                             onBookmark:{ t in
                                 store.addMoment(game,clip,at:t,topic:game.goal.topic.kind == .tactic ? game.goal.topic : Topic.none)
                                 store.notice = "已在 \(clock(t)) 添加决策点，在“③ 战术复盘”中记录孩子的选择。"
                             },
                             onAsk:{ store.ask(game,clip,time:$0) }, advice:clip.board.videoAdvice).id(clip.id)
                strip
            }
            .padding(14)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    if tracking { track } else { inspector }
                }
                .padding(14).frame(maxWidth:.infinity,alignment:.leading)
            }
            .frame(width:300)
        }
        .shortcuts("desk", refresh:[clip.id.uuidString, tracking ? "t" : ""]) { deskCommands }
        .onChange(of:clip.id, initial:true) { _,_ in
            if let seek = store.seek { time = seek; store.seek = nil }
            else { time = clip.status == .pending ? clip.keyTime : clip.start }
        }
        .task(id: clip.id) { await store.checkSavedTrack(game, movie: movie, clip: clip) }
        .confirmationDialog("删除这个片段及其记录？",isPresented:$delete) {
            Button("删除片段",role:.destructive) {
                let id = clip.id
                store.update(game.id) { $0.clips.removeAll { $0.id == id } }
                if let updated = store.current { store.open(updated,nil,.review) }
            }
        } message:{ Text("决策点、技术评判和 AI 记录一并删除，原片保留。") }
    }
    var strip: some View {
        VStack(spacing:9) {
            HStack {
                Text("片段").font(.headline)
                Picker("筛选",selection:$filter) {
                    ForEach(["全部","收藏"] + ReviewStatus.allCases.map(\.rawValue),id:\.self) { Text($0).tag($0) }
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
    private var deskCommands: [DavidCommand: () -> Void] {
        var map: [DavidCommand: () -> Void] = [
            .isPlayer: { confirmPlayer() },
            .unclear: { clip.status = .unclear },
            .notPlayer: { clip.status = .excluded },
            .pending: { clip.status = .pending },
            .confirmNext: { confirmPlayer(); next() },
            .nextPending: { next() },
        ]
        if !tracking {
            map[.setStart] = { if time < clip.end - 0.2 { clip.start = time; clip.modified = true; clip.independentCut = true } }
            map[.setEnd] = { if time > clip.start + 0.2 { clip.end = time; clip.modified = true; clip.independentCut = true } }
        }
        return map
    }
    private func confirmPlayer() {
        clip.status = .kept
        clip.reviewedFrom = nil
        clip.reviewedThrough = nil
    }
    func next() {
        let pending = game.timeline.filter { $0.status == .pending && $0.id != clip.id }
        let after = game.timeline.drop(while: { $0.id != clip.id }).dropFirst().first(where: { $0.status == .pending })
        if let c = after ?? pending.first { store.choose(game,clip:c) }
    }
    @ViewBuilder var inspector: some View {
        VStack(alignment:.leading,spacing:4) {
            Text(game.identity).font(.title3.bold())
            Text("\(movie.label) · \(clip.range)").foregroundStyle(.secondary).monospacedDigit()
        }
        VStack(alignment:.leading,spacing:8) {
            Text("这是孩子本人吗？").font(.headline)
            Picker("核验",selection:$clip.status) {
                ForEach(ReviewStatus.allCases,id:\.self) { s in Text(s.rawValue).tag(s) }
            }.pickerStyle(.segmented).labelsHidden()
            Button { confirmPlayer(); next() } label: {
                Text("是本人，下一段  ↩").frame(maxWidth:.infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!game.clips.contains { $0.id != clip.id && $0.status == .pending } && clip.status == .kept)
            if let boundary = clip.reviewedFrom, boundary > clip.start {
                Button("确认 \(clock(boundary)) 之前也是本人") { clip.reviewedFrom = nil }
            }
            if let boundary = clip.reviewedThrough, boundary < clip.end {
                Button("确认 \(clock(boundary)) 之后也是本人") { clip.reviewedThrough = nil }
            }
            if clip.confidence != nil {
                Text("读到背号 \(clip.boxes.filter(\.numberSeen).count) 处，可在播放器的“更多”菜单逐处核对。替补席、队友的画面选“非本人”。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
        VStack(alignment:.leading,spacing:8) {
            Text("标记").font(.headline)
            Button { store.section = .track } label: { Label("修正轨迹",systemImage:"scribble.variable") }
            if let seed = clip.trackingAnchor(near: time) {
                Button("用已有定位点重追本段") { store.track(game, movie:movie, clip:clip, seed:seed) }
                    .disabled(store.busy != nil)
                    .help("从手选或读号位置向两端追踪，自动延长并合并重叠片段。可在修正轨迹中撤销。")
            }
            Text("拖框或点选球衣可重新指定球员。看不清目标时暂停显示标记。").font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
            if let saved = clip.analysis, saved.covers(clip) {
                Label("分析片段已保存", systemImage:"checkmark.circle").foregroundStyle(.secondary)
                    .font(.caption).help(saved.url.path)
            } else if clip.status == .kept && !game.demo && AnalysisMedia.eligible(game, clip) {
                Button("保存分析片段") { store.saveAnalysis(game, clip) }.disabled(store.busy != nil)
            }
        }
        VStack(alignment:.leading,spacing:8) {
            Text("剪辑").font(.headline)
            HStack {
                Button("设为起点") { clip.start = time; clip.modified = true; clip.independentCut = true }.disabled(time >= clip.end-0.2)
                Button("设为终点") { clip.end = time; clip.modified = true; clip.independentCut = true }.disabled(time <= clip.start+0.2)
            }
            HStack {
                let lower = game.source(movie.id)?.url == movie.url ? 0 : (clip.analysis?.start ?? clip.start)
                Button("前加 5 秒") { store.extend(game, clip:clip, earlier:true) }.disabled(clip.start <= lower)
                Button("后加 5 秒") { store.extend(game, clip:clip, earlier:false) }.disabled(clip.end >= movie.duration)
            }.disabled(store.busy != nil).help("延长片段，并在新增画面中自动追踪球员")
            HStack {
                Button("查看原片") { store.movieID = movie.id; store.seek = time; store.section = .source }
                Button("删除片段…",role:.destructive) { delete = true }.disabled(store.busy != nil)
            }
        }
    }
    @ViewBuilder var track: some View {
        HStack {
            Text("修正轨迹").font(.title3.bold())
            Spacer()
            Button("完成") { store.section = .review }.buttonStyle(.borderedProminent)
        }
        Text("圆圈标出球员脚下位置。只看到上身时，仅显示头顶号码。轨迹显示最近 3 秒画面内的移动，包含镜头移动。").foregroundStyle(.secondary)
        Text("\(clip.boxes.count) 个定位点").font(.headline)
        Text("暂停后按 S，点击球衣或拖框圈住球员。程序会向前和向后追踪，自动延长片段并合并重叠部分。手动设置的起止点会保留。").font(.callout)
        if let seed = clip.trackingAnchor(near: time) {
            Button("从定位点重新追踪") { store.track(game,movie:movie,clip:clip,seed:seed) }.disabled(store.busy != nil)
        }
        if store.undoBoxes[clip.id] != nil {
            Button("撤销追踪和片段调整") {
                store.undoTrack(gameID: game.id, clipID: clip.id)
            }.disabled(store.busy != nil)
        }
    }
}
