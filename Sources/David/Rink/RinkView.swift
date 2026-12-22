import SwiftUI
import AVFoundation

private struct RinkDraft {
    var time: Double
    var video: [CGPoint] = []
    var ice: [CGPoint] = []
    var fixed = false
    var needsVideo: Bool { video.count == ice.count }
    var complete: Bool { video.count == 4 && ice.count == 4 }
    var registration: RinkRegistration {
        RinkRegistration(time: time, image: video, ice: ice, fixed: fixed)
    }
    var instruction: String {
        if complete {
            return registration.transform == nil ? "对应点无效，请撤回后重选。尽量将四点分散，避免三点在同一直线上。" :
                "核对四组标号。固定机位可连续投影，画面移动或变焦时请停止投影并重新校准。"
        }
        return needsVideo ? "第 \(video.count+1) 组 · 在录像中点一个可辨认的冰面标记，例如争球点或蓝线与围板的交点。" :
            "第 \(ice.count+1) 组 · 在右侧冰场点击相同的标记。四组点应尽量分散。"
    }
}

private func rinkTime(_ t: Double) -> String {
    let ms = Int((max(t,0) * 1000).rounded())
    return String(format:"%02d:%02d.%03d",ms / 60_000,ms / 1000 % 60,ms % 1000)
}

struct RinkView: View {
    let url: URL
    let start: Double
    let end: Double
    let boxes: [PlayerBox]
    let number: String
    let color: JerseyColor
    let demo: Bool
    let simulation: Bool
    let coaching: Bool
    var decision: Double? = nil
    /// Attack direction saved for this recording, used until the clip sets one.
    var defaultAttack: AttackDirection = .unknown
    var onAttack: (AttackDirection) -> Void = { _ in }
    /// The session and clip, for the clip's tactical decision points.
    var game: Match? = nil
    var clip: Binding<Highlight>? = nil
    /// Set on a copy that draws one video frame; see `at(_:)`.
    var frameTime: Double? = nil
    @Binding var board: RinkBoard
    let askAI: (String, Double, TacticalContext?) -> Void
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ai: AIService
    @RinkState private var timeline = IceTimeline()
    @RinkState private var rawPlay = RinkPlay()
    @RinkState private var camera = CameraMotion(samples:[])
    private var rawFocus: RinkToken? { rawPlay.tokens.first { $0.role == .focus } }
    @AppStorage("David.teammateLinks") private var showLinks = true
    @RinkState private var single: RinkPlay?
    @RinkState private var mapping = false
    @RinkState private var finder: KeeperFinder?
    /// Show the rough layout even where the ice could not be located.
    @AppStorage("David.showRoughBoard") private var showRough = false
    @RinkState private var report = StageReport()
    @RinkState private var calculating = false
    @RinkState private var revision = 0
    @RinkState private var reviewCall: UUID?
    @RinkState private var responseMessage = ""
    @RinkState private var reviewProgress = ""
    @RinkState private var routeComparison = true
    /// Switching clips creates a new player. Keep the user's transport choices.
    @SceneStorage("David.tactics.continuous") private var playAll = true
    @SceneStorage("David.tactics.speed") private var playbackSpeed = 1.0
    private static let speeds = [0.125, 0.25, 0.5, 1.0]
    private var stageEnds: [Double] { coaching && !playAll ? report.stages.map(\.end) : [] }
    /// In the staged review the board editing tools are hidden until asked for.
    @RinkState private var editingLineup = false
    /// Which picture fills the viewer; nil follows the mode.
    @RinkState private var showBoard: Bool?
    private var iceMap: IceMap { timeline.map(at:t) }
    private var live: RinkPlay { single ?? recorded }
    private var stage: ReviewStage? {
        guard coaching, draft == nil, plan == nil, routeComparison, (single == nil || report.isFilm),
              currentAdvice == nil, !calculating else { return nil }
        return report.current(at:t)
    }
    @AppStorage("David.showPlayerMarkers") private var markerVisible = true
    private var marker: PlayerMarker { PlayerMarker(boxes:boxes,number:number,visible:markerVisible && draft == nil) }
    @RinkState private var analysisProgress: Double?
    @RinkState private var refresh = 0
    @RinkState private var failure = ""
    @RinkState private var adviceID: UUID?
    @RinkState private var showingReply = false
    @RinkState private var showingNotes = false
    @RinkState private var showArrows = true

    private struct Scan: Equatable {
        let media: ReviewMedia
        let color: JerseyColor
        let boxes: [PlayerBox]
        let refresh: Int
    }
    private var scan: Scan { Scan(media:media,color:color,boxes:boxes,refresh:refresh) }
    private var suggestions: [TacticalAdvice] {
        (board.advice ?? []).filter { $0.time >= start && $0.time <= end }
    }
    private var currentAdvice: TacticalAdvice? {
        guard draft == nil, plan == nil, showArrows, !player.playing else { return nil }
        let active = suggestions.filter { $0.active(at:t) }
        return active.first { $0.id == adviceID } ?? active.first
    }
    private var lostFocus: CGPoint? {
        guard draft == nil, !proposed else { return nil }
        if let p = rawFocus?.lastKnownDuringGap(at:t), single == nil,
           live.tokens.first(where:{ $0.role == .focus })?.position(at:t,proposed:false) == nil {
            return iceMap.project(p)
        }
        return live.tokens.first { $0.role == .focus }?.lastKnownDuringGap(at:t)
    }

    private var count: Int {
        onBoard.tokens.filter { $0.role != .puck && $0.role != .referee && presence($0.id) > 0.3 && $0.position(at:t,proposed:proposed) != nil }.count
    }

    @StateObject private var player = ReviewPlayback(pagePeriod:0.1)
    @RinkState private var recorded = RinkPlay()
    @RinkState private var steady = SteadyPlay()
    @RinkState private var selected: UUID?
    @RinkState private var planID: UUID?
    @RinkState private var videoOnLeft = false
    @RinkState private var tool = RinkTool.move
    @RinkState private var routes = RinkRoutes.hidden
    @RinkState private var region = RinkRegion.full
    @RinkState private var draft: RinkDraft?
    @RinkState private var history: [RinkBoard] = []
    @RinkState private var future: [RinkBoard] = []
    @RinkState private var newName = ""
    @RinkState private var naming = false
    @RinkState private var editingName = false
    @RinkState private var asking = false
    @RinkState private var pendingQuestion: (String,Double,TacticalContext?)?
    @RinkState private var confirmDelete = false
    @RinkState private var notice = ""

    private var plan: RinkPlan? {
        simulation ? board.plans.first(where: { $0.id == planID }) : nil
    }
    private var t: Double { min(end, max(start, frameTime ?? player.position)) }
    /// This view at the frame on screen. While playing, the page itself follows
    /// in tenths of a second; only the marks and the board need every frame.
    private func at(_ time: Double) -> RinkView {
        var copy = self
        copy.frameTime = time
        return copy
    }
    private var proposed: Bool { if let plan { return t + 0.001 >= plan.time }; return false }
    private var work: RinkPlay { proposed ? (plan?.play ?? live) : live }
    /// In the review the board is read-only until the line-up tools are open,
    /// so that a stray click cannot store a position.
    private var editable: Bool { simulation ? proposed : !coaching || editingLineup || draft != nil }
    /// The board shows people joined over short losses of sight.
    private var onBoard: RinkPlay {
        guard !proposed, single == nil, !demo else { return work }
        return finder?.marking(steady.play,at:t,manual:manualKeepers) ?? steady.play
    }
    private var manualKeepers: Set<UUID> {
        let edited = Set((board.actual.tokens + (board.imageEdits?.tokens ?? [])).filter { $0.keeper != nil }.map(\.id))
        guard !edited.isEmpty else { return [] }
        return Set(steady.members.filter { !edited.isDisjoint(with:$0.value) }.map(\.key)).union(edited)
    }
    private func presence(_ id: UUID) -> Double {
        proposed || single != nil || demo ? 1 : steady.presence(id,at:t)
    }
    private var videoVisible: Bool { !simulation || videoOnLeft || plan == nil }
    private var registered: RinkRegistration? { board.registration(at:t) }
    private var selectedToken: RinkToken? { onBoard.tokens.first { $0.id == selected } }
    private var media: ReviewMedia { ReviewMedia(url:url,start:start,end:end) }
    private var moments: [Double] {
        let manual = (board.imageEdits?.times ?? []) + board.actual.times
        let times = manual + (plan?.play.times ?? []) + board.calibrations.map(\.time) + suggestions.map(\.time)
        let sightings = boxes.filter { $0.numberSeen }.map(\.time)
        let marks = times + sightings + [plan?.time, decision].compactMap { $0 }
        return Array(Set(marks.filter { $0 >= start && $0 <= end })).sorted()
    }

    /// A diagram in the wrong place is worse than none.
    private var boardHidden: Bool {
        !demo && draft == nil && plan == nil && registered == nil && !showRough && !timeline.hasReliableGeometry(at:t)
    }

    private var boardShown: Bool { showBoard ?? !coaching }

    /// The page: one large viewer that switches between video and board, a
    /// timeline under it, and the inspector on the right for the selection.
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                viewerHeader
                Group {
                    if draft != nil {
                        HStack(spacing: 8) { videoPanel; liveBoard }
                    } else if boardShown {
                        liveBoard
                    } else {
                        videoPanel
                    }
                }
                .background { RefreshTicker(playback:player,running:player.playing).allowsHitTesting(false).accessibilityHidden(true) }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                if !boardShown, draft == nil {
                    HStack(spacing:14) {
                        if let progress = analysisProgress, showLinks, !demo {
                            HStack(spacing:6) {
                                ProgressView(value:min(1,max(0,progress))).frame(width:90)
                                Text("正在识别队友 \(Int(min(1,max(0,progress))*100))%，完成后显示圈和队形").monospacedDigit()
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        PlayLegend(links:showLinks && !demo && !proposed,
                                   suggestion:currentAdvice != nil || report.stages.contains { !$0.suggested.isEmpty || $0.actions.contains { !$0.video.isEmpty } })
                    }
                        .frame(maxWidth:.infinity)
                }
                transport.disabled(draft != nil)
            }
            .padding(12)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            Divider()
            inspector.frame(width: 300)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .onAppear { open() }
        .onChange(of:media) { _,_ in open() }
        .task(id:scan) { await detectPlayers() }
        .task(id:scan) { await detectIce() }
        .task(id:revision) { await prepareStages() }
        .task(id:reviewCall) { await requestReview() }
        .onChange(of:stageEnds, initial:true) { _,ends in player.setStageEnds(ends) }
        .onChange(of:playbackSpeed, initial:true) { _,speed in player.speed = speed }
        .shortcuts("rink", refresh:[coaching, report.stages.isEmpty, draft == nil, player.available]) { rinkCommands }
        .onChange(of:boxes) { _,_ in updateProjection() }
        .onChange(of:marker) { _,value in player.setMarker(value) }
        .onChange(of:registered?.id) { _,_ in refreshSingleFrame() }
        .onChange(of:color) { _,_ in updateProjection() }
        .onChange(of:store.requestedAdvice) { _,id in
            if let id, let item = suggestions.first(where:{ $0.id == id }) { reveal(item) }
        }
        .onChange(of:board) { _,_ in updateProjection() }
        .onChange(of:simulation) { _,_ in open() }
        .onChange(of:coaching) { _,active in
            if active { updateProjection() }
            else { reviewCall = nil }
        }
        .onDisappear { player.close() }
        .alert(editingName ? "重命名推演" : "新建推演",isPresented:$naming) {
            TextField("方案名称",text:$newName)
            Button("取消",role:.cancel) {}
            Button("保存") { savePlan() }
                .disabled(newName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        } message: {
            Text(editingName ? "分开保存孩子和教练的选择，便于回看。" :
                "从 \(rinkTime(t)) 的已知站位开始，不复制后续录像中的路线。")
        }
        .confirmationDialog("删除当前推演？",isPresented:$confirmDelete,titleVisibility:.visible) {
            Button("删除推演",role:.destructive) {
                commit { b in b.plans.removeAll { $0.id == planID } }
                restore()
            }
        }
        .sheet(isPresented:$asking,onDismiss:{
            guard let pendingQuestion else { return }
            self.pendingQuestion = nil
            askAI(pendingQuestion.0,pendingQuestion.1,pendingQuestion.2)
        }) {
            RinkQuestionView(time:plan?.time ?? t, initial:questionDefaults) { q in
                let time = plan?.time ?? t
                let position = live.tokens.first { $0.role == .focus }?
                    .position(at:time,proposed:false,causal:true)?.point
                let coordinate = position.map {
                    let map = timeline.map(at:time)
                    return TacticalContext(space:demo || map.registration != nil ? .rink : .estimated,
                                           origin:$0,registrationID:map.registration?.id,
                                           projection:demo || map.registration != nil ? nil : map)
                }
                let estimated = !demo && !timeline.hasReliableGeometry(at:time) && timeline.map(at:time).registration == nil
                var prompt = q.prompt(play:live,plan:plan,number:number,time:time)
                if estimated {
                    prompt += "\n白板仅示意相对站位，地标不足，镜头运动可能影响位置变化。仅解释画面里能核对的接应、逼抢或回防关系，不指定目标点。"
                }
                pendingQuestion = (prompt,time,estimated ? nil : coordinate)
                asking = false
            }
        }
    }

    private var autoAttack: AttackDirection {
        let read = finder?.attack ?? .unknown
        return read == .unknown ? defaultAttack : read
    }
    private var attack: AttackDirection {
        let saved = board.review?.direction ?? .unknown
        return saved == .unknown ? autoAttack : saved
    }

    private func setAttack(_ direction: AttackDirection) {
        player.pause()
        var value = board.review ?? ReviewSettings()
        value.direction = direction
        value.response = nil
        value.film = nil
        board.review = value
        if defaultAttack == .unknown { onAttack(direction) }
    }

    private var viewerHeader: some View {
        HStack(spacing:10) {
            Picker("画面",selection:Binding(get:{ boardShown },set:{ showBoard = $0 })) {
                Text("录像").tag(false)
                Text("白板").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width:150).disabled(draft != nil)
            Button { showBoard = !boardShown } label: { Image(systemName:"arrow.left.arrow.right") }
                .help("切换录像 / 白板",key:.toggleBoard).disabled(draft != nil)
            Toggle(isOn:$showLinks) {
                Label("队友阵型",systemImage:"point.3.connected.trianglepath.dotted")
            }
            .toggleStyle(.button).disabled(draft != nil || proposed)
            .help("同队球员沿站位围成多边形。只看到两人时显示一条线。")
            if let stage {
                let state = report.state(stage)
                Text("第 \(stage.id) 段").fontWeight(.semibold)
                Text(state.rawValue).font(.caption.bold()).foregroundStyle(.white)
                    .padding(.horizontal,6).padding(.vertical,2).background(state.tint,in:Capsule())
                Text(stage.action(at:t)?.label ?? report.decision(stage)?.cue ?? stage.title).lineLimit(1)
            } else if let plan {
                Text(plan.name).fontWeight(.semibold).lineLimit(1)
                if proposed { Button("回到决策点") { player.seek(plan.time) }.buttonStyle(.link) }
            }
            Spacer(minLength:4)
            if simulation {
                Button("退出推演") { store.section = .coach }
            } else {
                Menu {
                    Button("推演：换一种选择试试") { store.section = .simulate }
                    Button("战术提问…") { askQuestion() }
                    let notes = store.clip?.tacticalNotes ?? []
                    Button("全部问答 · \(notes.count)") { showingNotes = true }.disabled(notes.isEmpty)
                } label: { Image(systemName:"ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("推演、战术提问和问答记录")
                .disabled(draft != nil)
            }
            Text(rinkTime(t)).monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    /// Inspector: the mode, our attack direction, then only what belongs to
    /// the current mode and selection. Everything wraps to the column width.
    private var inspector: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                if draft != nil {
                    section("校准冰面") { calibrationControls }
                } else {
                    if let token = selectedToken, token.role != .focus, token.role != .puck, !coaching || editingLineup {
                        section("选中的棋子") { tokenControls(token) }
                    }
                    if simulation {
                        section("推演方案") { planControls }
                    } else {
                        if let game, let clip {
                            TacticalMoments(game:game,clip:clip,time:t) { player.seek($0) }
                        }
                        Divider()
                        attackRow
                        StageList(report:report,time:t,busy:reviewCall != nil,
                                  preparing:calculating || analysisProgress != nil || mapping,
                                  message:reviewCall != nil ? reviewProgress : responseMessage,
                                  onChange:{ prefs in
                                      player.pause()
                                      var edited = prefs
                                      edited.film = nil
                                      board.review = edited
                                  },
                                  onSelect:{ selectStage($0,play:true) },
                                  onAction:{ showAction($0) },
                                  onReview:{ player.pause(); responseMessage = ""; reviewCall = UUID() },
                                  onCancel:{ reviewCall = nil; responseMessage = "" })
                        adviceControls
                    }
                }
                Text(instruction).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            .padding(14)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .sheet(isPresented:$showingNotes) { notesSheet }
    }

    /// Teams change ends. The goalkeepers show which way this clip goes, so
    /// a direction saved for the whole file no longer has to fit every period.
    private var attackRow: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Text("我方进攻").font(.callout)
                Picker("我方进攻方向",selection:Binding(get:{ attack },set:{ setAttack($0) })) {
                    ForEach(AttackDirection.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
                Spacer(minLength:0)
            }
            let read = finder?.attack ?? .unknown
            if read != .unknown, read != attack {
                HStack(alignment:.firstTextBaseline) {
                    Text("按守门员位置，这一段是\(read.rawValue)。").font(.caption).foregroundStyle(.orange)
                    Button("改过来") { setAttack(read) }.buttonStyle(.link).font(.caption)
                }
            } else if read != .unknown, (board.review?.direction ?? .unknown) == .unknown {
                Text("按守门员位置自动判断。").font(.caption).foregroundStyle(.secondary)
            } else if attack == .unknown {
                Text("确认方向后可分析回防和前插。").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment:.leading,spacing:8) {
            Text(title).font(.headline)
            content()
        }
    }

    @ViewBuilder private var planControls: some View {
        Menu {
            Button("恢复真实站位") { restore() }
            Divider()
            ForEach(board.plans) { value in
                Button("\(value.name) · \(rinkTime(value.time))") { choosePlan(value) }
                    .disabled(value.time < start || value.time > end)
            }
            if plan != nil {
                Divider()
                Button("重命名…") { beginPlan(rename:true) }
                Button("删除当前推演…",role:.destructive) { confirmDelete = true }
            }
        } label: {
            Text(plan?.name ?? "真实站位").lineLimit(1)
        }
        HStack {
            Button("新建推演",systemImage:"plus") { beginPlan(rename:false) }
                .disabled(analysisProgress != nil && board.detected == nil)
            Button("恢复实况") { restore() }.disabled(plan == nil)
        }
    }

    private func tokenControls(_ token: RinkToken) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Picker("阵营",selection:Binding(get:{ token.role },set:{ role in
                player.pause()
                changePlay { play in
                    for id in identities(token) {
                        if let i = play.tokens.firstIndex(where:{ $0.id == id }) {
                            play.tokens[i].role = role
                        } else {
                            var edit = RinkToken(role:role)
                            edit.id = id
                            play.tokens.append(edit)
                        }
                    }
                }
            })) {
                ForEach([RinkRole.teammate,.opponent,.unknown,.referee],id:\.self) { Text($0.rawValue).tag($0) }
            }.disabled(!editable)
            if token.role == .teammate || token.role == .opponent {
                Toggle("守门员（不连进队形）",isOn:Binding(get:{ token.keeper == true },set:{ value in
                    player.pause()
                    changePlay { play in
                        for id in identities(token) {
                            if let i = play.tokens.firstIndex(where:{ $0.id == id }) { play.tokens[i].keeper = value }
                            else {
                                var edit = RinkToken(role:token.role)
                                edit.id = id
                                edit.keeper = value
                                play.tokens.append(edit)
                            }
                        }
                    }
                })).disabled(!editable)
            }
            Button("从当前帧起隐藏") { hideSelected() }
                .disabled(!editable || selectedToken?.position(at:t,proposed:proposed) == nil)
        }
    }

    @ViewBuilder private var adviceControls: some View {
        if !suggestions.isEmpty {
            section("AI 记录") {
                if let item = currentAdvice {
                    Button("查看当前建议") { showingReply = true }
                        .popover(isPresented:$showingReply) {
                            ScrollView {
                                VStack(alignment:.leading,spacing:10) {
                                    Text(item.label).font(.headline)
                                    Text(item.reply).textSelection(.enabled).lineLimit(nil)
                                    if !item.canShowInMovie(on:board) {
                                        Text("缺少原来的校准或终点超出画面，仅在白板显示。").foregroundStyle(.secondary)
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading).padding()
                            }.frame(width:360,height:230)
                        }
                }
                if !suggestions.isEmpty {
                    Toggle("显示 AI 建议箭头",isOn:$showArrows)
                    Menu("AI 建议路线 · \(suggestions.count)") {
                        ForEach(suggestions) { item in Button(rinkTime(item.time)+" · "+item.label) { reveal(item) } }
                    }
                }
            }
        }
    }

    /// Settings that only affect the board, in the board's own menu.
    private var boardMenu: some View {
        Menu {
            Section("冰面") {
                Button("校准冰面（点四个标记）…") {
                    player.pause()
                    draft = RinkDraft(time:t)
                    region = .full
                    tool = .move
                    selected = nil
                    notice = ""
                }.disabled(simulation || !player.available)
                if registered?.fixed == true && !simulation {
                    Button("停止沿用校准") {
                        player.pause()
                        register(RinkRegistration(time:t,image:[],ice:[],fixed:false))
                    }
                }
                if !demo {
                    Menu("拍摄区域 · " + (board.area == nil ? "自动" : iceMap.zone.title)) {
                        Button("自动识别") { commit { $0.area = nil } }
                        Divider()
                        ForEach([IceZone.left,.center,.right,.full],id:\.self) { zone in
                            Button("指定为" + zone.title) { commit { $0.area = zone } }
                        }
                    }.disabled(registered != nil || plan != nil)
                    Button("重新识别其他球员") { refresh += 1 }.disabled(analysisProgress != nil)
                }
            }
            Section("显示") {
                Picker("视角",selection:$region) {
                    ForEach(RinkRegion.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Picker("路线",selection:$routes) {
                    ForEach(RinkRoutes.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                if coaching { Toggle("显示分段路线",isOn:$routeComparison) }
                Toggle("定位不准时也显示大致站位",isOn:$showRough)
            }
        } label: {
            Image(systemName:"gearshape")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("校准冰面、拍摄区域、视角和路线显示")
    }

    private var calibrationControls: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(draft?.instruction ?? "").font(.callout).fixedSize(horizontal:false,vertical:true)
            Text("已配对 \(draft?.ice.count ?? 0) / 4").monospacedDigit()
            Toggle("固定机位，连续投影",isOn:Binding(get:{draft?.fixed ?? false},set:{draft?.fixed = $0}))
            HStack {
                Button("撤回一点") {
                    if draft?.needsVideo == true { _ = draft?.ice.popLast() }
                    else { _ = draft?.video.popLast() }
                }.disabled(draft?.video.isEmpty != false)
                Button("取消") { draft = nil }
            }
            Button("应用校准") {
                if let draft, draft.complete, draft.registration.transform != nil {
                    register(draft.registration)
                    self.draft = nil
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(draft?.complete != true || draft?.registration.transform == nil)
        }
    }

    private var questionDefaults: RinkQuestion {
        var q = RinkQuestion()
        var roles = attack == .unknown ? [] : [attack.rawValue]
        if coaching, let stage = report.current(at:t) {
            q.possession = report.state(stage)
            if let task = report.settings.tasks?[stage.id], task != .unknown, q.possession.side == .home {
                roles.append(task.rawValue)
            }
        }
        q.roles = roles.joined(separator:"，")
        return q
    }

    private func askQuestion() {
        player.pause()
        if let plan { player.seek(plan.time) }
        asking = true
    }

    private var notesSheet: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack {
                Text("问答记录").font(.title3.bold())
                Spacer()
                Button("关闭") { showingNotes = false }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(store.clip?.tacticalNotes ?? []) { note in
                        Button(note.module + " · " + rinkTime(note.time)) {
                            showingNotes = false
                            if let route = suggestions.first(where:{ $0.id == note.id }) { reveal(route) }
                            else { player.seek(note.time) }
                        }.buttonStyle(.link)
                        DisclosureGroup("查看问题") { Text(note.question).textSelection(.enabled) }
                        Text(note.reply).textSelection(.enabled)
                        Divider()
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).lineLimit(nil).padding()
            }
        }.frame(width:460,height:420)
    }

    /// Board editing as a slim vertical toolbar on the board's left edge.
    private var boardTools: some View {
        VStack(spacing:4) {
            ForEach(RinkTool.allCases,id:\.self) { action in
                Button {
                    player.pause()
                    tool = action
                    notice = ""
                } label: {
                    Image(systemName:action.icon).foregroundStyle(action.role?.tint ?? Color.primary)
                        .frame(width:26,height:24)
                        .background(tool == action ? Color.accentColor.opacity(0.2) : Color.clear,in:RoundedRectangle(cornerRadius:5))
                }
                .buttonStyle(.plain).help(action.rawValue)
                .disabled(!editable && action != .move)
            }
            Divider().frame(width:22)
            Button { undo() } label: { Image(systemName:"arrow.uturn.backward").frame(width:26,height:22) }
                .buttonStyle(.plain).disabled(history.isEmpty).help("撤销")
            Button { redo() } label: { Image(systemName:"arrow.uturn.forward").frame(width:26,height:22) }
                .buttonStyle(.plain).disabled(future.isEmpty).help("重做")
            if let arrow = work.arrows.last(where: { $0.time <= t }) {
                Button { changePlay { $0.arrows.removeAll { $0.id == arrow.id } } } label: {
                    Image(systemName:"trash").frame(width:26,height:22)
                }.buttonStyle(.plain).disabled(!editable).help("移除当前路线")
            }
        }
        .padding(5)
        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:8))
    }

    private var liveBoard: some View {
        PlaybackFrame(clock:player.clock) { at($0).boardPanel }
    }

    private var boardPanel: some View {
        let showTools = !coaching || editingLineup
        let hidden = boardHidden
        // Between stages, do not fill a gap with the board's uncorrected
        // trail. A panning camera can make a stationary player appear to skate.
        let boardRoutes: RinkRoutes = coaching && !demo && !timeline.hasReliableGeometry(at:t) ? .hidden : routes
        return IceSurface(play:hidden ? board.actual : onBoard,time:t,number:number,proposed:proposed,
                   region:region,routes:boardRoutes,tool:tool,selected:selected,calibration:draft?.ice,
                   editable:editable,onPause:{player.pause()},
                   onSelect:{ id in
                        selected = id
                        if id != nil && routes == .hidden { routes = .selected }
                   },
                   onPlace:place,onDraw:draw,onRegister:{ p in
                        if draft?.needsVideo == false { draft?.ice.append(p) }
                   },advice:hidden ? nil : currentAdvice?.onIce(iceMap),lastKnown:hidden ? nil : lostFocus,stage:hidden ? nil : stage,
                   showTeammateLinks:!hidden && showLinks && draft == nil && !proposed,presence:presence)
            .padding(.horizontal,showTools ? 44 : 8).padding(.vertical,26)
            .overlay {
                if hidden {
                    VStack(spacing:8) {
                        if mapping {
                            ProgressView().controlSize(.small)
                            Text("正在定位冰面…").font(.headline)
                        } else {
                            Text("这一刻认不准冰面位置").font(.headline)
                            Text("为避免误导，不画俯视站位。请看录像，或校准冰面。").font(.callout).foregroundStyle(.secondary)
                            HStack {
                                Button("看录像") { showBoard = false }
                                Button("仍显示大致站位") { showRough = true }
                            }
                        }
                    }
                    .padding(18).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12))
                }
            }
            .overlay(alignment:.topLeading) {
                HStack(spacing:8) {
                    Text(draft != nil ? "白板：点对应的冰面标记" :
                         (demo ? "演示" : hidden ? "冰面未定位" : (lostFocus != nil ? "暂时遮挡 · 虚线为上次位置" : iceMap.title)) +
                         (hidden ? "" : failure.isEmpty ? " · \(count) 人" : " · 识别未完成"))
                    if proposed { Text("推演 · 自动保存").foregroundStyle(.teal) }
                }
                .font(.caption).foregroundStyle(.secondary).padding(8)
            }
            .overlay(alignment:.topTrailing) { boardMenu.padding(6) }
            .overlay(alignment:.leading) {
                if draft == nil {
                    if showTools { boardTools.padding(.leading,6) }
                    else {
                        Button { editingLineup = true } label: { Image(systemName:"pencil").frame(width:26,height:24) }
                            .buttonStyle(.plain).padding(5).background(.regularMaterial,in:RoundedRectangle(cornerRadius:8))
                            .padding(.leading,6).help("修正站位：改阵营、移动或隐藏棋子")
                    }
                }
            }
            .overlay(alignment:.bottom) {
                HStack(spacing:10) {
                    if attack != .unknown, region == .full {
                        Text(attack == .right ? "◀ 本方球门" : "◀ 对方球门")
                    }
                    Spacer(minLength:0)
                    if let stage, stage.reliableIce {
                        Capsule().fill(StageDrawing.actualColor).frame(width:16,height:3); Text("实际")
                        if !stage.suggested.isEmpty || stage.action(at:t)?.ice.isEmpty == false {
                            Capsule().fill(StageDrawing.suggestedColor).frame(width:16,height:3); Text("参考")
                        }
                    }
                    ForEach([RinkRole.focus,.teammate,.opponent,.unknown,.referee],id:\.self) { role in
                        PlayerKey(role:role); Text(role == .focus ? "本人" : role.rawValue)
                        if role == .opponent { PlayerKey(role:.teammate,keeper:true); Text("守门员") }
                    }
                    if attack != .unknown { Text("· 我方进攻 " + (attack == .right ? "→" : "←")).fontWeight(.semibold) }
                    Spacer(minLength:0)
                    if attack != .unknown, region == .full {
                        Text(attack == .right ? "对方球门 ▶" : "本方球门 ▶")
                    }
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal,10).padding(.bottom,5)
                .allowsHitTesting(false)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Color.secondary.opacity(0.075),in:RoundedRectangle(cornerRadius:12))
    }

    /// Everything that has to stay on the ice and the skaters as they move.
    @ViewBuilder private func frameMarks(in rect: CGRect) -> some View {
        if showLinks, !demo, draft == nil, !proposed {
            TeammateVideoOverlay(play:(finder?.marking(live,at:t,ids:steady.ids(for:),manual:manualKeepers) ?? live).keepingFocus(at:t),
                                 image:rawPlay.keepingFocus(at:t),time:t,map:iceMap)
                .frame(width:rect.width,height:rect.height)
                .position(x:rect.midX,y:rect.midY)
        }
        if coaching, !demo, draft == nil, (single == nil || report.isFilm), currentAdvice == nil, routeComparison,
           let focus = recorded.tokens.first(where: { $0.role == .focus }) ?? rawFocus {
            StageVideoOverlay(stage:stage,time:t,map:iceMap,focus:focus,image:rawFocus,camera:camera)
                .frame(width:rect.width,height:rect.height)
                .position(x:rect.midX,y:rect.midY)
                .allowsHitTesting(false)
        }
    }

    private var videoPanel: some View {
        VStack(spacing:0) {
            GeometryReader { proxy in
                let rect = AVMakeRect(aspectRatio:player.dimensions,insideRect:CGRect(origin:.zero,size:proxy.size))
                ZStack(alignment:.topLeading) {
                    Color.black
                    ReviewMovieLayer(player:player.player).allowsHitTesting(false)
                    PlaybackFrame(clock:player.clock) { at($0).frameMarks(in:rect) }
                    if let video = currentAdvice?.video(on:board) {
                        VideoAdviceOverlay(advice:[video],time:t)
                            .frame(width:rect.width,height:rect.height)
                            .position(x:rect.midX,y:rect.midY)
                            .allowsHitTesting(false)
                    }
                    if let error = player.problem {
                        Text(error).foregroundStyle(.white).padding()
                    }
                    if let draft {
                        ForEach(Array(draft.video.enumerated()),id:\.offset) { i,p in
                            Text("\(i+1)").font(.caption.bold()).foregroundStyle(.white)
                                .frame(width:19,height:19).background(.indigo,in:Circle())
                                .overlay(Circle().stroke(.white,lineWidth:1))
                                .position(x:rect.minX+p.x*rect.width,y:rect.minY+p.y*rect.height)
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { p in
                    guard rect.contains(p),rect.width>0,rect.height>0 else { return }
                    let point = CGPoint(x:(p.x-rect.minX)/rect.width,y:(p.y-rect.minY)/rect.height)
                    if let draft {
                        if draft.needsVideo && !draft.complete { self.draft?.video.append(point) }
                    } else if !simulation, let role = tool.role {
                        player.pause()
                        guard let ice = iceMap.projectOnIce(point) else {
                            notice = "校准冰面后可在录像上点冰刀位置，也可以直接在白板上摆放。"
                            return
                        }
                        place(RinkToken(role:role),ice)
                    } else { player.toggle() }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius:10))
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var instruction: String {
        if let draft { return draft.instruction }
        if !notice.isEmpty { return notice }
        if !failure.isEmpty { return failure }
        if let item = currentAdvice {
            return "AI 建议 · " + item.label + (item.pass ? "（虚线传球）" : "（实线滑行）") +
                (item.canShowInMovie(on:board) ? "。点“查看建议”阅读原因，播放后箭头自动隐藏。" : "。原有校准不可用或终点超出画面，箭头仅在白板显示。")
        }
        if lostFocus != nil && tool == .move {
            return "\(number) 号暂时无法定位。虚线圈表示最后一次可靠位置，重新识别后恢复实心标记。"
        }
        if simulation && plan == nil { return "暂停在做决定的时刻，点“新建推演”保存自己的选择。右上角可切换局部视角和路线。" }
        if simulation && !editable { return "还未到推演起点。请在时间线上前进到决策时刻，再移动棋子。" }
        if tool.role != nil { return !simulation ? "点录像中球员的冰刀或冰球位置，也可直接在白板上摆放。球权不明时请隐藏冰球。" : "点击白板摆放棋子。录像中看不清球时，请留空或选中冰球后点隐藏。" }
        if tool == .pass || tool == .skate { return "在白板上按住鼠标拖出路线。传球用虚线，滑行用实线。路线记录在当前时间点。" }
        if let selectedToken, selectedToken.position(at:t,proposed:proposed) == nil {
            return "选中的" + selectedToken.role.label + "在这一帧没有定位。" +
                (editable ? "若看得到，请点击白板更新这个棋子的位置。" : "如需补放，先点白板左侧的铅笔。")
        }
        if proposed { return "右侧为独立推演。向前移动时间，再拖动棋子设置下一站位。选择“恢复实况”可退出推演，原方案保留。" }
        if let progress = analysisProgress, progress < 1 {
            return "正在本机识别队友和对手。完成后再核对阵营、创建推演或提问，白板将随录像同步移动。"
        }
        if analysisProgress == nil && count == 0 {
            return "当前帧没有可靠站位。可前后移帧，或点录像中的冰刀补充站位。"
        }
        if coaching, report.settings.film != nil {
            return "金色实线是孩子已滑过的路线，紫色虚线是 AI 建议。点击右侧动作可回到对应画面。"
        }
        if !demo, iceMap.sight == nil, iceMap.zone == .unknown, registered == nil, !mapping {
            return "未辨明冰面区域。可在上方指定左区、中区或右区，也可用四个冰面标记校准。"
        }
        return "点左侧铅笔可修正球员阵营和站位。金色是孩子本人，蓝色圆点是队友，红色菱形是对手。"
    }

    private var hint: some View {
        HStack(spacing:6) {
            Image(systemName:draft == nil ? "info.circle":"scope").foregroundStyle(.secondary)
            Text(instruction).font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
        }.frame(minHeight:32,alignment:.leading)
    }

    private var transport: some View {
        VStack(spacing:7) {
            if coaching && !report.stages.isEmpty {
                StageStrip(report:report,start:start,end:end,time:t) { selectStage($0,play:true) }
                    .padding(.horizontal,48)
            }
            HStack(spacing:10) {
                Text(rinkTime(t)).monospacedDigit().font(.callout)
                Slider(value:Binding(get:{t},set:{player.seek($0)}),in:start...max(start+0.001,end))
                    .accessibilityLabel("录像与白板同步进度")
                Text(rinkTime(end)).monospacedDigit().font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing:10) {
                if coaching && !report.stages.isEmpty {
                    Button { stepStage(-1) } label: { Image(systemName:"backward.end.fill") }.help("上一阶段",key:.previousStage)
                    Button { player.toggle() } label: {
                        Label(player.playing ? "暂停" : "播放",systemImage:player.playing ? "pause.fill" : "play.fill")
                    }
                    .buttonStyle(.borderedProminent).disabled(!player.available)
                    .help(playAll ? "从当前位置连续播放或暂停" : "从当前位置播放，到段尾暂停",key:.playPause)
                    Button { stepStage(1) } label: { Image(systemName:"forward.end.fill") }.help("下一阶段",key:.nextStage)
                    Toggle("连续播放",isOn:$playAll).toggleStyle(.checkbox).help("取消勾选后在每段结尾暂停，播放速度保持不变",key:.playThrough)
                    Divider().frame(height:16)
                    Button { player.step(-1) } label: { Image(systemName:"backward.frame.fill") }.help("上一帧")
                    Button { player.step(1) } label: { Image(systemName:"forward.frame.fill") }.help("下一帧")
                } else {
                    Button { player.seek(start) } label: { Image(systemName:"backward.end.fill") }.help("回到片段起点")
                    Button { player.step(-1) } label: { Image(systemName:"backward.frame.fill") }.help("上一帧")
                    Button { player.toggle() } label: { Image(systemName:player.playing ? "pause.fill":"play.fill").frame(width:21) }
                        .buttonStyle(.borderedProminent).disabled(!player.available).help(player.playing ? "暂停" : "播放")
                    Button { player.step(1) } label: { Image(systemName:"forward.frame.fill") }.help("下一帧")
                    Toggle(isOn:$player.repeats) { Image(systemName:"repeat") }.toggleStyle(.button).help("循环播放片段")
                }
                Spacer()
                Picker("速度",selection:$playbackSpeed) {
                    ForEach(Self.speeds,id:\.self) { rate in Text(rate == 1 ? "原速 1×" : String(format:"%g×",rate)).tag(rate) }
                }.labelsHidden().frame(width:88).help("所有阶段沿用同一倍速，按 − 或 = 调整")
                if !coaching {
                    Button { if let m = moments.last(where: { $0 < t - 0.002 }) { player.seek(m) } } label: { Image(systemName:"chevron.left.2") }
                        .disabled(!moments.contains(where: { $0 < t - 0.002 })).help("上一标记")
                    Button { if let m = moments.first(where: { $0 > t + 0.002 }) { player.seek(m) } } label: { Image(systemName:"chevron.right.2") }
                        .disabled(!moments.contains(where: { $0 > t + 0.002 })).help("下一标记")
                }
            }
        }
    }

    private func open() {
        let item = suggestions.first { $0.id == store.requestedAdvice }
        let preferred = decision ?? boxes.first(where: { $0.numberSeen })?.time ?? start
        let initial = item?.time ?? store.seek ?? (coaching ? start : preferred)
        player.open(media,at:initial,marker:marker)
        store.seek = nil
        store.requestedAdvice = nil
        planID = nil
        draft = nil
        tool = .move
        routes = .selected
        selected = RinkToken.hero
        notice = ""
        region = .full
        reviewCall = nil
        report = StageReport()
        responseMessage = ""
        routeComparison = true
        adviceID = item?.id
        history = []
        future = []
        updateProjection()
    }

    private func reveal(_ item: TacticalAdvice) {
        player.seek(item.time)
        planID = nil
        showBoard = false
        tool = .move
        region = .full
        selected = RinkToken.hero
        showArrows = true
        adviceID = item.id
        store.seek = nil
        store.requestedAdvice = nil
        notice = ""
        updateProjection()
    }

    private func updateProjection() {
        let depth = board.cameraViewport(boxes:boxes,start:start,end:end,color:color)
        let projection = IceTimeline(board:board,depth:depth)
        timeline = projection
        camera = CameraMotion(samples:projection.samples)
        let play = board.onIce(boxes:boxes,start:start,end:end,color:color,timeline:projection,demo:demo)
        let set = board.review?.direction ?? .unknown
        let corrected = Set((board.actual.tokens + (board.imageEdits?.tokens ?? [])).map(\.id))
        steady = SteadyPlay(play:play,corrected:corrected) { demo || projection.hasReliableGeometry(at:$0) }
        let reading = KeeperFinder(play:steady.play,attack:set == .unknown ? defaultAttack : set) { demo || projection.hasReliableGeometry(at:$0) }
        finder = reading
        recorded = steady.marking(play,keepers:reading.keepers)
        rawPlay = board.picturePlay(boxes:boxes,start:start,end:end,color:color,timeline:projection)
        refreshSingleFrame()
        if coaching {
            reviewCall = nil
            calculating = true
            revision += 1
        }
    }

    private func refreshSingleFrame() {
        if registered?.fixed == false {
            single = board.synchronizedPlay(boxes:boxes,start:start,end:end,color:color,imageSpace:false)
        } else { single = nil }
    }

    private func detectIce() async {
        guard !demo, refresh > 0 || board.coverage?.covers(start,end) != true else { mapping = false; return }
        let key = scan
        mapping = true
        defer { if !Task.isCancelled { mapping = false } }
        do {
            let known = clip.flatMap { c in game?.knownRig(c.wrappedValue.sourceID,except:refresh > 0 ? nil : c.wrappedValue.id) }
            let found = try await IceZoneDetector.survey(url:url,start:start,end:end,known:known)
            try Task.checkCancellation()
            guard key == scan else { return }
            board.coverage = IceCoverage(start:start,end:end,samples:found.samples,rig:found.rig,shape:found.shape)
            judgeScene()
        } catch {
            if !Task.isCancelled { notice = "未能自动定位冰面。可在上方指定本段区域。" }
        }
    }

    /// Both the ice and the skaters are needed to count who is on the ice.
    private func judgeScene() {
        guard !demo, let clip, board.coverage?.covers(start,end) == true,
              board.detected?.matches(start:start,end:end,color:color,boxes:boxes) == true else { return }
        let value = clip.wrappedValue, color = color, side = defaultAttack
        Task {
            let scene = await Task.detached { ClipReading(clip:value,color:color,defaultAttack:side,demo:false).scene(value) }.value
            if let scene, clip.wrappedValue.id == value.id, clip.wrappedValue.autoScene != scene { clip.wrappedValue.autoScene = scene }
        }
    }

    private func prepareStages() async {
        guard coaching else { return }
        var saved = board.review
        if (saved?.direction ?? .unknown) == .unknown, autoAttack != .unknown {
            var value = saved ?? ReviewSettings()
            value.direction = autoAttack
            saved = value
        }
        let scene = recorded, projection = timeline, prefs = saved, focus = rawFocus
        let first = start, last = end, tag = number, isDemo = demo
        let result = await Task.detached(priority:.userInitiated) {
            StageReport.prepare(play:scene,start:first,end:last,number:tag,
                                timeline:projection,settings:prefs,demo:isDemo,rawFocus:focus)
        }.value
        guard !Task.isCancelled else { return }
        if result.key != report.key { responseMessage = "" }
        report = result
        calculating = false
    }

    private func requestReview() async {
        guard let request = reviewCall, coaching else { return }
        let source = report
        let provider = ai.provider
        let model = provider.rawValue + " · " + ai.modelName
        defer { if reviewCall == request { reviewCall = nil; reviewProgress = "" } }
        do {
            if source.isFilm {
                guard let focus = rawFocus else { throw LocalError("未找到目标球员。") }
                let view = timeline, scene = recorded, movie = url
                let direction = source.settings.direction
                var groups = [[FilmPhase]]()
                for (i,batch) in source.batches.enumerated() {
                    try Task.checkCancellation()
                    guard reviewCall == request, source.key == report.key else { return }
                    let step = "\(i+1) / \(source.batches.count)"
                    reviewProgress = "正在提取录像画面  " + step
                    let images = try await TacticalFrames.images(url:movie,times:batch.times,focus:focus)
                    try Task.checkCancellation()
                    let prompt = batch.prompt(focus:focus,play:scene,timeline:view,direction:direction)
                    reviewProgress = "正在判断控球、接应与跑位  " + step
                    let reply = try await ai.analyze(prompt,images:images,using:provider)
                    try Task.checkCancellation()
                    groups.append(try batch.parse(reply,focus:focus,timeline:view))
                }
                guard reviewCall == request, report.key == source.key, !calculating else { return }
                var prefs = source.settings
                let marked = source.batches.filter { $0.state != .unknown || $0.task != .unknown }.map(\.start)
                let phases = TacticalFilm.joined(groups,marks:(prefs.splits ?? []) + marked)
                prefs.film = TacticalFilm(key:source.key,model:model,phases:phases)
                board.review = prefs
                store.save()
                let actions = phases.flatMap(\.actions)
                if let target = actions.first(where:{ !$0.video.isEmpty }) ?? actions.first { showAction(target) }
                return
            }
            let text = try await ai.analyze(source.prompt,images:[],using:provider)
            let answers = try StageCoach.parse(text,stages:source.stages)
            try Task.checkCancellation()
            guard reviewCall == request, report.key == source.key, !calculating else { return }
            var prefs = source.settings
            prefs.response = StageResponse(key:source.key,model:model,decisions:answers)
            board.review = prefs
            store.save()
            if let first = answers.first, let target = source.stages.first(where: { $0.id == first.id }) {
                selectStage(target,play:false)
            }
        } catch {
            if !Task.isCancelled && reviewCall == request { responseMessage = "AI 复盘未完成，保留原路线。"+error.localizedDescription }
        }
    }

    private var rinkCommands: [DavidCommand: () -> Void] {
        guard draft == nil else { return [:] }
        let speeds = Self.speeds
        var map: [DavidCommand: () -> Void] = [
            .toggleBoard: { showBoard = !boardShown },
            .slower: { playbackSpeed = speeds.last { $0 < playbackSpeed - 0.001 } ?? speeds[0] },
            .faster: { playbackSpeed = speeds.first { $0 > playbackSpeed + 0.001 } ?? speeds.last! },
        ]
        guard player.available else { return map }
        map[.playPause] = { player.toggle() }
        map[.frameBack] = { player.step(-1) }
        map[.frameForward] = { player.step(1) }
        map[.back5] = { player.seek(player.now - 5, resume: player.playing) }
        map[.forward5] = { player.seek(player.now + 5, resume: player.playing) }
        if coaching && !report.stages.isEmpty {
            map[.nextStage] = { stepStage(1) }
            map[.previousStage] = { stepStage(-1) }
            map[.playThrough] = { playAll.toggle() }
        }
        return map
    }

    private func stepStage(_ offset: Int) {
        let stages = report.stages
        guard !stages.isEmpty else { return }
        let index: Int, t = player.now
        if let current = report.current(at:t), let i = stages.firstIndex(of:current) { index = i + offset }
        else { index = offset > 0 ? (stages.firstIndex { $0.start > t } ?? stages.count) : ((stages.lastIndex { $0.end < t } ?? -1)) }
        guard stages.indices.contains(index) else { return }
        selectStage(stages[index],play:offset > 0)
    }

    private func showAction(_ action: TacticalAction) {
        player.pause()
        showBoard = false
        routeComparison = true
        showArrows = false
        selected = RinkToken.hero
        player.seek(action.time)
    }

    private func selectStage(_ stage: ReviewStage, play: Bool) {
        if let action = stage.actions.first(where:{ !$0.video.isEmpty }) ?? stage.actions.first {
            showAction(action)
            return
        }
        if play && player.playing && report.current(at:player.now)?.id == stage.id { player.pause(); return }
        routeComparison = true
        showArrows = false
        selected = RinkToken.hero
        tool = .move
        notice = ""
        player.seek(stage.start,resume:play)
    }

    private func detectPlayers() async {
        guard !demo else { return }
        if let game, let saved = clip?.wrappedValue, saved.coveredPass != ShiftDetector.coveredVersion, store.busy == nil {
            // Our own player first: a longer track starts this scan again.
            analysisProgress = 0
            let updated = await store.followCovered(game.id,saved.id)
            if Task.isCancelled || (updated.map { $0.boxes != boxes } ?? false) { return }
        }
        if refresh == 0 && board.detected?.matches(start:start,end:end,color:color,boxes:boxes) == true {
            analysisProgress = nil
            return
        }
        let key = scan
        failure = ""
        analysisProgress = 0
        defer { if !Task.isCancelled { analysisProgress = nil } }
        do {
            let people = try await RinkPlayerDetector.detect(url:url,start:start,end:end,color:color,focus:boxes) { done in
                Task { @MainActor in
                    if key == scan, analysisProgress != nil { analysisProgress = done }
                }
            }
            try Task.checkCancellation()
            guard key == scan else { return }
            let tokens = RinkPlayerDetector.reusingIDs(people,from:board.detected?.tokens ?? [])
            board.detected = DetectedPlayers(start:start,end:end,color:color,focus:boxes,tokens:tokens)
            judgeScene()
            if tokens.isEmpty { failure = "没有持续识别到其他球员。可选“队友”或“对手”，在录像或白板上点选位置。" }
        } catch {
            if !Task.isCancelled { failure = "其他球员识别失败，可点刷新重试。"+error.localizedDescription }
        }
    }

    private func commit(_ action: (inout RinkBoard) -> Void) {
        var updated = board
        action(&updated)
        guard updated != board else { return }
        history = Array(history.suffix(39)) + [board]
        future = []
        board = updated
        notice = ""
    }

    private func undo() {
        guard let previous = history.popLast() else { return }
        future.append(board)
        var restored = previous
        restored.detected = board.detected
        restored.advice = board.advice
        restored.coverage = board.coverage
        restored.review = board.review
        board = restored
        selected = nil
    }

    private func redo() {
        guard let next = future.popLast() else { return }
        history.append(board)
        var restored = next
        restored.detected = board.detected
        restored.advice = board.advice
        restored.coverage = board.coverage
        restored.review = board.review
        board = restored
        selected = nil
    }

    private func changePlay(_ edit: (inout RinkPlay) -> Void) {
        guard editable else { return }
        commit { state in
            if simulation {
                if let i = state.plans.firstIndex(where: { $0.id == planID }) { edit(&state.plans[i].play) }
            } else { edit(&state.actual) }
        }
    }

    private func register(_ value: RinkRegistration) {
        commit { state in
            state.calibrations.removeAll { abs($0.time-value.time)<0.001 }
            state.calibrations.append(value)
        }
    }

    private func place(_ token: RinkToken,_ p: CGPoint) {
        let frame = RinkSample(time:t,point:p,knownNumber:token.role == .focus && !number.isEmpty)
        var token = token
        token.id = identity(token)
        changePlay { $0.put(token,sample:frame) }
        tool = .move
        selected = token.id
    }

    /// A person on the board can stand for several detector identities.
    private func identities(_ token: RinkToken) -> [UUID] {
        proposed || single != nil ? [token.id] : steady.ids(for:token.id)
    }
    /// The one being followed at this moment.
    private func identity(_ token: RinkToken) -> UUID {
        let ids = identities(token)
        guard ids.count > 1 else { return ids.first ?? token.id }
        func away(_ id: UUID) -> Double {
            recorded.tokens.first { $0.id == id }?.samples.map { abs($0.time-t) }.min() ?? .infinity
        }
        return ids.min { away($0) < away($1) } ?? token.id
    }

    private func hideSelected() {
        guard let token = selectedToken else { return }
        player.pause()
        let later = identities(token).filter { id in
            recorded.tokens.first { $0.id == id }?.samples.last.map { $0.time >= t } ?? true
        }
        changePlay { play in
            for id in later {
                var part = RinkToken(role:token.role)
                part.id = id
                play.put(part,sample:RinkSample(time:t,point:nil))
            }
        }
        selected = nil
    }

    private func draw(_ arrow: RinkArrow) {
        changePlay { $0.arrows.append(arrow) }
        routes = .all
        tool = .move
    }

    private func beginPlan(rename: Bool) {
        player.pause()
        editingName = rename
        newName = rename ? plan?.name ?? "" : (board.plans.isEmpty ? "我的选择" : "方案 \(board.plans.count+1)")
        naming = true
    }

    private func savePlan() {
        let text = newName.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if editingName {
            commit { state in
                if let i = state.plans.firstIndex(where:{ $0.id == planID }) { state.plans[i].name = text }
            }
        } else {
            let item = RinkPlan(name:text,time:t,play:live.snapshot(at:t),imageSpace:false)
            commit { $0.plans.append(item) }
            choosePlan(item)
        }
    }

    private func choosePlan(_ value: RinkPlan) {
        player.seek(value.time)
        planID = value.id
        if value.imageSpace == true {
            // Old plans were stored in normalized camera coordinates.
            commit { state in
                if let i = state.plans.firstIndex(where: { $0.id == value.id }) {
                    state.plans[i].play = timeline.project(value.play,frozenAt:value.time)
                    state.plans[i].imageSpace = false
                }
            }
        }
        showBoard = true
        selected = nil
        tool = .move
        notice = ""
    }

    private func restore() {
        if let plan { player.seek(plan.time) }
        planID = nil
        tool = .move
        selected = RinkToken.hero
        routes = .selected
        notice = ""
    }
}

private struct RinkQuestionView: View {
    let time: Double
    let initial: RinkQuestion
    var submit: (RinkQuestion) -> Void
    @Environment(\.dismiss) private var dismiss
    @RinkState private var q = RinkQuestion()

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text("在 \(rinkTime(time)) 做决定").font(.title2.bold())
            Text("仅参考决策时刻及之前的录像和站位。若有推演，方案将单独标明为假设。")
                .font(.callout).foregroundStyle(.secondary)
            Picker("球权",selection:$q.possession) {
                ForEach(RinkPossession.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Toggle("已在白板上标明关键防守人",isOn:$q.defendersKnown)
            TextField("攻防方向和分工，例如向右进攻，左翼负责接应",text:$q.roles)
            TextField("想问教练什么？",text:$q.question,axis:.vertical).lineLimit(2...4)
            Text("可先补充球权和方向，问答后让 AI 给出建议。在决策帧确定目标位置后，可同时查看建议箭头。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("预览提问") { submit(q) }.keyboardShortcut(.defaultAction)
            }
        }.padding(23).frame(width:490)
            .onAppear { q = initial }
    }
}
