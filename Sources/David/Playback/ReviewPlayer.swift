import SwiftUI

private typealias PlayerState<Value> = SwiftUI.State<Value>

/// An absolute-time player. The parent can seek it by changing the binding.
/// Every overlay is relative to the video itself, excluding the letterbox bars.
struct ReviewPlayer: View {
    let url: URL
    let start: Double
    let end: Double
    @Binding var time: Double
    let boxes: [PlayerBox]
    let number: String
    let showTrail: Bool
    @Binding var ink: [VideoStroke]
    let onSeed: (PlayerBox) -> Void
    let onBookmark: (Double) -> Void
    let onAsk: (Double) -> Void
    var advice: [VideoAdvice] = []

    private enum Tool { case playback, select, pen, arrow }
    @StateObject private var deck = ReviewPlayback()
    @FocusState private var focused: Bool
    @PlayerState private var track = ReviewTrack(boxes: [])
    @PlayerState private var lastPublished: Double?
    @AppStorage("David.showPlayerMarkers") private var markerVisible = true
    @PlayerState private var inkVisible = true
    @PlayerState private var tool = Tool.playback
    @PlayerState private var tint = VideoStroke.Tint.gold
    @PlayerState private var draft: [CGPoint] = []
    @PlayerState private var confirmClear = false
    @PlayerState private var shortcutOwner = "player-" + UUID().uuidString
    private var marker: PlayerMarker { PlayerMarker(boxes:boxes,number:number,visible:markerVisible) }
    private var media: ReviewMedia { ReviewMedia(url: url, start: start, end: end) }

    var body: some View {
        VStack(spacing: 0) {
            stage
            VStack(spacing: 5) {
                timeline
                Group {
                    if tool == .playback { transport }
                    else { toolOptions }
                }
                .frame(height: 28)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(red: 0.065, green: 0.107, blue: 0.151))
            .disabled(!deck.available)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onChange(of: media, initial: true) { _, newValue in
            lastPublished = nil
            switchTool(.playback)
            deck.open(newValue, at: time, marker:marker)
        }
        .onChange(of: marker) { _, value in deck.setMarker(value) }
        .shortcuts(shortcutOwner, refresh: [track.boxes.isEmpty, deck.available]) { commands }
        .onChange(of: boxes, initial: true) { _, value in
            track = ReviewTrack(boxes: value)
        }
        .onChange(of: time) { _, value in
            // Ignore our own writes, including a binding round-trip while playing.
            defer { lastPublished = nil }
            if value != lastPublished && abs(value - deck.position) > 0.0001 {
                switchTool(.playback)
                deck.seek(value)
            }
        }
        .onChange(of: deck.position) { _, value in
            // The parent may supply a decision timestamp on first appearance.
            // Do not replace it with a stale initial seek to the clip boundary.
            if deck.available, value == deck.position, value != time {
                lastPublished = value
                time = value
            }
        }
        .onDisappear { deck.close() }
        .alert("清除此处的全部画线？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { ink.removeAll() }
        } message: {
            Text("共 \(ink.count) 笔，原始录像会保留。")
        }
    }

    private var stage: some View {
        GeometryReader { proxy in
            let size = ReviewGeometry.fitted(deck.dimensions, in: proxy.size)
            ZStack {
                Color.black
                ZStack {
                    ReviewMovieLayer(player: deck.player).allowsHitTesting(false)
                    if deck.available {
                        ReviewOverlay(trail: showTrail ? track.trail(at: deck.position) : [],
                                      strokes: activeInk,
                                      selection: selection(in: size))
                        VideoAdviceOverlay(advice: advice, time: deck.position).allowsHitTesting(false)
                    }
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .clipped()
                .gesture(drawGesture(in: size))
                if let problem = deck.problem {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle").font(.title)
                        Text(problem).multilineTextAlignment(.center).lineLimit(3)
                        Button("重新载入") { deck.open(media, at: time, marker:marker) }
                    }.padding(20)
                } else if !deck.available {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .accessibilityLabel("录像，点击播放或暂停，左右方向键逐帧查看")
        .onKeyPress(.space) { togglePlayback(); return .handled }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) { switchTool(.playback); return .handled }
    }

    private var activeInk: [VideoStroke] {
        guard inkVisible else { return [] }
        var result = ink.filter { $0.visible(at: deck.position) }
        if !draft.isEmpty, tool == .pen || tool == .arrow {
            result.append(VideoStroke(time: deck.position, points: draft, style: tool == .pen ? .pen : .arrow, tint: tint))
        }
        return result
    }

    private func selection(in size: CGSize) -> CGRect? {
        guard tool == .select, let start = draft.first, let end = draft.last else { return nil }
        return ReviewGeometry.selection(from: start, to: end, in: size)
    }

    private func drawGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { event in
                guard deck.available, tool != .playback else { return }
                let point = ReviewGeometry.unit(event.location, in: size)
                if draft.isEmpty {
                    draft = [ReviewGeometry.unit(event.startLocation, in: size)]
                }
                if tool == .pen {
                    if let prev = draft.last, hypot((point.x - prev.x) * size.width, (point.y - prev.y) * size.height) >= 1.2 {
                        draft.append(point)
                    }
                } else if let first = draft.first {
                    draft = [first, point]
                }
            }.onEnded { event in
                defer { draft.removeAll() }
                guard deck.available else { return }
                focused = true
                let a = ReviewGeometry.unit(event.startLocation, in: size)
                let b = ReviewGeometry.unit(event.location, in: size)
                switch tool {
                case .playback:
                    togglePlayback()
                case .select:
                    let rect = ReviewGeometry.selection(from: a, to: b, in: size)
                    switchTool(.playback)
                    markerVisible = true
                    onSeed(PlayerBox(time: deck.position, rect: rect,
                                     upperBodyOnly: ReviewGeometry.isTap(from: a, to: b, in: size)))
                case .pen, .arrow:
                    let points = tool == .arrow ? [a, b] : (draft.isEmpty ? [b] : draft)
                    ink.append(VideoStroke(time: deck.position, points: points, style: tool == .arrow ? .arrow : .pen, tint: tint))
                }
            }
    }

    private static let speeds = [0.125, 0.25, 0.5, 0.75, 1, 1.5, 2]

    private var commands: [DavidCommand: () -> Void] {
        guard deck.available else { return [:] }
        var map: [DavidCommand: () -> Void] = [
            .playPause: { togglePlayback() },
            .frameBack: { step(-1) },
            .frameForward: { step(1) },
            .back5: { switchTool(.playback); deck.seek(deck.position - 5, resume: deck.playing) },
            .forward5: { switchTool(.playback); deck.seek(deck.position + 5, resume: deck.playing) },
            .slower: { deck.speed = Self.speeds.last { $0 < deck.speed - 0.001 } ?? Self.speeds[0] },
            .faster: { deck.speed = Self.speeds.first { $0 > deck.speed + 0.001 } ?? Self.speeds.last! },
            .mark: { deck.pause(); onBookmark(deck.position) },
            .askAI: { deck.pause(); onAsk(deck.position) },
            .boxSelect: { switchTool(tool == .select ? .playback : .select) },
            .draw: { switchTool(tool == .pen || tool == .arrow ? .playback : .pen) },
        ]
        if !track.boxes.isEmpty { map[.markers] = { markerVisible.toggle() } }
        return map
    }

    private func switchTool(_ next: Tool) {
        draft.removeAll()
        if next != .playback { deck.pause() }
        if next == .pen || next == .arrow { inkVisible = true }
        tool = next
    }

    private func togglePlayback() {
        switchTool(.playback)
        deck.toggle()
        focused = true
    }

    private func step(_ count: Int) {
        switchTool(.playback)
        deck.step(count)
        focused = true
    }

    private var toolOptions: some View {
        HStack(spacing: 9) {
            if tool == .select {
                Text("点击球衣选中球员，或拖框圈住全身。系统会向前、向后追踪。").font(.callout)
            } else {
                toolButton("pencil.tip", "自由画线", title: "画笔", selected: tool == .pen) { switchTool(.pen) }
                toolButton("arrow.up.right", "画箭头", title: "箭头", selected: tool == .arrow) { switchTool(.arrow) }
                ForEach(VideoStroke.Tint.allCases) { color in
                    Button { tint = color } label: {
                        Circle().fill(color.color).frame(width: 14, height: 14)
                            .padding(3).overlay(Circle().stroke(tint == color ? .white : .clear, lineWidth: 1.5))
                    }.buttonStyle(.plain).help(color.rawValue).accessibilityLabel(color.rawValue)
                }
                toolButton("arrow.uturn.backward", "撤销此处最后一笔") {
                    if let i = ink.lastIndex(where: { $0.visible(at: deck.position) }) { ink.remove(at: i) }
                }.disabled(!ink.contains { $0.visible(at: deck.position) })
                toolButton("trash", "清除此处可见的画线") {
                    ink.removeAll { $0.visible(at: deck.position) }
                }.disabled(!ink.contains { $0.visible(at: deck.position) })
            }
            Button("完成") { switchTool(.playback) }.buttonStyle(.plain)
                .fontWeight(.semibold).foregroundStyle(Color.reviewCyan)
        }
        .padding(.horizontal, 12)
    }

    private var timeline: some View {
        HStack(spacing: 9) {
            Text(Self.timestamp(deck.position)).foregroundStyle(Color.reviewCyan)
            Slider(value: Binding(get: { media.bounded(deck.position) }, set: { value in
                switchTool(.playback)
                deck.seek(value)
            }), in: start...max(start + 0.001, end))
            .tint(Color.reviewCyan)
            .controlSize(.small)
            .accessibilityLabel("原片时间")
            .overlay(alignment: .bottom) {
                if !ink.isEmpty {
                    Canvas { context, size in
                        for stroke in ink where stroke.time >= start && stroke.time <= end {
                            let t = (stroke.time - start) / max(end - start, 0.001)
                            let x = 6 + t * max(0, size.width - 12)
                            context.fill(Path(ellipseIn: CGRect(x: x - 2, y: 0, width: 4, height: 4)), with: .color(stroke.tint.color))
                        }
                    }.frame(height: 4).offset(y: 2).allowsHitTesting(false)
                }
            }
            Text(Self.timestamp(end)).foregroundStyle(.white.opacity(0.72))
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
    }

    private var transport: some View {
        HStack(spacing: 4) {
            toolButton(deck.playing ? "pause.fill" : "play.fill", deck.playing ? "暂停  空格" : "播放  空格") { togglePlayback() }
            toolButton("backward.end.fill", "上一帧  ←") { step(-1) }
            toolButton("forward.end.fill", "下一帧  →") { step(1) }
            toolButton("repeat", "循环播放", selected: deck.repeats) { deck.repeats.toggle() }
            Menu {
                ForEach([0.125, 0.25, 0.5, 0.75, 1, 1.5, 2], id: \.self) { speed in
                    Button {
                        deck.speed = speed
                    } label: {
                        if deck.speed == speed { Label(Self.rateLabel(speed), systemImage: "checkmark") }
                        else { Text(Self.rateLabel(speed)) }
                    }
                }
            } label: {
                Text(Self.rateLabel(deck.speed)).font(.callout).monospacedDigit()
            }.menuStyle(.borderlessButton).frame(width: 61).help("播放速度")
            Divider().frame(height: 16).padding(.horizontal, 4)
            if !track.boxes.isEmpty {
                toolButton(markerVisible ? "person.crop.circle.badge.checkmark" : "person.crop.circle",
                           markerVisible ? "隐藏头顶号码和脚下圆圈" : "显示头顶号码和脚下圆圈", selected: markerVisible) { markerVisible.toggle() }
            }
            toolButton("viewfinder", "点选或框选球员并追踪  S", title: "框选", selected: tool == .select) {
                switchTool(tool == .select ? .playback : .select)
            }
            toolButton("pencil.tip", "在暂停画面画线或箭头  D", title: "画线", selected: tool == .pen || tool == .arrow) {
                switchTool(tool == .pen || tool == .arrow ? .playback : .pen)
            }
            markerMenu
            Spacer(minLength: 2)
            toolButton("bookmark", "在此刻标记观察点  M", title: "标记") {
                deck.pause()
                onBookmark(deck.position)
            }
            toolButton("sparkles", "暂停并向 AI 提问  A", title: "AI 提问", selected: true) {
                deck.pause()
                onAsk(deck.position)
            }
        }
    }

    private var markerMenu: some View {
        Menu {
            let numbers = track.boxes.filter { $0.numberSeen && $0.time >= start && $0.time <= end }
            if !numbers.isEmpty {
                Menu("逐处核对背号") {
                    ForEach(numbers, id: \.time) { observation in
                        Button(Self.timestamp(observation.time)) {
                            switchTool(.playback)
                            deck.seek(observation.time)
                        }
                    }
                }
            }
            if !ink.isEmpty {
                Toggle("显示画线", isOn: $inkVisible)
                Menu("跳到画线") {
                    ForEach(ink.sorted { $0.time < $1.time }) { mark in
                        Button("\(Self.timestamp(mark.time))　\(mark.tint.rawValue)") {
                            deck.seek(mark.time)
                            tint = mark.tint
                            switchTool(mark.style == .arrow ? .arrow : .pen)
                        }
                    }
                }
                Button("清除全部画线…", role: .destructive) { confirmClear = true }
            } else {
                Text("还没有画线")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
            .help("定位背号和画线")
    }

    private func toolButton(_ icon: String, _ help: String, title: String? = nil, selected: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                if let title { Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1) }
            }
            .frame(minWidth: 18, minHeight: 25)
            .padding(.horizontal, title == nil ? 3 : 5)
            .foregroundStyle(selected ? Color.reviewCyan : Color.white)
            .background(selected ? Color.reviewCyan.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private static func rateLabel(_ value: Double) -> String { String(format: "%g×", value) }

    static func timestamp(_ time: Double) -> String {
        guard time.isFinite, time >= 0, time < 1e10 else { return "––:––.––" }
        let hundredths = Int((time * 100).rounded())
        let seconds = hundredths / 100
        let hours = seconds >= 3600 ? "\(seconds / 3600):" : ""
        return hours + String(format: "%02d:%02d.%02d", seconds / 60 % 60, seconds % 60, hundredths % 100)
    }
}
