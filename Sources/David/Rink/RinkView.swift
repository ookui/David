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
    @Binding var board: RinkBoard
    let askAI: (String, Double, TacticalContext?) -> Void
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var ai: AIService
    @RinkState private var timeline = IceTimeline()
    @RinkState private var rawFocus: RinkToken?
    @RinkState private var single: RinkPlay?
    @RinkState private var mapping = false
    @RinkState private var report = StageReport()
    @RinkState private var calculating = false
    @RinkState private var revision = 0
    @RinkState private var reviewCall: UUID?
    @RinkState private var responseMessage = ""
    @RinkState private var stopAt: Double?
    @RinkState private var routeComparison = true
    /// Staged review plays one stage at a time unless the whole clip is wanted.
    @RinkState private var playAll = false
    /// In the staged review the board editing tools are hidden until asked for.
    @RinkState private var editingLineup = false
    private var iceMap: IceMap { timeline.map(at:t) }
    private var live: RinkPlay { single ?? recorded }
    private var stage: ReviewStage? {
        guard coaching, draft == nil, plan == nil, routeComparison, single == nil,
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
        guard draft == nil, plan == nil, showArrows else { return nil }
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
        work.tokens.filter { $0.role != .puck && $0.role != .referee && $0.position(at:t,proposed:proposed) != nil }.count
    }

    @StateObject private var player = ReviewPlayback()
    @RinkState private var recorded = RinkPlay()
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
    private var t: Double { min(end, max(start, player.position)) }
    private var proposed: Bool { if let plan { return t + 0.001 >= plan.time }; return false }
    private var work: RinkPlay { proposed ? (plan?.play ?? live) : live }
    private var editable: Bool { !simulation || proposed }
    private var videoVisible: Bool { !simulation || videoOnLeft || plan == nil }
    private var registered: RinkRegistration? { board.registration(at:t) }
    private var selectedToken: RinkToken? { work.tokens.first { $0.id == selected } }
    private var media: ReviewMedia { ReviewMedia(url:url,start:start,end:end) }
    private var moments: [Double] {
        let manual = (board.imageEdits?.times ?? []) + board.actual.times
        let times = manual + (plan?.play.times ?? []) + board.calibrations.map(\.time) + suggestions.map(\.time)
        let sightings = boxes.filter { $0.numberSeen }.map(\.time)
        let marks = times + sightings + [plan?.time, decision].compactMap { $0 }
        return Array(Set(marks.filter { $0 >= start && $0 <= end })).sorted()
    }

    var body: some View {
        HStack(spacing: 0) {
            controlColumn.frame(width: 272)
            Divider()
            // Video above, board below: both get the full width of the page.
            VStack(spacing: 8) {
                if videoVisible { videoPanel }
                else { boardPanel(comparison:true) }
                boardPanel(comparison:false)
                transport.disabled(draft != nil)
            }
            .padding(12)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .onAppear { open() }
        .onChange(of:media) { _,_ in open() }
        .task(id:scan) { await detectPlayers() }
        .task(id:scan) { await detectIce() }
        .task(id:revision) { await prepareStages() }
        .task(id:reviewCall) { await requestReview() }
        .onChange(of:player.position) { _,value in
            if let limit = stopAt, value >= limit-0.00001 {
                stopAt = nil
                // Adjacent stages can share a sample. Stop on the last instant of this stage.
                player.seek(max(start, limit - 0.001))
            }
        }
        .onChange(of:player.playing) { _,active in
            if !active { stopAt = nil }
            else if coaching && !playAll && stopAt == nil && draft == nil {
                // Play the stage under the playhead, or the next one, and stop at its end.
                if let current = report.current(at:t), t < current.end - 0.05 { stopAt = current.end }
                else if let next = report.stages.first(where: { $0.start > t - 0.01 }) { stopAt = next.end }
            }
        }
        .onChange(of:playAll) { _,all in if all { stopAt = nil } }
        .onChange(of:boxes) { _,_ in updateProjection() }
        .onChange(of:marker) { _,value in player.setMarker(value) }
        .onChange(of:registered?.id) { _,_ in refreshSingleFrame() }
        .onChange(of:color) { _,_ in updateProjection() }
        .onChange(of:store.requestedAdvice) { _,id in
            if let id, let item = suggestions.first(where:{ $0.id == id }) { reveal(item) }
        }
        .onChange(of:board) { _,_ in updateProjection() }
        .onChange(of:simulation) { _,_ in open() }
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
            RinkQuestionView(time:plan?.time ?? t) { q in
                let time = plan?.time ?? t
                let position = live.tokens.first { $0.role == .focus }?
                    .position(at:time,proposed:false,causal:true)?.point
                let coordinate = position.map {
                    let map = timeline.map(at:time)
                    return TacticalContext(space:demo || map.registration != nil ? .rink : .estimated,
                                           origin:$0,registrationID:map.registration?.id,
                                           projection:demo || map.registration != nil ? nil : map)
                }
                pendingQuestion = (q.prompt(play:live,plan:plan,number:number,time:time),time,coordinate)
                asking = false
            }
        }
    }

    private var attack: AttackDirection {
        let saved = board.review?.direction ?? .unknown
        return saved == .unknown ? defaultAttack : saved
    }

    private func setAttack(_ direction: AttackDirection) {
        player.pause()
        var value = board.review ?? ReviewSettings()
        value.direction = direction
        value.response = nil
        board.review = value
        onAttack(direction)
    }

    private var modeNote: String {
        if simulation { return "暂停在做决定的时刻，新建推演，再摆出另一种选择。" }
        if coaching { return "按转向和轨迹中断分段。逐段播放，对照实际滑行和建议路线。" }
        return "录像和白板同步。可修正阵营，或暂停后向 AI 提问。"
    }

    /// Second column: everything that controls the page, from top to bottom
    /// in the order it is used. The video and board get the whole third column.
    private var controlColumn: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                VStack(alignment:.leading,spacing:4) {
                    Text(store.section.rawValue).font(.title3.bold())
                    Text(modeNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                if let progress = analysisProgress {
                    HStack { ProgressView(value:progress); Text("识别球员 \(Int(progress * 100))%").monospacedDigit() }
                        .font(.caption).foregroundStyle(.secondary)
                } else if mapping {
                    HStack { ProgressView().controlSize(.small); Text("识别冰面") }.font(.caption).foregroundStyle(.secondary)
                }
                if draft != nil {
                    group("校准冰面") { calibrationControls }
                } else {
                    group("我方进攻方向") {
                        Picker("我方进攻方向",selection:Binding(get:{ attack },set:{ setAttack($0) })) {
                            ForEach(AttackDirection.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                        Text(attack == .unknown ? "请先确认：白板哪一端是本方球门。方向错了，攻防建议会全部反过来。"
                             : "白板\(attack == .right ? "左" : "右")端是本方球门，\(attack == .right ? "右" : "左")端是对方球门。本段录像的其他片段共用这个设定，换节后请重新确认。")
                            .font(.caption).foregroundStyle(attack == .unknown ? Color.orange : Color.secondary)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    if simulation { group("推演方案") { planControls } }
                    if coaching { stagePanel }
                    if !coaching {
                        Button { askQuestion() } label: {
                            Label("战术提问",systemImage:"bubble.left.and.bubble.right").frame(maxWidth:.infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(analysisProgress != nil && board.detected == nil)
                    }
                    if coaching {
                        DisclosureGroup("修正站位",isExpanded:$editingLineup) { tools.padding(.top,6) }.font(.headline)
                    } else {
                        group("白板编辑") { tools }
                    }
                    adviceControls
                    DisclosureGroup("冰面与显示") { displayControls.padding(.top,6) }.font(.headline)
                }
                hint
            }
            .padding(14)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .sheet(isPresented:$showingNotes) { notesSheet }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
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

    @ViewBuilder private var adviceControls: some View {
        let notes = store.clip?.notes ?? []
        if !suggestions.isEmpty || !notes.isEmpty {
            group("AI 记录") {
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
                Button("问答记录 · \(notes.count)") { showingNotes = true }.disabled(notes.isEmpty)
                if coaching { Button("战术提问…") { askQuestion() } }
            }
        }
    }

    @ViewBuilder private var displayControls: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(iceMap.title + (failure.isEmpty ? " · \(count) 人" : " · 识别未完成")).font(.caption).foregroundStyle(.secondary)
            Button("校准冰面（点四个冰面标记）") {
                player.pause()
                draft = RinkDraft(time:t)
                region = .full
                tool = .move
                selected = nil
                notice = ""
            }.disabled(simulation || !player.available)
            .help("录像有斜角，自动估算会有偏差。在录像和白板上各点同样的四个标记（如圈点、蓝线与板墙交点），位置就按透视准确还原。")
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
            Picker("视角",selection:$region) {
                ForEach(RinkRegion.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            Picker("路线",selection:$routes) {
                ForEach(RinkRoutes.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            if coaching { Toggle("显示建议路线",isOn:$routeComparison) }
        }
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
                    ForEach(store.clip?.notes ?? []) { note in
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

    private var tools: some View {
        HStack(spacing:5) {
            ForEach(RinkTool.allCases,id:\.self) { action in
                Button {
                    player.pause()
                    tool = action
                    notice = ""
                } label: {
                    HStack(spacing:4) {
                        Image(systemName:action.icon).foregroundStyle(action.role?.tint ?? Color.primary)
                        Text(action.rawValue)
                    }
                    .padding(.horizontal,6).padding(.vertical,5)
                    .background(tool == action ? Color.accentColor.opacity(0.18) : Color.clear,in:RoundedRectangle(cornerRadius:6))
                }
                .buttonStyle(.plain)
                .disabled(!editable && action != .move)
            }
            Spacer(minLength:2)
            if let token = selectedToken, token.role != .focus, token.role != .puck {
                Menu(token.role.rawValue) {
                    ForEach([RinkRole.teammate,.opponent,.unknown,.referee],id:\.self) { role in
                        Button("标为"+role.rawValue) {
                            player.pause()
                            changePlay { play in
                                if let i = play.tokens.firstIndex(where:{ $0.id == token.id }) {
                                    play.tokens[i].role = role
                                } else {
                                    var edit = token
                                    edit.role = role
                                    edit.samples = []
                                    play.tokens.append(edit)
                                }
                            }
                        }
                    }
                }.fixedSize().disabled(!editable)
            }
            Button { hideSelected() } label: { Image(systemName:"eye.slash") }
                .disabled(!editable || selectedToken?.position(at:t,proposed:proposed) == nil)
                .help("从当前帧起隐藏选中的棋子，直至下次定位")
            Button { undo() } label: { Image(systemName:"arrow.uturn.backward") }
                .disabled(history.isEmpty).help("撤销白板编辑")
            Button { redo() } label: { Image(systemName:"arrow.uturn.forward") }
                .disabled(future.isEmpty).help("重做白板编辑")
            if let arrow = work.arrows.last(where: { $0.time <= t }) {
                Button("移除路线") { changePlay { $0.arrows.removeAll { $0.id == arrow.id } } }
                    .disabled(!editable)
            }
        }.font(.system(size:12)).lineLimit(1)
    }


    private func boardPanel(comparison: Bool) -> some View {
        let play = comparison ? live : work
        let liveTitle = number.isEmpty ? "同步站位" : "#"+number+" · 同步站位"
        let rightTitle = draft != nil ? "标记对应冰面点" : (proposed ? plan?.name ?? "推演" : liveTitle)
        return VStack(spacing:0) {
            HStack {
                Text(comparison ? liveTitle : rightTitle)
                    .font(.headline).lineLimit(1)
                Spacer()
                if comparison {
                    Button("看录像") { videoOnLeft = true }.buttonStyle(.link)
                } else if proposed {
                    Button("回到决策点") { if let plan { player.seek(plan.time) } }.buttonStyle(.link)
                } else if draft == nil {
                    Text((demo ? "演示" : (lostFocus != nil ? "暂时遮挡 · 虚线为上次位置" : iceMap.title)) + (failure.isEmpty ? " · \(count) 人" : " · 识别未完成"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal,12).frame(height:34)
            IceSurface(play:play,time:t,number:number,proposed:!comparison && proposed,
                       region:region,routes:routes,tool:tool,selected:selected,calibration:draft?.ice,
                       editable:editable && !comparison,onPause:{player.pause()},
                       onSelect:{ id in
                            selected = id
                            if id != nil && routes == .hidden { routes = .selected }
                       },
                       onPlace:place,onDraw:draw,onRegister:{ p in
                            if draft?.needsVideo == false { draft?.ice.append(p) }
                       },advice:currentAdvice?.onIce(iceMap),lastKnown:lostFocus,stage:stage)
                .padding(.horizontal,5)
                .overlay(alignment:.bottom) {
                    if !comparison, attack != .unknown, region == .full {
                        HStack {
                            Text(attack == .right ? "◀ 本方球门" : "◀ 对方球门")
                            Spacer()
                            Text("我方进攻 " + (attack == .right ? "→" : "←")).fontWeight(.semibold)
                            Spacer()
                            Text(attack == .right ? "对方球门 ▶" : "本方球门 ▶")
                        }
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal,18).padding(.bottom,2)
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment:stage.map(StageCard.corner) ?? .topTrailing) {
                    if coaching, !comparison, let stage {
                        StageCard(stage:stage,verdict:report.decision(stage),
                                  state:report.settings.effective()[stage.id] ?? .unknown)
                            .padding(10)
                    }
                }
            HStack(spacing:9) {
                if coaching {
                    Capsule().fill(StageDrawing.actualColor).frame(width:20,height:3)
                    Text("实际")
                    HStack(spacing:3) {
                        ForEach(0..<3,id:\.self) { _ in Capsule().fill(StageDrawing.suggestedColor).frame(width:6,height:3) }
                    }
                    Text("建议")
                    Spacer(minLength:0)
                }
                ForEach(RinkRole.allCases.filter { !coaching || ($0 != .puck && $0 != .focus) },id:\.self) { role in
                    HStack(spacing:4) {
                        Circle().fill(role.tint).frame(width:7,height:7)
                        Text(role == .focus && !number.isEmpty ? "#"+number : role.rawValue)
                    }
                }
                Spacer()
                if !comparison && proposed { Text("推演 · 自动保存").foregroundStyle(.teal) }
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal,12).frame(height:31)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color.secondary.opacity(0.075),in:RoundedRectangle(cornerRadius:12))
    }

    private var videoPanel: some View {
        VStack(spacing:0) {
            HStack {
                Text(draft != nil ? "标记录像中的冰面点" : "比赛录像").font(.headline)
                Spacer()
                if plan != nil { Button("看实际站位") { videoOnLeft = false }.buttonStyle(.link) }
                else { Text(rinkTime(t)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }.padding(.horizontal,12).frame(height:34)
            GeometryReader { proxy in
                let rect = AVMakeRect(aspectRatio:player.dimensions,insideRect:CGRect(origin:.zero,size:proxy.size))
                ZStack(alignment:.topLeading) {
                    Color.black
                    ReviewMovieLayer(player:player.player).allowsHitTesting(false)
                    if let stage, !demo {
                        StageVideoOverlay(stage:stage,time:t,map:iceMap)
                            .frame(width:rect.width,height:rect.height)
                            .position(x:rect.midX,y:rect.midY)
                            .allowsHitTesting(false)
                    }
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
                        guard let ice = iceMap.project(point), RinkBoard.onSurface(ice) else {
                            notice = "校准冰面后可在录像上点冰刀位置，也可以直接在白板上摆放。"
                            return
                        }
                        place(RinkToken(role:role),ice)
                    } else { player.toggle() }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius:8))
            .padding([.horizontal,.bottom],7)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color.secondary.opacity(0.075),in:RoundedRectangle(cornerRadius:12))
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
        if !editable { return "还未到推演起点。请在时间线上前进到决策时刻，再移动棋子。" }
        if tool.role != nil { return !simulation ? "点录像中球员的冰刀或冰球位置，也可直接在白板上摆放。球权不明时请隐藏冰球。" : "点击白板摆放棋子。录像中看不清球时，请留空或选中冰球后点隐藏。" }
        if tool == .pass || tool == .skate { return "在白板上按住鼠标拖出路线。传球用虚线，滑行用实线。路线记录在当前时间点。" }
        if let selectedToken, selectedToken.position(at:t,proposed:proposed) == nil {
            return "选中的" + selectedToken.role.label + "在这一帧没有定位。若看得到，请点击白板更新这个棋子的位置。"
        }
        if proposed { return "右侧为独立推演。向前移动时间，再拖动棋子设置下一站位。选择“恢复实况”可退出推演，原方案保留。" }
        if let progress = analysisProgress, progress < 1 {
            return "正在本机识别队友和对手。完成后再核对阵营、创建推演或提问，白板将随录像同步移动。"
        }
        if analysisProgress == nil && count == 0 {
            return "当前帧没有可靠站位。可前后移帧，或点录像中的冰刀补充站位。"
        }
        if !demo, iceMap.zone == .unknown, registered == nil, !mapping {
            return "未辨明冰面区域。可在上方指定左区、中区或右区，也可用四个冰面标记校准。"
        }
        return "球员随录像移动。点灰色球员可确认阵营，点“分段复盘”对比滑行路线。"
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
            HStack(spacing:10) {
                Text(rinkTime(t)).monospacedDigit().font(.callout)
                Slider(value:Binding(get:{t},set:{stopAt = nil; player.seek($0)}),in:start...max(start+0.001,end))
                    .accessibilityLabel("录像与白板同步进度")
                Text(rinkTime(end)).monospacedDigit().font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing:10) {
                Button { player.seek(start) } label: { Image(systemName:"backward.end.fill") }.help("回到片段起点")
                Button { player.step(-1) } label: { Image(systemName:"backward.frame.fill") }.help("上一帧")
                Button { player.toggle() } label: { Image(systemName:player.playing ? "pause.fill":"play.fill").frame(width:21) }
                    .buttonStyle(.borderedProminent).disabled(!player.available).help(player.playing ? "暂停" : "播放")
                Button { player.step(1) } label: { Image(systemName:"forward.frame.fill") }.help("下一帧")
                Toggle(isOn:$player.repeats) { Image(systemName:"repeat") }.toggleStyle(.button).help("循环播放片段")
                Picker("速度",selection:$player.speed) {
                    ForEach([0.125,0.25,0.5,1.0],id:\.self) { rate in Text(String(format:"%g×",rate)).tag(rate) }
                }.labelsHidden().frame(width:84)
                Spacer()
                Button("上一标记") { if let m = moments.last(where: { $0 < t - 0.002 }) { player.seek(m) } }
                    .disabled(!moments.contains(where: { $0 < t - 0.002 }))
                Button("下一标记") { if let m = moments.first(where: { $0 > t + 0.002 }) { player.seek(m) } }
                    .disabled(!moments.contains(where: { $0 > t + 0.002 }))
            }
        }
    }

    private func open() {
        let item = suggestions.first { $0.id == store.requestedAdvice }
        let preferred = decision ?? boxes.first(where: { $0.numberSeen })?.time ?? start
        let initial = item?.time ?? store.seek ?? preferred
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
        stopAt = nil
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
        videoOnLeft = true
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
        let play = board.onIce(boxes:boxes,start:start,end:end,color:color,timeline:projection,demo:demo)
        recorded = play
        rawFocus = board.synchronizedPlay(boxes:boxes,start:start,end:end,color:color,imageSpace:true)
            .tokens.first { $0.role == .focus }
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
            let samples = try await IceZoneDetector.detect(url:url,start:start,end:end)
            try Task.checkCancellation()
            guard key == scan else { return }
            board.coverage = IceCoverage(start:start,end:end,samples:samples)
        } catch {
            if !Task.isCancelled { notice = "未能自动定位冰面。可在上方指定本段区域。" }
        }
    }

    private func prepareStages() async {
        guard coaching else { return }
        var saved = board.review
        if (saved?.direction ?? .unknown) == .unknown, defaultAttack != .unknown {
            var value = saved ?? ReviewSettings()
            value.direction = defaultAttack
            saved = value
        }
        let scene = recorded, projection = timeline, prefs = saved
        let first = start, last = end, tag = number, isDemo = demo
        let result = await Task.detached(priority:.userInitiated) {
            StageReport.prepare(play:scene,start:first,end:last,number:tag,
                                timeline:projection,settings:prefs,demo:isDemo)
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
        defer { if reviewCall == request { reviewCall = nil } }
        do {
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

    private func stepStage(_ offset: Int) {
        let stages = report.stages
        guard !stages.isEmpty else { return }
        let index: Int
        if let current = report.current(at:t), let i = stages.firstIndex(of:current) { index = i + offset }
        else { index = offset > 0 ? (stages.firstIndex { $0.start > t } ?? stages.count) : ((stages.lastIndex { $0.end < t } ?? -1)) }
        guard stages.indices.contains(index) else { return }
        selectStage(stages[index],play:offset > 0)
    }

    private func selectStage(_ stage: ReviewStage, play: Bool) {
        if play && player.playing { player.pause(); stopAt = nil; return }
        routeComparison = true
        showArrows = false
        selected = RinkToken.hero
        tool = .move
        notice = ""
        stopAt = play && !playAll ? stage.end : nil
        player.seek(stage.start,resume:play)
    }

    @ViewBuilder private var stagePanel: some View {
        if (calculating || mapping || analysisProgress != nil) && report.stages.isEmpty {
            HStack {
                ProgressView().controlSize(.small)
                Text("正在按滑行方向和轨迹中断划分阶段…")
                Spacer()
            }.font(.callout).padding(9)
        } else {
            StagePanel(report:report,time:t,number:number,
                       busy:reviewCall != nil, preparing:calculating || analysisProgress != nil || mapping,
                       message:reviewCall != nil ? "正在对比各段站位和滑行路线…" : responseMessage,
                       replaying:player.playing,
                       playAll:$playAll,
                       onChange:{ prefs in
                           player.pause()
                           board.review = prefs
                       },
                       onSelect:selectStage,
                       onStep:stepStage,
                       onReview:{ player.pause(); responseMessage = ""; reviewCall = UUID() },
                       onCancel:{ reviewCall = nil; responseMessage = "" })
        }
    }

    private func detectPlayers() async {
        guard !demo else { return }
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
        changePlay { $0.put(token,sample:frame) }
        tool = .move
        selected = token.id
    }

    private func hideSelected() {
        guard let token = selectedToken else { return }
        player.pause()
        changePlay { $0.put(token,sample:RinkSample(time:t,point:nil)) }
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
        videoOnLeft = false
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
    }
}
