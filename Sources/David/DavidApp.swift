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
                Button("导入比赛录像…") { store.newGame() }
                    .keyboardShortcut("o").disabled(store.editor != nil || store.readFailure != nil || store.busy != nil)
                Button("导出个人回放…") { store.exportOpen = true }
                    .keyboardShortcut("e").disabled(store.clip == nil || store.busy != nil)
            }
            CommandMenu("复盘") {
                ForEach(Array(SectionID.allCases.enumerated()),id:\.element) { i,s in
                    Button(s.rawValue) { store.section = s }
                        .keyboardShortcut(KeyEquivalent(Character(String(i+1))),modifiers:.command)
                        .disabled(s != .library && store.current == nil)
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
                List(selection: Binding<SectionID?>(get:{store.section},set:{ if let s = $0 { store.section = s } })) {
                    nav(.library)
                    Section("比赛录像") { nav(.source); nav(.review); nav(.track) }
                    Section("战术复盘") { nav(.rink); nav(.simulate); nav(.coach) }
                    Section("个人训练") { nav(.technique); nav(.growth) }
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
                } else if store.section == .library || store.current == nil {
                    GameLibrary()
                } else if let game = store.current {
                    GameWorkspace(game:game).id(game.id)
                }
            }
            .navigationTitle(store.section.rawValue)
            .toolbar {
                if let g = store.current, store.section != .library {
                    ToolbarItem(placement:.navigation) {
                        Menu {
                            ForEach(store.archive.matches) { item in Button(item.name) { store.open(item) } }
                            Divider()
                            Button("编辑比赛信息…") { store.editor = MatchDraft(value:g,urls:[],editing:true) }.disabled(store.busy != nil)
                        } label:{ Text(g.name).lineLimit(1).frame(maxWidth:225) }
                    }
                }
                ToolbarItemGroup(placement:.primaryAction) {
                    Button { store.newGame() } label:{ Label("导入比赛",systemImage:"plus") }
                        .disabled(store.busy != nil || store.readFailure != nil).help("导入比赛录像 ⌘O")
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
        Label(s.rawValue,systemImage:s.icon).tag(s).padding(.vertical,4)
            .disabled(s != .library && store.current == nil)
    }
}
struct GameWorkspace: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    var body: some View {
        if store.section == .growth {
            GrowthView(game:store.binding(game))
        } else if store.section == .source, let movie = store.source ?? game.movies.first {
            if available(movie) {
                SourceView(game:game,movie:movie).id(movie.id)
            } else { missing(movie) }
        } else if let clip = store.clip, let movie = game.playbackSource(clip) {
            if available(movie) {
                if [.review,.track].contains(store.section) {
                    ReviewDesk(game:game,movie:movie,clip:store.binding(game,clip))
                } else {
                    VStack(spacing:0) {
                        clipMenu(clip,movie)
                        Divider()
                        detail(clip,movie).id("\(clip.id)-\(store.section.rawValue)")
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                }
            } else { missing(movie) }
        } else {
            ContentUnavailableView {
                Label("还没有个人片段",systemImage:"film.stack")
            } description: {
                Text("先从原片识别背号，或暂停并框选球员，建立第一个片段。")
            } actions: {
                Button("打开识别与剪辑") { store.section = .source }.buttonStyle(.borderedProminent)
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
    func clipMenu(_ c:Highlight,_ movie:MovieSource) -> some View {
        HStack(spacing:12) {
            Text(game.identity).fontWeight(.semibold)
            Picker("片段",selection:Binding<UUID>(get:{ c.id },set:{ id in
                if let selected = game.clips.first(where:{$0.id == id}) { store.choose(game,clip:selected) }
            })) {
                ForEach(game.timeline) { item in
                    Text("\(game.source(item.sourceID)?.label ?? "") · \(item.range)   \(item.topic.rawValue) · \(item.status.rawValue)").tag(item.id)
                }
            }.labelsHidden().frame(maxWidth:350)
            Spacer()
            Button("回到个人回放") { store.section = .review }
        }.padding(.horizontal,18).padding(.vertical,10)
    }
    @ViewBuilder func detail(_ c:Highlight,_ movie:MovieSource) -> some View {
        let link = store.binding(game,c)
        if store.section == .technique {
            let refs = store.archive.matches.filter { $0.samePlayer(as:game) }.flatMap { $0.comparisonClips() }
                .filter { $0.id != c.id.uuidString }.sorted { a,b in
                    a.title.contains(c.topic.rawValue) && !b.title.contains(c.topic.rawValue)
                }
            TechniqueView(clip:TechniqueClip(id:c.id.uuidString,title:"\(game.name) · \(movie.label) #\(game.number)",url:movie.url,start:c.start,end:c.end,boxes:c.boxes,number:game.number),references:refs,record:link.technique) { text,images,time in
                store.ask(game,c,time:time,context:text,title:"个人技术分析",images:images)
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
