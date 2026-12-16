import SwiftUI
import AVFoundation

struct GameLibrary: View {
    @EnvironmentObject var store: LibraryStore
    @UIState var remove: Match?
    @UIState var drag = false
    @UIState var query = ""
    var filtered: [Match] {
        store.archive.matches.filter { query.isEmpty || ($0.name + $0.identity + shortDate($0.date)).localizedCaseInsensitiveContains(query) }
            .sorted { $0.date > $1.date }
    }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                ZStack(alignment:.leading) {
                    HeroIce().clipShape(RoundedRectangle(cornerRadius:22))
                    VStack(alignment:.leading,spacing:14) {
                        Label("DAVID    /    VIDEO REVIEW",systemImage:"figure.ice.hockey").font(.system(size:11,weight:.bold,design:.rounded)).tracking(1.7).foregroundStyle(.mint)
                        Text("从整场录像看每一次上冰").font(.system(size:28,weight:.bold))
                        Text("拖入比赛或训练录像，按队服和背号查找球员。\n标记关键时刻，定下一件事，下次检验有没有做到。").lineSpacing(5).foregroundStyle(.white.opacity(0.8))
                        HStack(spacing:14) {
                            Button { store.newGame() } label: { Label("导入录像",systemImage:"plus").fontWeight(.medium) }
                                .buttonStyle(.borderedProminent).tint(.rinkAccent)
                            Button("试用演示片段") { store.demo() }.buttonStyle(.bordered)
                        }.controlSize(.large).padding(.top,7).disabled(store.busy != nil)
                    }.foregroundStyle(.white).padding(34)
                }.frame(height:260).environment(\.colorScheme,.dark)
                if store.archive.matches.isEmpty {
                    HStack(alignment:.top,spacing:28) {
                        hint("01","导入与核验","导入比赛或训练录像，带入上次定下的目标。识别后逐段核验是不是孩子本人。")
                        hint("02","标记观察点","停在做决定或做动作的时刻，先让孩子说，再看教练和 AI 的意见，写下一句结论。")
                        hint("03","检验目标","把结论设为下次目标。下一场在同主题的观察点上判断做没做到，成长档案统计达成情况。")
                    }.padding(.horizontal,8).padding(.top,10)
                } else {
                    HStack {
                        Text("比赛与训练").font(.title2.bold())
                        Text("\(filtered.count)").foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        TextField("搜索名称、球员或日期",text:$query).textFieldStyle(.roundedBorder).frame(width:220)
                    }
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:345,maximum:590),spacing:16)],spacing:16) {
                        ForEach(filtered) { g in
                            MatchCard(game:g,remove:$remove)
                        }
                    }
                }
                Divider()
                HStack {
                    Label("比赛记录与笔记保存在所选资料库。",systemImage:"internaldrive")
                    Spacer()
                    SettingsLink { Label("设置",systemImage:"gearshape") }
                }.foregroundStyle(.secondary).font(.callout)
            }.padding(30).frame(maxWidth:1300)
        }
        .overlay { if drag { RoundedRectangle(cornerRadius:18).strokeBorder(.tint,style:StrokeStyle(lineWidth:3,dash:[8])).padding(10).allowsHitTesting(false) } }
        .dropDestination(for:URL.self) { urls,_ in
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL), store.busy == nil else { return false }
            store.newGame(urls); return true
        } isTargeted: { drag = $0 }
        .confirmationDialog("移除比赛及其复盘记录？",isPresented:Binding(get:{remove != nil},set:{if !$0 {remove = nil}}),presenting:remove) { g in
            Button("移除「\(g.name)」的记录",role:.destructive) { store.remove(g.id) }
        } message:{ _ in Text("移除比赛记录、分析和笔记。原片与已保存的 MP4 会保留。") }
    }
    func hint(_ index:String,_ title:String,_ text:String) -> some View {
        VStack(alignment:.leading,spacing:11) {
            Text(index).font(.system(size:25,weight:.semibold,design:.rounded)).foregroundStyle(Color.rinkAccent)
            Text(title).font(.title3.bold())
            Text(text).lineSpacing(5).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

/// One game or practice in the library. A game filmed in several files shows
/// each recording in play order; drop more files on the card to add them.
struct MatchCard: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    @Binding var remove: Match?
    @UIState private var target = false
    var body: some View {
        let g = game
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:14) {
                Button { store.open(g) } label: {
                    HStack(spacing:14) {
                        let posterClip = g.firstAvailable
                        ZStack {
                            if g.movies.count > 1 {
                                RoundedRectangle(cornerRadius:9).fill(Color.inkBlue.opacity(0.35))
                                    .frame(width:112,height:76).offset(x:5,y:-5)
                            }
                            if let source = posterClip.flatMap({ g.playbackSource($0) }) ?? g.movies.first {
                                Poster(url:source.url,seconds:posterClip?.keyTime ?? min(1,source.duration/2))
                                    .frame(width:112,height:76).clipShape(RoundedRectangle(cornerRadius:9))
                            }
                        }
                        VStack(alignment:.leading,spacing:7) {
                            Text(g.name).font(.headline).lineLimit(2).help(g.name)
                            Text(g.identity).foregroundStyle(.secondary).lineLimit(1)
                            Text("\(g.kind.rawValue)  ·  \(shortDate(g.date))\(g.movies.count > 1 ? "  ·  \(g.movies.count) 段录像" : "")  ·  \(g.kept.count) 段本人 · \(g.moments.count) 个观察点").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength:1)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Menu {
                    Button("编辑信息与录像…") { store.choose(g); store.editor = MatchDraft(value:g,urls:[],editing:true) }
                    Button("添加录像到这一场…") {
                        let files = store.pickMovies()
                        if !files.isEmpty { store.attach(files, to:g) }
                    }
                    Button("与其他录像合并为一场…") { store.merging = g }
                        .disabled(!store.archive.matches.contains { $0.id != g.id && $0.kind == g.kind && !$0.demo } || g.demo)
                    if g.movies.count > 1 {
                        Menu("拆出一段录像") {
                            ForEach(g.movies) { m in Button("\(m.label) · \(clock(m.duration))") { store.split(g.id, movie:m.id) } }
                        }
                    }
                    Divider()
                    Button("从资料库移除…",role:.destructive) { remove = g }
                } label:{ Image(systemName:"ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(store.busy != nil)
            }
            if g.movies.count > 1 {
                // The recordings of this game in play order; click one to open it.
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:6) {
                        ForEach(g.movies) { m in
                            let clips = g.clips.filter { $0.sourceID == m.id }
                            Button {
                                store.choose(g)
                                store.movieID = m.id
                                if let first = g.timeline.first(where: { $0.sourceID == m.id && $0.status != .excluded }) {
                                    store.open(g, first)
                                } else { store.section = .source }
                            } label: {
                                HStack(spacing:4) {
                                    Text(m.label).fontWeight(.medium)
                                    Text(clock(m.duration)).monospacedDigit().foregroundStyle(.secondary)
                                    if !clips.isEmpty { Text("· \(clips.filter { $0.status == .kept }.count) 段").foregroundStyle(.secondary) }
                                }
                                .font(.caption).padding(.horizontal,8).padding(.vertical,4)
                                .background(Color.secondary.opacity(0.1),in:Capsule())
                            }.buttonStyle(.plain).help("打开\(m.label)：\(m.url.lastPathComponent)")
                        }
                    }
                }
            }
        }
        .padding(14).background(.background,in:RoundedRectangle(cornerRadius:15))
        .overlay { if target { RoundedRectangle(cornerRadius:15).strokeBorder(Color.rinkAccent,lineWidth:2.5) } }
        .dropDestination(for:URL.self) { urls,_ in
            guard !urls.isEmpty, urls.allSatisfy(\.isFileURL), store.busy == nil, !g.demo else { return false }
            store.attach(urls, to:g); return true
        } isTargeted: { target = $0 }
        .help(g.demo ? "" : "把下一节的录像拖到这里，加入这一场")
    }
}

/// Pick the other sessions that belong to the same game and give it a name.
struct MergeDialog: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss
    let origin: Match
    @UIState private var order: [UUID] = []
    @UIState private var name = ""
    private var candidates: [Match] {
        store.archive.matches.filter { $0.kind == origin.kind && !$0.demo }
            .sorted { abs($0.date.timeIntervalSince(origin.date)) < abs($1.date.timeIntervalSince(origin.date)) }
    }
    private var chosen: [Match] { order.compactMap { id in store.archive.matches.first { $0.id == id } } }
    private var preview: [MovieSource] { LibraryStore.relabel(chosen.flatMap(\.movies), kind: origin.kind) }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:6) {
                Text("合并为一场\(origin.kind.rawValue)").font(.title2.bold())
                Text("同一场比赛分节录制或分多个文件时，合并后按下方顺序排列。各段的核验、观察点、战术和技术记录都保留。")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.padding(20)
            Divider()
            Form {
                Section("名称") {
                    TextField("名称",text:$name,prompt:Text("例如 2025-10-13 联赛 vs 羊城闪电"))
                }
                Section("选择属于这一场的录像") {
                    ForEach(candidates) { m in
                        Toggle(isOn:Binding(get:{ order.contains(m.id) },set:{ on in
                            if on { if !order.contains(m.id) { order.append(m.id) } } else if m.id != origin.id { order.removeAll { $0 == m.id } }
                        })) {
                            HStack {
                                Text(m.name).lineLimit(1)
                                Spacer()
                                Text("\(shortDate(m.date)) · \(m.movies.count) 段录像").foregroundStyle(.secondary).font(.caption)
                            }
                        }.disabled(m.id == origin.id)
                    }
                }
                Section("合并后的顺序") {
                    ForEach(Array(chosen.enumerated()),id:\.element.id) { i,m in
                        HStack {
                            let labels = preview.dropFirst(chosen.prefix(i).reduce(0) { $0 + $1.movies.count }).prefix(m.movies.count).map(\.label)
                            Text(labels.joined(separator:" / ")).frame(width:120,alignment:.leading).fontWeight(.medium)
                            Text(m.name).lineLimit(1).foregroundStyle(.secondary)
                            Spacer()
                            Button { order.swapAt(i-1,i) } label:{ Image(systemName:"arrow.up") }.disabled(i == 0).buttonStyle(.borderless)
                            Button { order.swapAt(i,i+1) } label:{ Image(systemName:"arrow.down") }.disabled(i == chosen.count-1).buttonStyle(.borderless)
                        }
                    }
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Text("合并后可在“…”菜单中再拆出某一段。").foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("合并") { store.merge(order, name:name); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(order.count < 2)
            }.padding(18)
        }
        .frame(width:560,height:620)
        .onAppear {
            order = [origin.id]
            name = origin.name
        }
    }
}

struct HeroIce: View {
    var body: some View {
        ZStack {
            LinearGradient(colors:[.inkBlue,Color(red:0.05,green:0.24,blue:0.32)],startPoint:.leading,endPoint:.trailing)
            Canvas { c,size in
                let w = min(435,size.width * 0.485), h = w * 0.515
                c.translateBy(x:size.width - w * 0.54,y:size.height * 0.5)
                c.rotate(by:.degrees(-11))
                let rect = CGRect(x:-w/2,y:-h/2,width:w,height:h)
                let boundary = Path(roundedRect:rect,cornerRadius:h * 0.28)
                c.fill(boundary,with:.color(.white.opacity(0.045)))
                c.stroke(boundary,with:.color(.white.opacity(0.5)),lineWidth:2)
                func point(_ x:Double,_ y:Double) -> CGPoint { CGPoint(x:x*w,y:y*h) }
                func ring(_ p:CGPoint,_ r:Double,_ color: Color) {
                    c.stroke(Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r)),with:.color(color),lineWidth:1.4)
                }
                for x in [-0.17,0,0.17] {
                    var line = Path(); line.move(to:point(x,-0.5)); line.addLine(to:point(x,0.5))
                    c.stroke(line,with:.color(x == 0 ? .red.opacity(0.65) : .cyan.opacity(0.5)),lineWidth:2)
                }
                ring(.zero,h*0.15,.cyan.opacity(0.6))
                for x in [-0.32,0.32] { for y in [-0.23,0.23] { ring(point(x,y),h*0.14,.red.opacity(0.5)) } }
                var trail = Path()
                trail.move(to:point(-0.33,0.22))
                trail.addCurve(to:point(0.21,-0.22),control1:point(-0.15,-0.35),control2:point(0.05,0.18))
                c.stroke(trail,with:.color(.mint),style:.init(lineWidth:2.5,lineCap:.round,dash:[5,6]))
                for (x,y,num) in [(-0.19,0.19,"12"),(0.04,0.13,""),(0.31,0.20,""),(0.21,-0.22,"88")] {
                    let p = point(x,y), r:Double = num == "88" ? 21 : 13
                    let disc = Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:r*2,height:r*2))
                    c.fill(disc,with:.color(num.isEmpty ? .orange : .mint))
                    if num == "88" { ring(p,27,.mint.opacity(0.6)) }
                    c.draw(Text(num).font(.system(size:r*0.87,weight:.heavy,design:.rounded)).foregroundColor(.inkBlue),at:p)
                }
            }
        }
    }
}
struct Poster: View {
    let url: URL
    let seconds: Double
    @UIState var snapshot:NSImage?
    var body: some View {
        ZStack {
            Color.inkBlue
            if let snapshot { Image(nsImage:snapshot).resizable().scaledToFit() }
            else { Image(systemName:"film").foregroundStyle(.white.opacity(0.7)) }
        }
        .task(id:"\(url.path)-\(seconds)") {
            snapshot = nil
            guard let asset = try? await AnalysisMedia.asset(url) else { return }
            let g = AVAssetImageGenerator(asset:asset)
            g.appliesPreferredTrackTransform = true
            g.maximumSize = CGSize(width:400,height:260)
            g.requestedTimeToleranceBefore = CMTime(seconds:0.08,preferredTimescale:600)
            g.requestedTimeToleranceAfter = g.requestedTimeToleranceBefore
            if let image = try? await g.image(at:CMTime(seconds:seconds,preferredTimescale:600)).image, !Task.isCancelled {
                snapshot = NSImage(cgImage:image,size:.zero)
            }
        }
    }
}
