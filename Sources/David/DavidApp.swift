import SwiftUI
import AppKit

typealias UIState<Value> = SwiftUI.State<Value>
extension Color {
    static let rinkAccent = Color(red:0.04,green:0.54,blue:0.60)
    static let inkBlue = Color(red:0.045,green:0.13,blue:0.22)
}
@main
struct DavidApp: App {
    @StateObject var store = LibraryStore()
    @StateObject var ai = AIService()
    @NSApplicationDelegateAdaptor(MacDelegate.self) var delegate
    var body: some Scene {
        Window("David", id:"home") {
            Workspace()
                .environmentObject(store).environmentObject(ai)
                .frame(minWidth:1120,minHeight:725)
                .onAppear {
                    delegate.store = store
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps:true)
                }
                .onDisappear { store.save() }
                .onReceive(NotificationCenter.default.publisher(for:NSApplication.willResignActiveNotification)) { _ in store.save() }
        }
        .defaultSize(width:1360,height:860)
        .commands {
            SidebarCommands()
            CommandGroup(replacing:.newItem) {
                Button("导入比赛或训练录像…") { store.newGame() }
                    .keyboardShortcut("o").disabled(store.editor != nil || store.readFailure != nil || store.busy != nil)
                Button("导出个人回放…") { store.exportOpen = true }
                    .keyboardShortcut("e").disabled(store.clip == nil || store.busy != nil)
            }
            CommandMenu("复盘") {
                ForEach(Array(SectionID.allCases.enumerated()),id:\.element) { i,s in
                    Button(s.sidebarTitle == s.rawValue && s.isClipPage ? "片段 · " + s.rawValue : s.sidebarTitle) { store.section = s }
                        .keyboardShortcut(KeyEquivalent(Character(String(i+1))),modifiers:.command)
                        .disabled(!store.canOpen(s))
                }
            }
        }
        Settings {
            DavidSettingsView().environmentObject(store).environmentObject(ai)
        }
    }
}
@MainActor
final class MacDelegate: NSObject, NSApplicationDelegate {
    weak var store: LibraryStore?
    func applicationWillTerminate(_ notification: Notification) { store?.save() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}
struct Workspace: View {
    @EnvironmentObject var store: LibraryStore
    @EnvironmentObject var ai: AIService
    var body: some View {
        NavigationSplitView {
            VStack(spacing:0) {
                HStack(spacing:10) {
                    Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:42,height:42)
                    VStack(alignment:.leading,spacing:2) {
                        Text("David").font(.system(size:18,weight:.bold,design:.rounded))
                        Text("冰球复盘").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                }.padding(16)
                List(selection: Binding<SectionID?>(get:{store.section.sidebar},set:{ s in
                    // Returning to “片段复盘” keeps the clip tab that was open.
                    if let s, s != store.section.sidebar { store.section = s }
                })) {
                    nav(.library)
                    nav(.growth)
                    Section(store.current.map { "当前\($0.kind.rawValue)" } ?? "当前录像") { nav(.source); nav(.review) }
                }.listStyle(.sidebar)
                if let g = store.current {
                    Divider()
                    Menu {
                        ForEach(store.archive.matches) { other in Button(other.name) { store.open(other) } }
                    } label: {
                        VStack(alignment:.leading,spacing:4) {
                            Text(g.name).fontWeight(.medium).lineLimit(1)
                            Text(g.identity).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.menuStyle(.borderlessButton).padding(14)
                }
                Divider()
                SettingsLink {
                    HStack { Image(systemName:"gearshape"); Text("设置"); Spacer(); Text("⌘,").foregroundStyle(.secondary) }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).padding(16)
            }.navigationSplitViewColumnWidth(min:183,ideal:206,max:240)
        } detail: {
            VStack(spacing:0) {
                if let label = store.busy {
                    HStack {
                        Text(label).lineLimit(1)
                        ProgressView(value:store.progress).frame(maxWidth:260)
                        Text("\(Int(store.progress * 100))%").monospacedDigit()
                        Spacer()
                        Button("取消") { store.job?.cancel() }
                    }.padding(.horizontal,20).padding(.vertical,9).background(.quaternary)
                } else if let note = store.notice {
                    HStack {
                        Image(systemName:"info.circle").foregroundStyle(Color.rinkAccent)
                        Text(note).font(.callout)
                        Spacer()
                        Button { store.notice = nil } label:{ Image(systemName:"xmark") }.buttonStyle(.plain)
                    }.padding(.horizontal,20).padding(.vertical,10).background(Color.rinkAccent.opacity(0.09))
                }
                if let failure = store.readFailure {
                    ContentUnavailableView("无法打开资料库",systemImage:"externaldrive.badge.exclamationmark",description:Text(failure))
                } else if store.section == .growth {
                    GrowthView()
                } else if store.section == .library || store.current == nil {
                    GameLibrary()
                } else if let game = store.current {
                    GameWorkspace(game:game).id(game.id)
                }
            }
            .navigationTitle(store.section.title)
            .toolbar {
                if let g = store.current, store.section != .library && store.section != .growth {
                    ToolbarItem(placement:.navigation) {
                        Menu {
                            ForEach(store.archive.matches) { item in Button(item.name) { store.open(item) } }
                            Divider()
                            Button("编辑信息与目标…") { store.editor = MatchDraft(value:g,urls:[],editing:true) }.disabled(store.busy != nil)
                        } label:{ Text(g.name).lineLimit(1).frame(maxWidth:225) }
                    }
                }
                ToolbarItemGroup(placement:.primaryAction) {
                    Button { store.newGame() } label:{ Label("导入录像",systemImage:"plus") }
                        .disabled(store.busy != nil || store.readFailure != nil).help("导入比赛或训练录像 ⌘O")
                    Button { store.exportOpen = true } label:{ Label("导出回放",systemImage:"square.and.arrow.up") }
                        .disabled(store.clip == nil || store.busy != nil).help("导出个人回放 ⌘E")
                }
            }
        }
        .sheet(item:$store.editor) { draft in ImportDialog(draft:draft) }
        .sheet(isPresented:$store.exportOpen) { if let g = store.current { ExportDialog(game:g) } }
        .sheet(item:$store.prompt) { draft in AIReviewDialog(draft:draft) }
        .alert("David",isPresented:Binding(get:{ store.message != nil },set:{ if !$0 {store.message = nil} })) {
            Button("好") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }
    func nav(_ s: SectionID) -> some View {
        Label(s.sidebarTitle,systemImage:s.icon).tag(s).padding(.vertical,4)
            .disabled(!store.canOpen(s))
    }
}
struct GameWorkspace: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    var body: some View {
        if store.section == .source, let movie = store.source ?? game.movies.first {
            if available(movie) {
                SourceView(game:game,movie:movie).id(movie.id)
            } else { missing(movie) }
        } else if let clip = store.clip, let movie = game.playbackSource(clip) {
            if available(movie) {
                VStack(spacing:0) {
                    clipHeader(clip,movie)
                    Divider()
                    if [.review,.track].contains(store.section) {
                        ReviewDesk(game:game,movie:movie,clip:store.binding(game,clip))
                    } else {
                        detail(clip,movie).id("\(clip.id)-\(store.section.rawValue)")
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                }
            } else { missing(movie) }
        } else {
            ContentUnavailableView {
                Label("还没有个人片段",systemImage:"film.stack")
            } description: {
                Text(game.number.isEmpty ? "暂停并框选球员，或设定起点和终点，建立第一个片段。" : "先从原片识别背号，或暂停并框选球员，建立第一个片段。")
            } actions: {
                Button("打开原片与识别") { store.section = .source }.buttonStyle(.borderedProminent)
            }
        }
    }
    func available(_ movie:MovieSource) -> Bool { FileManager.default.fileExists(atPath:movie.url.path) }
    func missing(_ movie:MovieSource) -> some View {
        ContentUnavailableView {
            Label("找不到原片",systemImage:"film")
        } description:{ Text(movie.url.path).textSelection(.enabled) }
        actions:{
            Button("重新关联原片…") { store.relink(game,movie) }
            if game.movies.count > 1 {
                Menu("切换录像") { ForEach(game.movies) { m in Button(m.label) { store.movieID = m.id; store.section = .source } } }
            }
        }
    }
    var tabs: [ClipTab] { game.kind == .practice ? ClipTab.allCases.filter { $0 != .tactics } : ClipTab.allCases }
    /// One header for every clip page: which clip is open, and which view of it.
    func clipHeader(_ c:Highlight,_ movie:MovieSource) -> some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:12) {
                Text(game.identity).fontWeight(.semibold).lineLimit(1)
                Picker("片段",selection:Binding<UUID>(get:{ c.id },set:{ id in
                    if let selected = game.clips.first(where:{$0.id == id}) { store.choose(game,clip:selected) }
                })) {
                    ForEach(game.timeline) { item in
                        Text("\(game.source(item.sourceID)?.label ?? "") · \(item.range)   \(item.topicLabel) · \(item.status.rawValue)").tag(item.id)
                    }
                }.labelsHidden().frame(maxWidth:380)
                Button { store.edit(game.id,c.id) { $0.favorite.toggle() } } label:{
                    Image(systemName:c.favorite ? "star.fill" : "star").foregroundStyle(c.favorite ? .yellow : .secondary)
                }.buttonStyle(.borderless).help("收藏：值得反复看的片段")
                Spacer()
                Button("查看原片") { store.movieID = movie.id; store.seek = c.keyTime; store.section = .source }
            }
            HStack(spacing:12) {
                Picker("页面",selection:Binding<ClipTab>(get:{ ClipTab(store.section) },set:{ tab in
                    switch tab {
                    case .verify: store.section = .review
                    case .track: store.section = .track
                    case .tactics: store.section = store.lastTactics
                    case .technique: store.section = .technique
                    }
                })) {
                    ForEach(tabs) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:460)
                if store.section.isTactics {
                    Picker("战术模式",selection:Binding<SectionID>(get:{ store.section },set:{ store.section = $0 })) {
                        ForEach(SectionID.tactics) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:330)
                }
                Spacer()
            }
        }.padding(.horizontal,18).padding(.vertical,10)
    }
    @ViewBuilder func detail(_ c:Highlight,_ movie:MovieSource) -> some View {
        let link = store.binding(game,c)
        if store.section == .technique {
            let wanted = c.topics.filter { $0.kind == .technique }
            let refs = store.archive.matches.filter { $0.samePlayer(as:game) }.flatMap { $0.comparisonClips() }
                .filter { $0.id != c.id.uuidString }.sorted { a,b in
                    wanted.contains { a.title.contains($0.rawValue) } && !wanted.contains { b.title.contains($0.rawValue) }
                }
            TechniqueView(clip:TechniqueClip(id:c.id.uuidString,title:"\(game.name) · \(movie.label)\(game.number.isEmpty ? "" : " #" + game.number)",url:movie.url,start:c.start,end:c.end,boxes:c.boxes,number:game.number),references:refs,record:link.technique,
                          moments:link.moments,momentID:$store.momentID,goal:game.goal) { text,images,time,moment in
                store.ask(game,c,time:time,context:text,title:"技术检验",images:images,moment:moment)
            }
        } else {
            RinkView(url:movie.url,start:c.start,end:c.end,boxes:c.boxes,number:game.number,
                     color:game.color,demo:game.demo,simulation:store.section == .simulate,
                     coaching:store.section == .coach,decision:c.keyTime,board:link.board) { context,time,tactical in
                store.ask(game,c,time:time,context:context,title:store.section.rawValue,tactical:tactical)
            }
        }
    }
}
