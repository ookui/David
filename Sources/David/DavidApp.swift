import SwiftUI
import AppKit
import Combine

typealias UIState<Value> = SwiftUI.State<Value>
extension Color {
    static let rinkAccent = Color(red:0.04,green:0.54,blue:0.60)
    static let inkBlue = Color(red:0.045,green:0.13,blue:0.22)
}
@main
enum Launch {
    static func main() {
        _ = AppLanguage.running
        MenuLanguage.preferSimplifiedGlyphs()
        DavidApp.main()
    }
}
struct DavidApp: App {
    @StateObject var store = LibraryStore()
    @StateObject var ai = AIService()
    @NSApplicationDelegateAdaptor(MacDelegate.self) var delegate
    var body: some Scene {
        Window("David", id:"home") {
            Workspace()
                .background(MainWindowReader())
                .onChange(of: store.section) { _, _ in Shortcuts.shared.endEditingSoon() }
                .onChange(of: store.clipID) { _, _ in Shortcuts.shared.endEditingSoon() }
                .environmentObject(store).environmentObject(ai)
                .chineseText()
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
        .commands { DavidCommands(store: store) }
        Window(ShortcutItem.overview.menu, id: "shortcuts") { ShortcutOverview() }
            .windowResizability(.contentSize)
        Settings {
            DavidSettingsView().environmentObject(store).environmentObject(ai)
        }
    }
}
/// One menu for everything that has a key: import and export, the pages, and
/// every playback, tactics, review and clip command.
struct DavidCommands: Commands {
    @ObservedObject var store: LibraryStore
    @ObservedObject var shortcuts = Shortcuts.shared
    @ObservedObject var bindings = KeyBindings.shared
    private let language = MenuLanguage.current
    static let menuTitle = MenuLanguage.current.text("操作", "Actions")
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        SidebarCommands()
        CommandGroup(replacing: .newItem) {}
        CommandMenu(Self.menuTitle) {
            button(.importVideo) { store.newGame() }.disabled(store.editor != nil || store.readFailure != nil || store.busy != nil)
            button(.exportReplay) { store.exportOpen = true }.disabled(store.clip == nil || store.busy != nil)
            Button(language.text("添加录像到当前比赛…","Add Video to Current Game…")) {
                if let g = store.current { let files = store.pickMovies(); if !files.isEmpty { store.attach(files, to: g) } }
            }.disabled(store.current == nil || store.current?.demo == true || store.busy != nil)
            Button(language.text("把当前比赛与其他录像合并…","Merge Current Game with Other Videos…")) { store.merging = store.current }
                .disabled(store.current.map { g in g.demo || !store.archive.matches.contains { $0.id != g.id && $0.kind == g.kind && !$0.demo } } ?? true || store.busy != nil)
            Section(language.text("页面","Pages")) {
                ForEach(SectionID.allCases) { s in
                    button(.page(s)) { store.section = s }
                        .disabled(!store.canOpen(s))
                }
            }
            ForEach(DavidCommand.Group.allCases, id: \.self) { group in
                Section(group.menuTitle) {
                    ForEach(DavidCommand.allCases.filter { $0.group == group }) { command in
                        button(command.item) { shortcuts.run(command) }
                            .disabled(!shortcuts.available.contains(command))
                    }
                }
            }
            button(.overview) { openWindow(id: "shortcuts") }
        }
    }
    private func button(_ item: ShortcutItem, action: @escaping () -> Void) -> some View {
        Button(item.menu,action:action).keyboardShortcut(bindings.combo(item).shortcut)
    }
}
@MainActor
final class MacDelegate: NSObject, NSApplicationDelegate {
    weak var store: LibraryStore?
    private var keys: AnyCancellable?
    func applicationDidFinishLaunching(_ notification: Notification) {
        Shortcuts.shared.startMonitoring()
        // SwiftUI leaves the keys of an existing menu as they were at launch.
        keys = KeyBindings.shared.$chosen.dropFirst().receive(on:DispatchQueue.main).sink { _ in
            KeyBindings.shared.apply(to:NSApp.mainMenu)
        }
    }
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
                    guard let s, s != store.section.sidebar else { return }
                    store.section = s == .coach ? store.lastTactics : s
                })) {
                    nav(.library)
                    nav(.growth)
                    if let g = store.current {
                        Section(g.kind.rawValue + " · " + g.name) {
                            nav(.source)
                            nav(.review,badge:g.clips.filter { $0.status == .pending }.count)
                            if g.kind != .practice { nav(.coach) }
                            nav(.technique)
                            nav(.summary)
                        }
                    }
                }.listStyle(.sidebar)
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
                        .onAppear { store.requestFusion(game.id) }
                }
            }
            .navigationTitle(store.section.title)
            .toolbar {
                // Keep the same toolbar items on every page and change only
                // their contents. Adding or removing items makes the window
                // lose its top safe area, which pushes the sidebar under the
                // window buttons.
                ToolbarItem(placement:.navigation) {
                    HStack(spacing:14) {
                        if let g = store.current, store.section != .library && store.section != .growth {
                            Menu {
                                ForEach(store.archive.matches) { item in Button(item.name) { store.open(item) } }
                                Divider()
                                Button("编辑信息与目标…") { store.editor = MatchDraft(value:g,urls:[],editing:true) }.disabled(store.busy != nil)
                            } label:{ Text(g.name).lineLimit(1).frame(maxWidth:200) }
                            if store.section.isClipPage, let c = store.clip {
                                ClipSwitcher(game:g,clip:c)
                            }
                        } else {
                            Text("David").font(.headline)
                        }
                    }
                }
                ToolbarItemGroup(placement:.primaryAction) {
                    Button { store.newGame() } label:{ Label("导入录像",systemImage:"plus") }
                        .disabled(store.busy != nil || store.readFailure != nil).help("导入比赛或训练录像",key:.importVideo)
                    Button { store.exportOpen = true } label:{ Label("导出回放",systemImage:"square.and.arrow.up") }
                        .disabled(store.clip == nil || store.busy != nil).help("导出个人回放",key:.exportReplay)
                }
            }
        }
        .sheet(item:$store.editor) { draft in ImportDialog(draft:draft) }
        .sheet(item:$store.merging) { g in MergeDialog(origin:g).environmentObject(store) }
        .sheet(isPresented:$store.exportOpen) { if let g = store.current { ExportDialog(game:g) } }
        .sheet(item:$store.prompt) { draft in AIReviewDialog(draft:draft) }
        .alert("David",isPresented:Binding(get:{ store.message != nil },set:{ if !$0 {store.message = nil} })) {
            Button("好") { store.message = nil }
        } message: { Text(store.message ?? "") }
    }
    func nav(_ s: SectionID, badge: Int = 0) -> some View {
        // The tag must be the row's outermost identity for the selection to show.
        Label(s.sidebarTitle,systemImage:s.icon).badge(badge).padding(.vertical,4)
            .disabled(!store.canOpen(s)).tag(s)
    }
}
struct GameWorkspace: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    var body: some View {
        if store.section == .summary {
            GameSummary(game:game)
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
                        detail(clip,movie).id("\(clip.id)-\(store.section.isTactics ? "tactics" : store.section.rawValue)")
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                        Divider()
                        ClipStrip(game:game,clip:clip,technique:store.section == .technique)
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
    func available(_ movie:MovieSource) -> Bool { movie.available }
    func missing(_ movie:MovieSource) -> some View {
        ContentUnavailableView {
            Label(movie.removed == true ? "原片已移除" : "找不到原片",systemImage:"film")
        } description:{ Text(movie.url.path).textSelection(.enabled) }
        actions:{
            if let saved = game.timeline.first(where: {
                $0.sourceID == movie.id && $0.status != .excluded && $0.analysis?.covers($0) == true
            }) {
                Button("查看已保存片段") { store.open(game, saved, .review) }.buttonStyle(.borderedProminent)
            }
            Button("重新关联原片…") { store.relink(game,movie) }
            if game.movies.count > 1 {
                Menu("切换录像") { ForEach(game.movies) { m in Button(m.label) { store.movieID = m.id; store.section = .source } } }
            }
        }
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
                          moments:link.moments,momentID:$store.momentID,goal:game.goal) { note in
                store.edit(game.id,c.id) { $0.notes.insert(note,at:0) }
            }
        } else {
            RinkView(url:movie.url,start:c.start,end:c.end,boxes:c.boxes,number:game.number,
                     color:game.color,demo:game.demo,simulation:store.section == .simulate,
                     coaching:store.section == .coach,decision:c.keyTime,
                     defaultAttack:movie.attack ?? .unknown,
                     onAttack:{ direction in
                        store.update(game.id) { g in
                            if let i = g.movies.firstIndex(where:{ $0.id == c.sourceID }) { g.movies[i].attack = direction }
                        }
                     },
                     game:game,clip:link,
                     board:link.board) { context,time,tactical in
                store.ask(game,c,time:time,context:context,title:store.section.rawValue,tactical:tactical)
            }
        }
    }
}

/// The clip being reviewed, in the window toolbar: previous, list, next, favourite.
struct ClipSwitcher: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    let clip: Highlight
    private var list: [Highlight] {
        store.section == .review || store.section == .track ? game.timeline : game.timeline.filter { $0.status != .excluded }
    }
    private var index: Int? { list.firstIndex { $0.id == clip.id } }
    var body: some View {
        HStack(spacing:4) {
            Button { step(-1) } label: { Image(systemName:"chevron.left") }
                .disabled((index ?? 0) <= 0).help("上一个片段",key:.previousClip)
            Menu {
                ForEach(Array(list.enumerated()),id:\.element.id) { i,item in
                    Button("\(i+1). \(game.source(item.sourceID)?.label ?? "") \(item.range) · \(item.status.rawValue)\(item.favorite ? " ★" : "")") {
                        store.choose(game,clip:item)
                    }
                }
            } label: {
                Text(index.map { "片段 \($0+1) / \(list.count) · \(clip.range)" } ?? "片段 · \(clip.range) · \(clip.status.rawValue)")
                    .monospacedDigit()
            }.fixedSize()
            Button { step(1) } label: { Image(systemName:"chevron.right") }
                .disabled(index.map { $0 >= list.count - 1 } ?? true).help("下一个片段",key:.nextClip)
            Button { store.edit(game.id,clip.id) { $0.favorite.toggle() } } label: {
                Image(systemName:clip.favorite ? "star.fill" : "star").foregroundStyle(clip.favorite ? Color.yellow : Color.secondary)
            }.help("收藏这个片段",key:.favorite)
        }
        .shortcuts("clips", refresh:[clip.id.uuidString, "\(index ?? -1)/\(list.count)"]) {
            var map: [DavidCommand: () -> Void] = [.favorite: { store.edit(game.id,clip.id) { $0.favorite.toggle() } }]
            if let i = index, i > 0 { map[.previousClip] = { step(-1) } }
            if let i = index, i < list.count - 1 { map[.nextClip] = { step(1) } }
            return map
        }
    }
    private func step(_ offset: Int) {
        guard let i = index, list.indices.contains(i + offset) else { return }
        store.choose(game,clip:list[i + offset])
    }
}
