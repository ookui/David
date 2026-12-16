import SwiftUI
import AVFoundation

/// These are local team-colour matches only. Never assign a number until selected.
struct CandidateView: View {
    @EnvironmentObject var store:LibraryStore
    let game:Match
    let movie:MovieSource
    @Binding var time:Double
    @UIState var page = 0
    @UIState var preview: PlayerBox?
    var pages:[[PlayerBox]] { movie.candidateFrames ?? [] }
    var index:Int { min(max(0,page),max(0,pages.count-1)) }
    var body: some View {
        if let group = pages.indices.contains(index) ? pages[index] : nil, let first = group.first {
            VStack(alignment:.leading,spacing:9) {
                Divider()
                Text("同色候选 · 请点选本人").font(.headline)
                Text("只匹配到球衣颜色，可能包含队友。点选后检查原片，再开始追踪。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button { change(-1) } label:{Image(systemName:"chevron.left")}.disabled(index == 0)
                    Spacer()
                    Button(clock(first.time)) { time = first.time }.buttonStyle(.link)
                    Text("\(index+1)/\(pages.count)").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button { change(1) } label:{Image(systemName:"chevron.right")}.disabled(index >= pages.count-1)
                }
                CandidateGrid(url:movie.url,group:group,selected:preview) { cand in
                    time = cand.time; preview = cand
                }.id(first.time)
                if let selected = preview,group.contains(selected) {
                    Button("确认球员，追踪此回合") {
                        var seed = selected
                        seed.confidence = 1
                        store.track(game,movie:movie,clip:nil,seed:seed)
                    }.disabled(store.busy != nil).buttonStyle(.borderedProminent)
                }
            }
        }
    }
    func change(_ by:Int) {
        page = index + by
        preview = nil
        if let t = pages[index].first?.time { time = t }
    }
}
private struct CandidateGrid: View {
    let url:URL
    let group:[PlayerBox]
    let selected:PlayerBox?
    let choose:(PlayerBox)->Void
    @UIState var frame:CGImage?
    var body: some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:5),count:3),spacing:5) {
            ForEach(group.indices,id:\.self) { i in
                let box = group[i]
                Button { choose(box) } label:{
                    ZStack {
                        Color.inkBlue
                        if let frame, let cg = crop(frame,box.rect) {
                            Image(decorative:cg,scale:1).resizable().scaledToFit()
                        }
                    }.frame(height:91).clipShape(RoundedRectangle(cornerRadius:6))
                        .overlay(RoundedRectangle(cornerRadius:6).stroke(selected == box ? Color.accentColor : .clear,lineWidth:3))
                }.buttonStyle(.plain).help("查看原片并选择这名球员")
            }
        }.task {
            guard let t = group.first?.time else {return}
            let g = AVAssetImageGenerator(asset:AVURLAsset(url:url))
            g.appliesPreferredTrackTransform = true
            g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
            if let img = try? await g.image(at:CMTime(seconds:t,preferredTimescale:60000)).image, !Task.isCancelled { frame = img }
        }
    }
    func crop(_ frame:CGImage,_ r:CGRect) -> CGImage? {
        let w = Double(frame.width),h = Double(frame.height)
        return frame.cropping(to:CGRect(x:r.minX*w,y:r.minY*h,width:r.width*w,height:r.height*h).insetBy(dx:-3,dy:-3).integral)
    }
}
