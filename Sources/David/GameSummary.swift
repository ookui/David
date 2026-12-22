import SwiftUI

/// The game in one page: what to show the child, then his shifts in numbers.
struct GameSummary: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    @UIState private var stats: [UUID: ShiftStats] = [:]
    @UIState private var working: (clip: Int, total: Int, part: Double)?
    @UIState private var problem = ""
    @UIState private var chosen: UUID?

    private var clips: [Highlight] { game.timeline.filter { $0.status != .excluded } }
    private var play: [Highlight] { clips.filter(\.isPlay) }
    private func ready(_ c: Highlight) -> Bool {
        c.board.coverage?.covers(c.start,c.end) == true &&
            c.board.detected?.matches(start:c.start,end:c.end,color:game.color,boxes:c.boxes) == true
    }
    private struct Work: Equatable {
        let id: UUID, start: Double, end: Double, boxes: Int, ready: Bool
        let direction: AttackDirection
        let calibrations: Int
    }
    private var work: [Work] {
        clips.map { Work(id:$0.id,start:$0.start,end:$0.end,boxes:$0.boxes.count,ready:ready($0),
                         direction:$0.board.review?.direction ?? .unknown,calibrations:$0.board.calibrations.count) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                KidReelCard(game:game)
                if game.kind != .practice && !game.demo { shifts }
            }.padding(22).frame(maxWidth:1180)
            .frame(maxWidth:.infinity)
        }
        .task(id:clips.map(\.id)) { await measure() }
        .task(id:work) { await read() }
    }

    private var shown: [ShiftStats] {
        if let chosen, let one = stats[chosen] { return [one] }
        return play.compactMap { stats[$0.id] }
    }

    private var shifts: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(alignment:.firstTextBaseline) {
                Text("上场数据").font(.title2.bold())
                Spacer()
                if let working {
                    ProgressView(value:working.part).frame(width:120)
                    Text("正在定位第 \(working.clip) / \(working.total) 段").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            let all = play.compactMap { stats[$0.id] }
            let total = play.reduce(0) { $0 + $1.length }, located = all.reduce(0) { $0 + $1.located }
            HStack(spacing:12) {
                tile("上场片段","\(play.count) 次")
                tile("平均每次",play.isEmpty ? "–" : duration(total/Double(play.count)))
                tile("合计",duration(total))
                tile("有可靠位置",total > 0 && !all.isEmpty ? "\(Int((located/all.reduce(0) { $0+$1.length }*100).rounded()))%" : "–")
            }
            HStack(alignment:.top,spacing:18) {
                VStack(alignment:.leading,spacing:8) {
                    zoneBar(shown).frame(height:26)
                    HeatRink(cells:sum(shown)).frame(height:250)
                    Text(shown.contains { $0.attack == .unknown } ? "有片段还不知道进攻方向，热区按画面左右显示。" : "已统一成向右进攻。颜色越深，停留越久。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity)
                VStack(alignment:.leading,spacing:4) {
                    row(nil)
                    ForEach(Array(clips.enumerated()),id:\.element.id) { i,c in row((i,c)) }
                }.frame(width:440)
            }
            Text("时长按片段起止计算。三区和热区只统计能确定位置的时间，镜头没拍到他的部分不计入；停表等争球的时间也算在内。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18).background(.background,in:RoundedRectangle(cornerRadius:14))
    }

    private func tile(_ title: String, _ value: String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(value).font(.title.bold()).monospacedDigit()
            Text(title).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(12)
            .background(Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
    }

    @ViewBuilder private func row(_ item: (Int,Highlight)?) -> some View {
        if let (i,c) = item {
            let s = stats[c.id]
            HStack(spacing:8) {
                Text("\(i+1)").font(.callout.bold()).frame(width:18)
                Text(clock(c.start)).monospacedDigit().frame(width:54,alignment:.leading)
                Text(duration(c.length)).monospacedDigit().frame(width:54,alignment:.leading)
                if !c.isPlay {
                    Text("非比赛画面，不统计").font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength:0)
                    Button("算作比赛") { store.edit(game.id,c.id) { $0.scene = .play } }.buttonStyle(.link)
                } else {
                    zoneBar(s.map { [$0] } ?? [],labels:false).frame(height:14)
                    Button { flip(c,s) } label: {
                        Text(s?.attack == .left ? "←" : s?.attack == .right ? "→" : "?").frame(width:16)
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                        .help(s?.inferred == true ? "进攻方向按守门员位置判断。点按可更正。" : "进攻方向。点按可更正。")
                    Button { store.choose(game,clip:c); store.section = .coach } label: { Image(systemName:"play.circle") }
                        .buttonStyle(.plain).help("打开这一段的战术复盘")
                }
            }
            .padding(.horizontal,8).frame(height:30)
            .background(chosen == c.id ? Color.accentColor.opacity(0.13) : .clear,in:RoundedRectangle(cornerRadius:7))
            .contentShape(Rectangle())
            .onTapGesture { if c.isPlay { chosen = chosen == c.id ? nil : c.id } }
        } else {
            HStack(spacing:8) {
                Text("").frame(width:18)
                Text("开始").frame(width:54,alignment:.leading)
                Text("时长").frame(width:54,alignment:.leading)
                Text("守区 / 中区 / 攻区")
                Spacer()
                if chosen != nil { Button("看全场") { chosen = nil }.buttonStyle(.link) }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,8)
        }
    }

    private func flip(_ c: Highlight, _ s: ShiftStats?) {
        store.edit(game.id,c.id) { clip in
            var review = clip.board.review ?? ReviewSettings()
            review.direction = s?.attack == .right ? .left : .right
            review.response = nil
            review.film = nil
            clip.board.review = review
        }
    }

    private func zoneBar(_ list: [ShiftStats], labels: Bool = true) -> some View {
        let z = list.reduce([0.0,0,0]) { a,s in zip(a,s.zones).map(+) }, total = z.reduce(0,+)
        let known = !list.contains { $0.attack == .unknown }
        let names = known ? ["守区","中区","攻区"] : ["左区","中区","右区"]
        let colors = [PlayPalette.teammate.opacity(0.75),Color.secondary.opacity(0.4),PlayPalette.focusDeep]
        return GeometryReader { geo in
            if total > 0 {
                HStack(spacing:1) {
                    ForEach(0..<3,id:\.self) { k in
                        let w = geo.size.width*z[k]/total
                        Rectangle().fill(colors[k]).frame(width:max(0,w-1))
                            .overlay {
                                if labels, w > 58 {
                                    Text("\(names[k]) \(Int((z[k]/total*100).rounded()))%").font(.caption.bold()).foregroundStyle(k == 1 ? Color.primary : .white)
                                }
                            }
                    }
                }.clipShape(RoundedRectangle(cornerRadius:labels ? 6 : 3))
            } else {
                RoundedRectangle(cornerRadius:labels ? 6 : 3).fill(Color.secondary.opacity(0.12))
            }
        }
    }

    private func sum(_ list: [ShiftStats]) -> [Double] {
        list.reduce([Double](repeating:0,count:ShiftStats.columns*ShiftStats.rows)) { a,s in zip(a,s.heat).map(+) }
    }
    private func duration(_ s: Double) -> String { String(format:"%d:%02d",Int(s.rounded())/60,Int(s.rounded())%60) }

    /// Locate the ice and the other skaters in clips not opened yet.
    private func measure() async {
        guard game.kind != .practice, !game.demo else { return }
        problem = ""
        let list = clips.filter { !ready($0) }
        defer { working = nil }
        for (i,old) in list.enumerated() {
            guard let movie = game.playbackSource(old), movie.available, !Task.isCancelled else { continue }
            working = (i+1,list.count,0)
            let clip = await store.followCovered(game.id,old.id) ?? old
            let step: @Sendable (Double) -> Void = { v in
                Task { @MainActor in if working != nil { working?.part = v } }
            }
            do {
                let live = store.archive.matches.first { $0.id == game.id } ?? game
                if clip.board.coverage?.covers(clip.start,clip.end) != true {
                    let found = try await IceZoneDetector.survey(url:movie.url,start:clip.start,end:clip.end,
                                                                 known:live.knownRig(clip.sourceID)) { step($0*0.25) }
                    try Task.checkCancellation()
                    store.edit(game.id,clip.id) {
                        $0.board.coverage = IceCoverage(start:clip.start,end:clip.end,samples:found.samples,rig:found.rig,shape:found.shape)
                    }
                }
                if clip.board.detected?.matches(start:clip.start,end:clip.end,color:game.color,boxes:clip.boxes) != true {
                    let people = try await RinkPlayerDetector.detect(url:movie.url,start:clip.start,end:clip.end,color:game.color,
                                                                     focus:clip.boxes) { step(0.25+$0*0.75) }
                    try Task.checkCancellation()
                    store.edit(game.id,clip.id) {
                        guard $0.boxes == clip.boxes else { return }
                        $0.board.detected = DetectedPlayers(start:clip.start,end:clip.end,color:game.color,focus:clip.boxes,
                            tokens:RinkPlayerDetector.reusingIDs(people,from:$0.board.detected?.tokens ?? []))
                    }
                }
            } catch {
                if Task.isCancelled { return }
                problem = "有片段未能定位：" + error.localizedDescription
            }
        }
        if !list.isEmpty { store.save() }
    }

    private func read() async {
        guard game.kind != .practice, !game.demo else { return }
        let list = clips.filter(ready), color = game.color
        let sides = Dictionary(uniqueKeysWithValues:game.movies.map { ($0.id,$0.attack ?? .unknown) })
        let result = await Task.detached(priority:.userInitiated) {
            list.map { clip -> (UUID,ShiftStats,ClipScene?) in
                let side = sides[clip.sourceID] ?? .unknown
                let reading = ClipReading(clip:clip,color:color,defaultAttack:side,demo:false)
                return (clip.id,reading.stats(clip,defaultAttack:side,demo:false),reading.scene(clip))
            }
        }.value
        guard !Task.isCancelled else { return }
        stats = Dictionary(uniqueKeysWithValues:result.map { ($0.0,$0.1) })
        for (id,_,scene) in result {
            if let scene, game.clips.first(where: { $0.id == id })?.autoScene != scene { store.edit(game.id,id) { $0.autoScene = scene } }
        }
    }
}

struct HeatRink: View {
    let cells: [Double]
    var body: some View {
        Canvas { context,size in
            let layout = IceLayout(size,.full)
            context.drawLayer { layer in layout.paint(&layer) }
            let peak = cells.sorted().suffix(6).first ?? 0
            guard peak > 0 else { return }
            var heat = context
            heat.clip(to:layout.contour)
            let w = layout.width/CGFloat(ShiftStats.columns), h = layout.height/CGFloat(ShiftStats.rows)
            heat.drawLayer { layer in
                layer.addFilter(.blur(radius:w*0.55))
                for r in 0..<ShiftStats.rows { for c in 0..<ShiftStats.columns {
                    let v = min(1,cells[r*ShiftStats.columns+c]/peak)
                    guard v > 0.02 else { continue }
                    let p = layout.rinkPoint(CGPoint(x:(Double(c)+0.5)/Double(ShiftStats.columns),y:(Double(r)+0.5)/Double(ShiftStats.rows)))
                    layer.fill(Path(ellipseIn:CGRect(x:p.x-w*0.8,y:p.y-h*0.8,width:w*1.6,height:h*1.6)),
                               with:.color(Color(red:0.95,green:0.62-0.42*v,blue:0.05).opacity(0.18+0.62*v)))
                } }
            }
        }
        .accessibilityLabel("孩子在冰面上的停留热区")
    }
}
