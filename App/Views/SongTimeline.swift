import StudioCore
import SwiftUI

private let headerWidth: CGFloat = 196
private let laneHeight: CGFloat = 76
private let rulerHeight: CGFloat = 26

/// The song laid out left to right. Only what's on screen is drawn, so length doesn't slow it down.
struct SongTimeline: View {
    var model: StudioModel

    @State private var scrollX: CGFloat = 0
    @State private var scroll = ScrollPosition(edge: .leading)
    @State private var pointsPerSecond: CGFloat = 48
    @State private var zoomStart: (scale: CGFloat, time: CGFloat, x: CGFloat)?
    @State private var width: CGFloat = 600

    private var scale: TimelineScale { TimelineScale(pointsPerSecond: pointsPerSecond, scrollX: scrollX) }

    private var contentWidth: CGFloat {
        let end = max(model.project.end, model.reach) + frames(seconds: 60)
        return CGFloat(seconds(frames: end)) * pointsPerSecond
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack {
                    Text("TRACKS").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.dim)
                    Spacer()
                    Button("Add track", systemImage: "plus", action: model.addTrack)
                        .labelStyle(.iconOnly).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.amber)
                        .frame(width: 44, height: rulerHeight).contentShape(Rectangle())
                        .disabled(model.transport == .recording)
                }
                .padding(.leading, 12)
                .frame(width: headerWidth, height: rulerHeight)
                .background(Theme.panel)
                Ruler(model: model, scale: scale)
            }
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(model.project.tracks) { track in TrackHeader(model: model, track: track) }
                    }
                    .frame(width: headerWidth)
                    lanes
                }
                .padding(.bottom, 60)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(PlayheadWatcher(model: model, onMove: follow))
    }

    private var lanes: some View {
        let height = CGFloat(max(model.project.tracks.count, 1)) * laneHeight
        return ZStack(alignment: .topLeading) {
            LaneCanvas(model: model, scale: scale).frame(height: height)
            ScrollView(.horizontal) {
                Color.clear
                    .frame(width: contentWidth, height: height)
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap(at: $0.location) })
            }
            .scrollPosition($scroll)
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { scrollX = max(0, $1) }
            .simultaneousGesture(zoom)
            PlayheadLine(model: model, scale: scale).frame(height: height)
            if model.project.tracks.allSatisfy(\.clips.isEmpty), model.transport != .recording {
                Text("Press ● to record with the phone's mic, or tap + to import a beat.")
                    .font(.callout).foregroundStyle(Theme.dim).padding(.leading, 20).frame(height: laneHeight).allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clipped()
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let from = zoomStart ?? (pointsPerSecond, (scrollX + value.startLocation.x) / pointsPerSecond, value.startLocation.x)
                zoomStart = from
                pointsPerSecond = min(max(from.scale * value.magnification, 4), 600)
                // Keep the spot under your fingers in place.
                scroll.scrollTo(x: max(0, from.time * pointsPerSecond - from.x))
            }
            .onEnded { _ in zoomStart = nil }
    }

    private func follow() {
        guard model.transport != .stopped, zoomStart == nil else { return }
        let x = scale.x(model.playhead)
        if x > width * 0.9 || x < -2 { scroll.scrollTo(x: max(0, x + scrollX - width * 0.12)) }
    }

    private func tap(at point: CGPoint) {
        let row = Int(point.y / laneHeight)
        guard model.project.tracks.indices.contains(row), model.transport != .recording else { return }
        let track = model.project.tracks[row]
        let frame = frames(seconds: Double(point.x / pointsPerSecond))
        model.selectedTrack = track.id
        // Short clips still get a finger-sized target.
        let slack = frames(seconds: Double(8 / pointsPerSecond))
        let hit = track.clips.last { frame >= $0.start && frame < $0.end } ?? track.clips.last { frame >= $0.start - slack && frame < $0.end + slack }
        if hit == nil, model.selectedClip == nil { model.seek(to: model.project.tempo.nearestBeat(to: frame)) }
        model.selectedClip = hit?.id
    }
}

/// Reads the playhead on the timeline's behalf, so the timeline itself isn't rebuilt 60 times a second.
private struct PlayheadWatcher: View {
    var model: StudioModel
    var onMove: () -> Void
    var body: some View { Color.clear.onChange(of: model.playhead) { onMove() } }
}

struct TimelineScale: Equatable {
    var pointsPerSecond: CGFloat
    var scrollX: CGFloat
    func x(_ frame: Int64) -> CGFloat { CGFloat(seconds(frames: frame)) * pointsPerSecond - scrollX }
    func frame(_ x: CGFloat) -> Int64 { frames(seconds: Double((x + scrollX) / pointsPerSecond)) }
    var framesPerPoint: Double { studioSampleRate / Double(pointsPerSecond) }

    /// Beats are only drawn when they're far enough apart to read.
    func visibleBeats(_ tempo: TempoMap, width: CGFloat) -> [(x: CGFloat, beat: GridBeat, isBar: Bool)] {
        let beatWidth = CGFloat(tempo.framesPerQuarter / framesPerPoint)
        let barWidth = beatWidth * 4
        let every = barWidth >= 28 ? 1 : barWidth >= 14 ? 2 : barWidth >= 7 ? 4 : 8
        return tempo.beats(in: max(0, frame(-2))..<max(1, frame(width + 2))).compactMap { beat in
            let isBar = beat.beat == 0
            guard isBar ? beat.bar % every == 0 : beatWidth >= 16 else { return nil }
            return (x(beat.frame), beat, isBar)
        }
    }
}

private struct PlayheadLine: View {
    var model: StudioModel
    var scale: TimelineScale
    var body: some View {
        let x = scale.x(model.playhead)
        Rectangle()
            .fill(model.transport == .recording ? Theme.red : .white)
            .frame(width: 1.5)
            .offset(x: x)
            .opacity(x < -2 ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct Ruler: View {
    private enum Grab { case playhead, loopStart, loopEnd }
    var model: StudioModel
    var scale: TimelineScale
    @State private var grab: Grab?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                if let loop = model.project.loop, loop.isOn {
                    let a = scale.x(loop.start), b = scale.x(loop.end)
                    context.fill(Path(CGRect(x: a, y: 0, width: b - a, height: size.height)), with: .color(Theme.amber.opacity(0.28)))
                    for x in [a, b] { context.fill(Path(roundedRect: CGRect(x: x - 3, y: 2, width: 6, height: size.height - 4), cornerRadius: 3), with: .color(Theme.amber)) }
                }
                var lastSignature: TimeSignature?
                for (x, beat, isBar) in scale.visibleBeats(model.project.tempo, width: size.width) {
                    context.fill(Path(CGRect(x: x, y: isBar ? 8 : 19, width: 1, height: size.height)), with: .color(.white.opacity(isBar ? 0.45 : 0.2)))
                    guard isBar else { continue }
                    let signature = model.project.tempo.signature(atBar: beat.bar)
                    let changed = lastSignature != nil && lastSignature != signature
                    lastSignature = signature
                    context.draw(Text("\(beat.bar + 1)\(changed ? "  \(signature.label)" : "")").font(.system(size: 10, weight: .semibold)).foregroundStyle(changed ? Theme.amber : Theme.dim),
                                 at: CGPoint(x: x + 4, y: 11), anchor: .leading)
                }
            }
            PlayheadMarker(model: model, scale: scale)
        }
        .frame(height: rulerHeight)
        .background(Color(white: 0.14))
        .clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged(drag).onEnded { drag($0); grab = nil })
        .accessibilityElement()
        .accessibilityLabel("Song position")
        .accessibilityValue(clock(model.playhead))
        .accessibilityAdjustableAction { way in
            let bar = model.project.tempo.barBeat(at: model.playhead).bar
            model.seek(to: model.project.tempo.frame(bar: max(0, bar + (way == .increment ? 1 : -1))))
        }
    }

    private func drag(_ value: DragGesture.Value) {
        guard model.transport != .recording else { return }
        let at = model.project.tempo.nearestBeat(to: max(0, scale.frame(value.location.x)))
        if grab == nil {
            grab = .playhead
            if let loop = model.project.loop, loop.isOn {
                let a = abs(scale.x(loop.start) - value.startLocation.x), b = abs(scale.x(loop.end) - value.startLocation.x)
                if min(a, b) < 16 { grab = a < b ? .loopStart : .loopEnd }
            }
        }
        switch grab {
        case .loopStart: model.moveLoop(start: at)
        case .loopEnd: model.moveLoop(end: at)
        default: if at != model.playhead { model.seek(to: at) }
        }
    }
}

private struct PlayheadMarker: View {
    var model: StudioModel
    var scale: TimelineScale
    var body: some View {
        let x = scale.x(model.playhead)
        Path { p in p.move(to: CGPoint(x: x - 6, y: 15)); p.addLine(to: CGPoint(x: x + 7, y: 15)); p.addLine(to: CGPoint(x: x + 0.75, y: 26)) }
            .fill(model.transport == .recording ? Theme.red : .white)
            .allowsHitTesting(false)
    }
}

private struct LaneCanvas: View {
    var model: StudioModel
    var scale: TimelineScale

    var body: some View {
        // Read here, not inside the drawing closure, so changes redraw reliably.
        let project = model.project, waveforms = model.waveforms, live = model.liveTake, selected = model.selectedClip
        let selectedTrack = model.selectedTrack
        Canvas { context, size in
            let beats = scale.visibleBeats(project.tempo, width: size.width)
            for (row, track) in project.tracks.enumerated() {
                let lane = CGRect(x: 0, y: CGFloat(row) * laneHeight, width: size.width, height: laneHeight)
                context.fill(Path(lane), with: .color(track.id == selectedTrack ? Color(white: 0.15) : Theme.lane))
                context.fill(Path(CGRect(x: 0, y: lane.maxY - 1, width: size.width, height: 1)), with: .color(.black))
            }
            for (x, _, isBar) in beats {
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(isBar ? 0.13 : 0.05)))
            }
            for (row, track) in project.tracks.enumerated() {
                let top = CGFloat(row) * laneHeight
                let color = project.isAudible(track) ? Theme.track(track.color) : Color(white: 0.45)
                for clip in track.clips {
                    draw(clip, waveforms[clip.file], color: color, isSelected: clip.id == selected, top: top, size: size, in: context)
                }
                if let live, live.track == track.id { draw(live, top: top, size: size, in: context) }
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(_ clip: Clip, _ waveform: Waveform?, color: Color, isSelected: Bool, top: CGFloat, size: CGSize, in context: GraphicsContext) {
        let a = scale.x(clip.start), b = scale.x(clip.end)
        guard b > 0, a < size.width else { return }
        let box = CGRect(x: a, y: top + 3, width: max(b - a, 3), height: laneHeight - 7)
        let shape = Path(roundedRect: box, cornerRadius: 5)
        var inner = context
        inner.clip(to: shape)
        inner.fill(Path(box), with: .color(color.opacity(0.24)))
        inner.fill(Path(CGRect(x: box.minX, y: box.minY, width: box.width, height: 15)), with: .color(color.opacity(0.75)))
        inner.draw(Text(clip.name).font(.system(size: 10, weight: .bold)).foregroundStyle(.black), at: CGPoint(x: max(box.minX, 0) + 6, y: box.minY + 7.5), anchor: .leading)
        if let waveform {
            let from = max(0, box.minX), to = min(size.width, box.maxX)
            inner.fill(wave(from: from, to: to, mid: box.minY + 15 + (box.height - 15) / 2, half: (box.height - 19) / 2) { x in
                let f = Double(scale.frame(x) - clip.start + clip.sourceOffset)
                return waveform.peak(from: f, to: f + scale.framesPerPoint)
            }, with: .color(color))
        }
        context.stroke(shape, with: .color(isSelected ? .white : .black.opacity(0.6)), lineWidth: isSelected ? 2 : 1)
    }

    private func draw(_ take: StudioModel.LiveTake, top: CGFloat, size: CGSize, in context: GraphicsContext) {
        guard let fileStart = take.fileStart else { return }
        let end = min(fileStart + Int64(Double(take.peaks) * take.framesPerPeak), take.end ?? .max)
        let a = scale.x(max(take.start, fileStart)), b = scale.x(end)
        guard b > a else { return }
        let box = CGRect(x: a, y: top + 3, width: b - a, height: laneHeight - 7)
        context.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(Theme.red.opacity(0.3)))
        let stretch = Double(Waveform.baseBin) / take.framesPerPeak
        context.fill(wave(from: max(0, a), to: min(size.width, b), mid: box.midY, half: box.height / 2 - 2) { x in
            let f = Double(scale.frame(x) - fileStart) * stretch
            return take.waveform.peak(from: f, to: f + scale.framesPerPoint * stretch)
        }, with: .color(Theme.red))
    }

    private func wave(from: CGFloat, to: CGFloat, mid: CGFloat, half: CGFloat, peak: (CGFloat) -> Peak) -> Path {
        var path = Path()
        var x = from.rounded(.down)
        while x < to {
            let p = peak(x)
            let high = CGFloat(min(p.high, 1)) * half, low = CGFloat(max(p.low, -1)) * half
            path.addRect(CGRect(x: x, y: mid - high - 0.5, width: 1, height: high - low + 1))
            x += 1
        }
        return path
    }
}

private struct TrackHeader: View {
    var model: StudioModel
    var track: Track
    @State private var isRenaming = false
    @State private var isDeleting = false
    @State private var name = ""

    private var isSelected: Bool { model.selectedTrack == track.id }

    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(Theme.track(track.color)).frame(width: isSelected ? 7 : 4)
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Menu {
                        Button("Rename", systemImage: "pencil") { name = track.name; isRenaming = true }
                        Button("Delete track", systemImage: "trash", role: .destructive) { isDeleting = true }
                    } label: {
                        Text(track.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.65)
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(Rectangle())
                    }
                    .disabled(model.transport == .recording)
                    Button("M") { model.edit { p in if let t = p.trackIndex(track.id) { p.tracks[t].isMuted.toggle() } } }
                        .buttonStyle(PadButtonStyle(lit: track.isMuted ? Theme.blue : nil, width: 28, height: 26))
                        .accessibilityLabel("Mute \(track.name)")
                    Button("S") { model.edit { p in if let t = p.trackIndex(track.id) { p.tracks[t].isSoloed.toggle() } } }
                        .buttonStyle(PadButtonStyle(lit: track.isSoloed ? Theme.amber : nil, width: 28, height: 26))
                        .accessibilityLabel("Solo \(track.name)")
                }
                TrackFader(model: model, track: track)
            }
            Knob(title: "Pan for \(track.name)", value: track.pan, range: -1...1, reset: 0, label: panLabel) { value in
                model.edit("pan \(track.id)") { p in
                    // A small notch makes center easy to find.
                    if let t = p.trackIndex(track.id) { p.tracks[t].pan = abs(value) < 0.05 ? 0 : value }
                }
            } onEnd: { model.endGesture() }
        }
        .padding(.trailing, 4)
        .frame(height: laneHeight)
        .background(isSelected ? AnyShapeStyle(Color(white: 0.25)) : AnyShapeStyle(Theme.panel))
        .overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { if model.transport != .recording { model.selectedTrack = track.id } }
        .alert("Rename track", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let new = name.trimmingCharacters(in: .whitespaces)
                if !new.isEmpty { model.edit { p in if let t = p.trackIndex(track.id) { p.tracks[t].name = new } } }
            }
        }
        .confirmationDialog("Delete “\(track.name)”? You can undo this.", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete track", role: .destructive) { model.deleteTrack(track.id) }
        }
    }

    private func panLabel(_ pan: Float) -> String {
        let n = Int((abs(pan) * 100).rounded())
        return n == 0 ? "Center" : "\(pan < 0 ? "L" : "R")\(n)"
    }
}

/// Split out so that moving level meters redraw only the fader, not the whole header.
private struct TrackFader: View {
    var model: StudioModel
    var track: Track

    var body: some View {
        let isLive = model.liveTake?.track == track.id
        let mic = StereoLevel(left: model.inputLevel, right: model.inputLevel)
        Fader(title: "Volume for \(track.name)", gain: track.volume, level: isLive ? mic : model.levels[track.id] ?? .zero) { gain in
            model.edit("volume \(track.id)") { p in if let t = p.trackIndex(track.id) { p.tracks[t].volume = gain } }
        } onEnd: { model.endGesture() }
    }
}
