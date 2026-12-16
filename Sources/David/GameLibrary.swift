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
                            HStack(spacing:14) {
                                Button { store.open(g) } label: {
                                    HStack(spacing:14) {
                                        let posterClip = g.firstAvailable
                                        if let source = posterClip.flatMap({ g.playbackSource($0) }) ?? g.movies.first {
                                            Poster(url:source.url,seconds:posterClip?.keyTime ?? min(1,source.duration/2))
                                                .frame(width:112,height:76).clipShape(RoundedRectangle(cornerRadius:9))
                                        }
                                        VStack(alignment:.leading,spacing:7) {
                                            Text(g.name).font(.headline).lineLimit(1)
                                            Text(g.identity).foregroundStyle(.secondary).lineLimit(1)
                                            Text("\(g.kind.rawValue)  ·  \(shortDate(g.date))  ·  \(g.kept.count) 段本人 · \(g.moments.count) 个观察点").font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength:1)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Menu {
                                    Button("编辑信息与录像…") { store.choose(g); store.editor = MatchDraft(value:g,urls:[],editing:true) }
                                    Button("从资料库移除…",role:.destructive) { remove = g }
                                } label:{ Image(systemName:"ellipsis.circle") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(store.busy != nil)
                            }.padding(14).background(.background,in:RoundedRectangle(cornerRadius:15))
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
