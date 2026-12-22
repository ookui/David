import SwiftUI

/// One clip in a strip, shared by verification, tactics and technique.
struct ClipCard: View {
    let source: MovieSource
    let item: Highlight
    let selected: Bool
    var index: Int? = nil
    var points = 0
    var reviewed: Bool? = nil
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            Poster(url:source.url,seconds:item.keyTime).frame(width:128,height:68)
                .overlay(alignment:.topLeading) {
                    if let index {
                        Text("\(index)").font(.caption2.bold()).monospacedDigit().padding(.horizontal,5)
                            .background(.ultraThinMaterial,in:Capsule()).padding(5)
                    }
                }
                .overlay(alignment:.topTrailing) {
                    HStack(spacing:3) {
                        if points > 0 { Text("\(points)").font(.caption2.bold()).padding(.horizontal,5).background(.ultraThinMaterial,in:Capsule()) }
                        if item.favorite { Image(systemName:"star.fill").foregroundStyle(.yellow) }
                    }.padding(5)
                }
                .overlay(alignment:.bottomTrailing) {
                    if reviewed == true {
                        Image(systemName:"checkmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white,.green).padding(5)
                    }
                }
                .overlay {
                    if !item.isPlay {
                        ZStack {
                            Color.black.opacity(0.5)
                            Text("非比赛画面").font(.caption.bold()).foregroundStyle(.white)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius:7))
            HStack(spacing:5) {
                Circle().fill(item.status.color).frame(width:7,height:7)
                Text(source.label).lineLimit(1)
                Spacer()
                Text(clock(item.start)).monospacedDigit()
            }.font(.caption)
        }
        .padding(5).frame(width:138)
        .background(selected ? Color.accentColor.opacity(0.13) : Color.clear,in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(selected ? Color.accentColor : .clear,lineWidth:1.5))
        .contentShape(Rectangle())
    }
}

enum ClipFilter: String, CaseIterable {
    case all = "全部", todo = "未复盘", done = "已复盘", favorite = "收藏"
}

extension Highlight {
    /// Observations that belong to this page only: a technique verdict does
    /// not mark the clip as reviewed for tactics.
    func reviewPoints(technique: Bool) -> Int {
        moments.filter { ($0.topic.kind == .technique) == technique && $0.hasContent }.count
    }
    func isReviewed(technique: Bool) -> Bool {
        if reviewPoints(technique: technique) > 0 { return true }
        return !technique && (board.review?.film != nil || board.review?.response != nil)
    }
}

/// Clip choice under tactics and technique. It lives outside the page of the
/// current clip, so switching keeps the filter, scroll position and pictures.
struct ClipStrip: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    let clip: Highlight
    let technique: Bool
    @UIState private var filter = ClipFilter.all
    @AppStorage("David.clipStrip") private var open = true

    static func clips(_ all: [Highlight], filter: ClipFilter, technique: Bool, current: UUID) -> [Highlight] {
        all.filter { item in
            guard item.status != .excluded || item.id == current else { return false }
            switch filter {
            case .all: return true
            case .favorite: return item.favorite || item.id == current
            case .todo: return (item.isPlay && !item.isReviewed(technique:technique)) || item.id == current
            case .done: return item.isReviewed(technique:technique) || item.id == current
            }
        }
    }

    var body: some View {
        let list = Self.clips(game.timeline,filter:.all,technique:technique,current:clip.id)
        let visible = Self.clips(game.timeline,filter:filter,technique:technique,current:clip.id)
        let play = list.filter(\.isPlay)
        let done = play.filter { $0.isReviewed(technique:technique) }.count
        VStack(spacing:6) {
            HStack(spacing:10) {
                Button { open.toggle() } label: {
                    HStack(spacing:5) {
                        Image(systemName:open ? "chevron.down" : "chevron.right").font(.caption.bold()).frame(width:12)
                        Text("复盘片段").font(.headline)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(open ? "收起片段，放大画面" : "展开片段")
                Text("已复盘 \(done) / \(play.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                if open {
                    Picker("筛选",selection:$filter) {
                        ForEach(ClipFilter.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                Spacer()
                Button("下一段未复盘") { next(list) }
                    .disabled(!play.contains { $0.id != clip.id && !$0.isReviewed(technique:technique) })
            }
            if open {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal,showsIndicators:false) {
                        LazyHStack(spacing:10) {
                            ForEach(visible) { item in
                                if let source = game.playbackSource(item) {
                                    Button { if item.id != clip.id { store.choose(game,clip:item) } } label: {
                                        ClipCard(source:source,item:item,selected:item.id == clip.id,
                                                 index:list.firstIndex { $0.id == item.id }.map { $0 + 1 },
                                                 points:item.reviewPoints(technique:technique),
                                                 reviewed:item.isReviewed(technique:technique))
                                    }
                                    .buttonStyle(.plain).id(item.id)
                                    .contextMenu {
                                        if item.isPlay { Button("标为非比赛画面") { store.edit(game.id,item.id) { $0.scene = .other } } }
                                        else { Button("算作比赛回合") { store.edit(game.id,item.id) { $0.scene = .play } } }
                                    }
                                    .help("\(item.range) · \(item.status.rawValue) · \(item.isReviewed(technique:technique) ? "已复盘" : "未复盘")")
                                }
                            }
                        }.padding(2)
                    }
                    .frame(height:107)
                    .onChange(of:clip.id,initial:true) { _,id in proxy.scrollTo(id,anchor:.center) }
                }
            }
        }
        .padding(.horizontal,14).padding(.vertical,8)
    }

    private func next(_ list: [Highlight]) {
        let after = list.drop { $0.id != clip.id }.dropFirst()
        if let item = after.first(where: { $0.isPlay && !$0.isReviewed(technique:technique) })
            ?? list.first(where: { $0.isPlay && $0.id != clip.id && !$0.isReviewed(technique:technique) }) {
            store.choose(game,clip:item)
        }
    }
}
