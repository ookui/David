import SwiftUI
import AVFoundation

/// These are local team-colour matches only. Never assign a number until selected.
struct CandidateView: View {
    @EnvironmentObject var store: LibraryStore
    let game: Match
    let movie: MovieSource
    @Binding var time: Double
    @UIState private var pageTime: Double?
    @UIState private var preview: PlayerBox?

    var body: some View {
        let start = store.fullScanSources.contains(movie.id) ? 0 : game.scanStart(for: movie)
        let pages = (movie.candidateFrames ?? []).filter {
            guard let t = $0.first?.time else { return false }
            return t >= start && t < movie.duration
        }
        // The resume filter removes pages from the front. A numeric page
        // index would then point at a different part of the recording.
        let index = pages.firstIndex { $0.first?.time == pageTime } ?? 0
        Group {
            if !pages.isEmpty, let first = pages[index].first {
                let frame = CandidateFrame(url: movie.url, time: first.time)
                let group = pages[index].filter { $0.time == first.time }
                VStack(alignment: .leading, spacing: 9) {
                    Divider()
                    Text("同色候选 · 请点选本人").font(.headline)
                    Text("只匹配到球衣颜色，可能包含队友。点选后检查原片，再开始追踪。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button { change(to: pages[index - 1]) } label: { Image(systemName: "chevron.left") }
                            .disabled(index == 0)
                        Spacer()
                        Button(clock(first.time)) { time = frame.playbackTime.seconds }.buttonStyle(.link)
                        Text("\(index+1)/\(pages.count)").monospacedDigit().foregroundStyle(.secondary)
                        Spacer()
                        Button { change(to: pages[index + 1]) } label: { Image(systemName: "chevron.right") }
                            .disabled(index + 1 == pages.count)
                    }
                    CandidateGrid(source: frame, group: group, selected: preview) { candidate in
                        pageTime = first.time
                        time = frame.playbackTime.seconds
                        preview = candidate
                    }.id(frame)
                    if let selected = preview, group.contains(selected), abs(time - selected.time) < 0.001 {
                        Button("确认球员，追踪此回合") {
                            var seed = selected
                            seed.confidence = 1
                            seed.selected = true
                            store.track(game, movie: movie, clip: nil, seed: seed, confirm: true)
                        }.disabled(store.busy != nil).buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .onChange(of: movie.url) { pageTime = nil; preview = nil }
        .onChange(of: movie.candidateFrames) { preview = nil }
        .onChange(of: start) { preview = nil }
        .onChange(of: time) { _, current in
            if let selected = preview, abs(current - selected.time) >= 0.001 { preview = nil }
        }
    }

    private func change(to group: [PlayerBox]) {
        guard let next = group.first else { return }
        pageTime = next.time
        preview = nil
        time = CandidateFrame(url: movie.url, time: next.time).playbackTime.seconds
    }
}

private struct CandidateFrame: Hashable {
    let url: URL
    let time: Double

    var playbackTime: CMTime { ShiftDetector.frameTime(time) }
}

private struct CandidateGrid: View {
    let source: CandidateFrame
    let group: [PlayerBox]
    let selected: PlayerBox?
    let choose: (PlayerBox) -> Void
    @UIState private var frame: CGImage?
    @UIState private var failed = false

    var body: some View {
        Group {
            if let frame {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 3), spacing: 5) {
                    ForEach(group.indices, id: \.self) { i in
                        let box = group[i]
                        if !RefereeUniform.matches(frame, rect: box.rect, upperBodyOnly: box.upperBodyOnly == true),
                           let cg = crop(frame, box.rect) {
                            Button { choose(box) } label: {
                                Image(decorative: cg, scale: 1).resizable().scaledToFit()
                                    .frame(maxWidth: .infinity).frame(height: 91).background(Color.inkBlue)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected == box ? Color.accentColor : .clear, lineWidth: 3))
                            }.buttonStyle(.plain).help("查看原片并选择这名球员")
                        }
                    }
                }
            } else if failed {
                Text("无法读取这一帧，请在原片中框选球员。").font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 91)
            }
        }.task(id: source) {
            do {
                let asset = try await AnalysisMedia.asset(source.url)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                let result = try await generator.image(at: source.playbackTime)
                guard !Task.isCancelled else { return }
                guard abs(result.actualTime.seconds - source.time) < 0.001 else { failed = true; return }
                frame = result.image
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func crop(_ frame: CGImage, _ r: CGRect) -> CGImage? {
        let w = Double(frame.width), h = Double(frame.height)
        let pixels = CGRect(x: r.minX*w, y: r.minY*h, width: r.width*w, height: r.height*h)
        return frame.cropping(to: pixels.insetBy(dx: -3, dy: -3).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h)))
    }
}
