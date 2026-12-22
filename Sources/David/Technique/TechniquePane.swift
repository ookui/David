import SwiftUI
import AVFoundation

struct TechniquePane: View {
    @ObservedObject var lane: TechniqueLane
    let right: Bool
    let elapsed: Double
    let playing: Bool
    let joints: Bool
    let detail: Bool
    let measurement: TechniqueAngle?
    var onTarget: (CGPoint?) -> Void
    var onMeasure: (TechniqueAngle?) -> Void
    var onAlign: (Double) -> Void
    var onPause: () -> Void
    var onJump: (Double) -> Void
    @TechniqueState private var aligning = false
    @TechniqueState private var draft: TechniqueAngle?
    private var time: Double { lane.origin + elapsed }
    private var tint: Color { right ? .cyan : PlayPalette.focus }
    private var snapshot: TechniqueSnapshot? {
        lane.subject.visible(lane.snapshot, at: time, interval: lane.interval, playing: playing)
    }

    @AppStorage("David.showPlayerMarkers") private var markerVisible = true
    private var marker: PlayerMarker {
        PlayerMarker(boxes:track.boxes,number:lane.clip.number.isEmpty ? nil : lane.clip.number,visible:markerVisible)
    }
    private var track: ReviewTrack { lane.subject.review }
    private var manual: TechniqueTarget? { lane.subject.manual }

    private var displayedAngle: TechniqueAngle? {
        guard let angle = draft ?? measurement, abs(angle.seconds - time) < lane.interval / 2 else { return nil }
        return angle
    }

    private var reading: String {
        if let draft {
            switch draft.points.count {
            case 0: return "依次点按三点，例如髋、膝、踝"
            case 1: return "点按角的顶点，例如膝关节"
            default: return "点按最后一点，例如踝关节"
            }
        }
        if lane.finding { return "正在跟踪点选的球员…" }
        if track.rect(at: time) != nil && track.foot(at: time) == nil { return "只见上身" }
        if lane.selection(at: time) == nil {
            return track.boxes.isEmpty ? "请点按目标球员髋部" : "此帧没有可靠定位，暂停显示"
        }
        if playing { return "跟随所选球员" }
        if (detail || joints) && snapshot == nil { return "读取动作画面…" }
        if joints && snapshot?.pose == nil { return "关节不清，已隐藏骨架" }
        return "已定位目标"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(right ? "对照" : "本人").font(.callout.bold()).foregroundStyle(tint)
                Text(lane.clip.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if manual != nil {
                    Button { onTarget(nil) } label: { Image(systemName: "scope") }
                        .buttonStyle(.plain).foregroundStyle(tint).help("清除手动定位")
                }
                Button {
                    onPause()
                    aligning = true
                } label: {
                    Label("起点", systemImage: "align.horizontal.left")
                }
                .controlSize(.small)
                .popover(isPresented: $aligning) { alignmentPanel }
            }
            .padding(.horizontal, 12).frame(height: 35)
            GeometryReader { geo in
                let frame = TechniqueMath.fit(aspect: lane.aspect, in: geo.size)
                ZStack {
                    Color.black
                    ReviewMovieLayer(player:lane.player).allowsHitTesting(false)
                    overlay(frame: frame).allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { location in
                    guard closeupFrame(snapshot, in: frame)?.contains(location) != true,
                          let point = TechniqueMath.normalized(location, in: frame) else { return }
                    if var value = draft {
                        if let last = value.points.last, hypot((point.x - last.x) * frame.width,
                                                              (point.y - last.y) * frame.height) < 3 { return }
                        value.points.append(point)
                        if value.points.count == 3 {
                            onMeasure(value)
                            draft = nil
                        } else { draft = value }
                    } else if lane.subject.inherited { onPause() }
                    else { onTarget(point) }
                }
                .help(lane.subject.inherited ? "已锁定片段中追踪的目标。更换球员请先在“片段核验 · 修正轨迹”中重新框选。" : "点按球员髋部以定位目标")
            }
            HStack(spacing: 5) {
                Text(TechniqueMath.clock(time)).monospacedDigit().foregroundStyle(tint)
                Spacer(minLength: 0)
                Text(reading).lineLimit(1).minimumScaleFactor(0.78)
            }
            .font(.caption)
            .padding(.horizontal, 12).frame(height: 31)
        }
        .foregroundStyle(.white)
        .background(Color(red: 0.055, green: 0.087, blue: 0.123))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .environment(\.colorScheme, .dark)
        .onChange(of:marker) { _, value in lane.updateMarker(value) }
        .onChange(of: time) { if draft != nil { draft = nil } }
    }

    private var alignmentPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(right ? "对照录像起点" : "本人录像起点").font(.headline)
                Spacer()
                Text(TechniqueMath.clock(lane.origin)).monospacedDigit()
            }
            HStack {
                Button { onAlign(lane.stepped(from: lane.origin, by: -1)) } label: {
                    Image(systemName: "backward.frame.fill")
                }
                Slider(value: Binding(get: { lane.origin }, set: onAlign),
                       in: lane.start...max(lane.start + 0.001, lane.last))
                Button { onAlign(lane.stepped(from: lane.origin, by: 1)) } label: {
                    Image(systemName: "forward.frame.fill")
                }
            }
            HStack {
                Button("还原") { onAlign(lane.start) }
                Button("用当前帧") { onAlign(time) }.disabled(elapsed < 0.001)
                Spacer()
                Button("完成") { aligning = false }.buttonStyle(.borderedProminent)
            }
        }.padding(16).frame(width: 330)
    }

    // Place the detail on the side opposite the skater. A frame change
    // invalidates the entire inset until a matching pose has arrived.
    private func closeupFrame(_ sample: TechniqueSnapshot?, in frame: CGRect) -> CGRect? {
        guard detail, !playing, displayedAngle == nil,
              let sample, let image = sample.closeup, let center = track.rect(at: time)?.midX,
              let bounds = sample.closeupBounds, !bounds.isEmpty
        else { return nil }
        let aspect = CGFloat(image.width) / CGFloat(image.height)
        let width = min(frame.width * 0.38, frame.height * 0.58 * aspect)
        let height = width / aspect
        guard height > bounds.height * frame.height * 1.15, width >= 96 else { return nil }
        let x = center < 0.5 ? frame.maxX - width - 10 : frame.minX + 10
        return CGRect(x: x, y: frame.minY + 10, width: width, height: height)
    }

    private func overlay(frame: CGRect) -> some View {
        Canvas { context, _ in
            func local(_ p: CGPoint) -> CGPoint {
                CGPoint(x: frame.minX + p.x * frame.width, y: frame.minY + p.y * frame.height)
            }
            func dot(_ p: CGPoint, size: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size))
            }
            func outline(_ path: Path, width: CGFloat) {
                context.stroke(path, with: .color(.black.opacity(0.6)), lineWidth: width + 2)
                context.stroke(path, with: .color(tint), lineWidth: width)
            }
            func drawPose(_ pose: TechniquePose, map: (CGPoint) -> CGPoint) {
                var skeleton = Path()
                for (a, b) in TechniquePose.bones {
                    guard let start = pose.points[a], let end = pose.points[b] else { continue }
                    skeleton.move(to: map(start))
                    skeleton.addLine(to: map(end))
                }
                outline(skeleton, width: 1.8)
                for point in pose.points.values {
                    context.fill(dot(map(point), size: 5.5), with: .color(.black.opacity(0.6)))
                    context.fill(dot(map(point), size: 3.8), with: .color(.white))
                }
            }
            if joints, let pose = snapshot?.pose { drawPose(pose, map: local) }
            if let sample = snapshot, let rect = closeupFrame(sample, in: frame),
               let image = sample.closeup, let bounds = sample.closeupBounds {
                context.draw(Image(decorative: image, scale: 1), in: rect)
                if joints, let pose = sample.pose {
                    drawPose(pose) { point in
                        CGPoint(x: rect.minX + (point.x - bounds.minX) * rect.width / bounds.width,
                                y: rect.minY + (point.y - bounds.minY) * rect.height / bounds.height)
                    }
                }
                outline(Path(rect), width: 1.5)
                let label = CGRect(x:rect.minX, y:rect.maxY, width:67, height:20)
                context.fill(Path(label),with:.color(.black.opacity(0.78)))
                context.draw(Text(right ? "对照特写" : "本人特写").font(.caption.bold()).foregroundColor(.white),
                             at:CGPoint(x:label.midX,y:label.midY))
            }
            if case .manual(let point) = lane.selection(at: time) { outline(dot(local(point), size: 20), width: 2) }
            if let measurement = displayedAngle {
                var line = Path()
                line.addLines(measurement.points.map(local))
                context.stroke(line, with: .color(.black.opacity(0.75)), lineWidth: 4)
                context.stroke(line, with: .color(.yellow), lineWidth: 2)
                for p in measurement.points {
                    context.fill(dot(local(p), size: 9), with: .color(.black.opacity(0.7)))
                    context.fill(dot(local(p), size: 6), with: .color(.yellow))
                }
            }
        }
    }
}
