import SwiftUI

/// One picture to talk about with the child: what he did, his own words
/// first, then one short piece of advice.
struct KidItem: Identifiable, Equatable {
    let clipID: UUID
    let time: Double
    let good: Bool
    var momentID: UUID?
    var title: String
    var question: String
    var advice: String
    var answer = ""
    var score = 0
    var id: String { "\(clipID)-\(Int(time*100))-\(good)" }
}

extension Match {
    /// Only judged moments qualify. A picture nobody has judged is never
    /// presented to the child as good or bad.
    func kidItems(good: Bool) -> [KidItem] {
        var result: [KidItem] = []
        for clip in timeline where clip.status != .excluded && clip.isPlay {
            for m in clip.moments {
                var verdict = m.outcome.map { $0 == .done }
                var advice = [m.conclusion, m.coachReply].first { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty } ?? ""
                if let a = m.assessment {
                    let clear = a.items.filter { $0.rating != .unclear }
                    if verdict == nil, !clear.isEmpty {
                        if clear.contains(where: { $0.rating == .work }) { verdict = false }
                        else if clear.contains(where: { $0.rating == .good }) { verdict = true }
                    }
                    if advice.isEmpty {
                        advice = good ? (clear.first { $0.rating == .good }?.comment ?? a.summary) : (a.weakest?.cue ?? a.priority)
                    }
                }
                guard verdict == good else { continue }
                var score = m.outcome == nil ? 0 : 4
                if goal.topic != .none, goal.topic == m.topic { score += 4 }
                if !m.conclusion.isEmpty { score += 2 }
                if !advice.isEmpty { score += 1 }
                result.append(KidItem(clipID:clip.id,time:m.time,good:good,momentID:m.id,
                                      title:m.topic == .none ? "这一刻" : m.topic.rawValue,
                                      question:good ? "这一次你做得很好。你当时看到了什么？" : m.topic.question,
                                      advice:advice,answer:m.childChoice,score:score))
            }
            // An AI route is a suggestion for this moment, so it can only
            // serve as something to try, never as praise.
            if !good, let film = clip.board.review?.film {
                for action in film.phases.flatMap(\.actions) where !action.cue.isEmpty {
                    guard !result.contains(where: { $0.clipID == clip.id && abs($0.time-action.time) < 1 }) else { continue }
                    result.append(KidItem(clipID:clip.id,time:action.time,good:false,momentID:nil,title:action.label,
                                          question:"停在这里。如果再来一次，你会往哪里滑？",advice:action.cue,score:-1))
                }
            }
        }
        return result.sorted { ($0.score, $1.time) > ($1.score, $0.time) }
    }
}

/// The three cards on the summary page.
struct KidReelCard: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    @UIState private var skip = 0
    @UIState private var fixSkip = 0
    @UIState private var showing = false

    private var picks: [KidItem] {
        let good = game.kidItems(good:true), fix = game.kidItems(good:false)
        func rotated(_ list: [KidItem], _ n: Int, _ count: Int) -> [KidItem] {
            guard !list.isEmpty else { return [] }
            return (0..<min(count,list.count)).map { list[($0+n) % list.count] }
        }
        return rotated(good,skip,2) + rotated(fix,fixSkip,1)
    }

    var body: some View {
        let items = picks
        let goods = items.filter(\.good), fixes = items.filter { !$0.good }
        VStack(alignment:.leading,spacing:12) {
            HStack(alignment:.firstTextBaseline) {
                VStack(alignment:.leading,spacing:3) {
                    Text("给孩子看").font(.title2.bold())
                    Text("两个做得好的，一个可以更好的，约 3 分钟。每段先停下来听他说，再看建议。").foregroundStyle(.secondary)
                }
                Spacer()
                Button { showing = true } label: { Label("开始放映",systemImage:"play.fill") }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(items.isEmpty)
            }
            HStack(alignment:.top,spacing:12) {
                ForEach(0..<2,id:\.self) { i in slot(goods.indices.contains(i) ? goods[i] : nil,good:true) }
                slot(fixes.first,good:false)
            }
            HStack {
                if game.kidItems(good:true).count > 2 { Button("换两个做得好的") { skip += 2 } }
                if game.kidItems(good:false).count > 1 { Button("换一个要改的") { fixSkip += 1 } }
            }
        }
        .padding(18).background(.background,in:RoundedRectangle(cornerRadius:14))
        .sheet(isPresented:$showing) { KidShow(game:game,items:items) }
    }

    @ViewBuilder private func slot(_ item: KidItem?, good: Bool) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Label(good ? "做得好" : "可以更好",systemImage:good ? "hand.thumbsup.fill" : "arrow.up.forward.circle.fill")
                .font(.callout.bold()).foregroundStyle(good ? Color.green : PlayPalette.focusDeep)
            if let item, let clip = game.clips.first(where: { $0.id == item.clipID }), let movie = game.playbackSource(clip) {
                Poster(url:movie.url,seconds:item.time).frame(maxWidth:.infinity).frame(height:120)
                    .clipShape(RoundedRectangle(cornerRadius:8))
                Text("\(item.title) · \(clock(item.time))").fontWeight(.medium).lineLimit(1)
                Text(item.advice.isEmpty ? "还没有写建议。可在决策点的“结论”里写一句。" : item.advice)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(3)
            } else {
                RoundedRectangle(cornerRadius:8).strokeBorder(Color.secondary.opacity(0.35),style:StrokeStyle(lineWidth:1,dash:[5,5]))
                    .frame(height:120)
                    .overlay {
                        Text(good ? "在战术复盘的决策点选“做到了”，就会出现在这里。" : "在决策点选“没做到”，或先运行 AI 分析。")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(12)
                    }
                Button("去选一刻") { store.section = game.kind == .practice ? .technique : .coach }.buttonStyle(.link)
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
}

/// Full-window show: watch, stop, let him talk, then the rest and one line.
struct KidShow: View {
    enum Step { case watch, ask, advice }
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let game: Match
    let items: [KidItem]
    @StateObject private var player = ReviewPlayback()
    @UIState private var index = 0
    @UIState private var step = Step.watch
    @UIState private var words = ""

    private var item: KidItem? { items.indices.contains(index) ? items[index] : nil }

    var body: some View {
        VStack(spacing:0) {
            HStack {
                HStack(spacing:6) {
                    ForEach(items.indices,id:\.self) { i in
                        Capsule().fill(i <= index ? PlayPalette.focusDeep : Color.secondary.opacity(0.25)).frame(width:34,height:5)
                    }
                }
                Spacer()
                Button("关闭") { finish(); dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(14)
            if let item {
                ZStack {
                    Color.black
                    ReviewMovieLayer(player:player.player)
                    if let problem = player.problem { Text(problem).foregroundStyle(.white) }
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                VStack(alignment:.leading,spacing:8) { panel(item) }
                    .padding(20).frame(maxWidth:.infinity,alignment:.topLeading).frame(height:176,alignment:.top)
            } else { ending }
        }
        .frame(minWidth:960,idealWidth:1080,minHeight:720,idealHeight:800)
        .onAppear { load() }
        .onDisappear { player.close() }
        .onChange(of:player.available) { _,ready in if ready, step == .watch, !player.playing { player.toggle() } }
        .onChange(of:player.playing) { _,playing in
            if !playing, step == .watch, let item, player.position >= item.time-0.12 { step = .ask }
        }
    }

    @ViewBuilder private func panel(_ item: KidItem) -> some View {
        switch step {
        case .watch:
            Text(item.good ? "先看一段你做得好的" : (index == 0 ? "看一段，想想能不能更好" : "再看一段，想想能不能更好")).font(.title.bold())
            Text("看金色圈，那就是你。").font(.title3).foregroundStyle(.secondary)
        case .ask:
            VStack(alignment:.leading,spacing:12) {
                Text(item.question).font(.title.bold()).fixedSize(horizontal:false,vertical:true)
                HStack {
                    TextField("家长记下他说的话（可以不写）",text:$words,axis:.vertical).textFieldStyle(.roundedBorder).font(.title3).lineLimit(1...3)
                    Button("再看一遍") { replay() }.controlSize(.large)
                    Button("说完了，往下看") { reveal() }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }
        case .advice:
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:8) {
                    Text(item.good ? "做得好在哪里" : "下次试一试").font(.headline).foregroundStyle(.secondary)
                    Text(item.advice.isEmpty ? (item.good ? "这一次的选择是对的，记住这个感觉。" : "一起想一个下次要试的办法。") : item.advice)
                        .font(.title2.bold()).lineLimit(5).fixedSize(horizontal:false,vertical:true)
                    if !words.isEmpty { Text("你刚才说：" + words).foregroundStyle(.secondary) }
                }
                Spacer()
                VStack(spacing:8) {
                    Button("慢放再看") { player.speed = 0.5; player.setStageEnds([]); player.seek(max(item.time-3,0),resume:true) }
                    Button(index+1 < items.count ? "下一段" : "看完了") { finish(); index += 1; load() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }.controlSize(.large)
            }
        }
    }

    private var ending: some View {
        VStack(spacing:18) {
            Text("今天看完了").font(.largeTitle.bold())
            ForEach(items) { item in
                Label(item.advice.isEmpty ? item.title : item.advice,systemImage:item.good ? "hand.thumbsup.fill" : "arrow.up.forward.circle.fill")
                    .font(.title3).foregroundStyle(item.good ? Color.green : PlayPalette.focusDeep).frame(maxWidth:640,alignment:.leading)
            }
            if let fix = items.first(where: { !$0.good }), !fix.advice.isEmpty, let player = game.playerID {
                Button("把“可以更好”的这一条设为下次目标") {
                    let topic = fix.momentID.flatMap { id in game.moments.first { $0.moment.id == id }?.moment.topic } ?? .none
                    store.setNextGoal(Goal(topic:topic,criterion:fix.advice),for:player)
                    dismiss()
                }.controlSize(.large)
            }
        }.padding(40).frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private func load() {
        guard let item, let clip = game.clips.first(where: { $0.id == item.clipID }), let movie = game.playbackSource(clip) else {
            player.close()
            return
        }
        words = item.answer
        step = .watch
        player.speed = 1
        let start = max(clip.start,item.time-6), end = min(clip.end,item.time+5)
        player.setStageEnds([item.time])
        player.open(ReviewMedia(url:movie.url,start:start,end:end),at:start,
                    marker:PlayerMarker(boxes:clip.boxes,number:game.number.isEmpty ? nil : game.number))
    }
    private func replay() {
        guard let item else { return }
        step = .watch
        player.setStageEnds([item.time])
        player.seek(max(item.time-6,0),resume:true)
    }
    private func reveal() {
        step = .advice
        player.setStageEnds([])
        if !player.playing { player.toggle() }
    }
    /// Keep his words with the moment they belong to.
    private func finish() {
        guard let item else { return }
        let text = words.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text != item.answer, !text.isEmpty else { return }
        store.edit(game.id,item.clipID) { clip in
            if let id = item.momentID, let i = clip.moments.firstIndex(where: { $0.id == id }) {
                clip.moments[i].childChoice = text
            } else {
                var moment = Moment(time:item.time)
                moment.childChoice = text
                moment.conclusion = item.advice
                clip.moments.append(moment)
                clip.moments.sort { $0.time < $1.time }
            }
        }
        store.save()
    }
}
