import StudioCore
import SwiftUI

private let headerWidth: CGFloat = 200
private let laneHeight: CGFloat = 63
private let newTrackHeight: CGFloat = 44
private let rulerHeight: CGFloat = 25
/// Room before bar 1, so the playhead isn't cut off there.
private let leadIn: CGFloat = 8

/// The song laid out left to right. Only what's on screen is drawn, so length doesn't slow it down.
struct SongTimeline: View {
    var model: StudioModel
    var onImport: () -> Void

    @State private var scrollX: CGFloat = 0
    @State private var scroll = ScrollPosition(edge: .leading)
    @State private var pointsPerSecond: CGFloat = 48
    @State private var zoomStart: (scale: CGFloat, time: CGFloat, x: CGFloat)?
    @State private var width: CGFloat = 600
    @State private var viewHeight: CGFloat = 300
    /// Rows outside this range aren't drawn.
    @State private var visibleRows = 0..<8

    private var scale: TimelineScale { TimelineScale(pointsPerSecond: pointsPerSecond, scrollX: scrollX) }

    private var contentWidth: CGFloat {
        let end = max(model.project.end, model.reach) + frames(seconds: 60)
        return leadIn + CGFloat(seconds(frames: end)) * pointsPerSecond
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text("\(model.project.tracks.count) track\(model.project.tracks.count == 1 ? "" : "s")")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
                    Spacer()
                    Menu {
                        Button("New track", systemImage: "plus", action: model.addTrack)
                        Button("Import audio", systemImage: "square.and.arrow.down", action: onImport)
                    } label: {
                        Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                            .frame(width: 44, height: rulerHeight).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Add track")
                    .disabled(model.transport == .recording)
                }
                .padding(.leading, 12)
                .frame(width: headerWidth, height: rulerHeight)
                .background(Theme.surface, ignoresSafeAreaEdges: .leading)
                .overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: 1).ignoresSafeArea(edges: .leading) }
                Ruler(model: model, scale: scale)
            }
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(model.project.tracks) { track in TrackHeader(model: model, track: track) }
                        if model.project.canAddTrack {
                            Button(action: model.addTrack) {
                                Label("New track", systemImage: "plus").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                                    .padding(.leading, 12).frame(maxWidth: .infinity, minHeight: newTrackHeight, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(model.transport == .recording)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: headerWidth)
                    .frame(minHeight: lanesHeight, alignment: .top)
                    .background(Theme.surface, ignoresSafeAreaEdges: .leading)
                    lanes
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewHeight = $0 }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: Range<Int>.self) { geometry in
                let first = max(0, Int(geometry.contentOffset.y / laneHeight))
                return first..<first + Int(geometry.containerSize.height / laneHeight) + 3
            } action: { visibleRows = $1 }
        }
        .background(PlayheadWatcher(model: model, onMove: follow))
    }

    /// The grid always fills the screen, even with one track.
    private var lanesHeight: CGFloat { max(CGFloat(model.project.tracks.count) * laneHeight + newTrackHeight, viewHeight) }

    private var lanes: some View {
        let height = lanesHeight
        return ZStack(alignment: .topLeading) {
            LaneCanvas(model: model, scale: scale, rows: visibleRows).frame(height: height)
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
                Text("Press record to start a take, or use + to import a beat.")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondary).padding(.leading, 18).frame(height: laneHeight).allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clipped()
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let from = zoomStart ?? (pointsPerSecond, (scrollX + value.startLocation.x - leadIn) / pointsPerSecond, value.startLocation.x)
                zoomStart = from
                pointsPerSecond = min(max(from.scale * value.magnification, 4), 600)
                // Keep the spot under your fingers in place.
                scroll.scrollTo(x: max(0, from.time * pointsPerSecond + leadIn - from.x))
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
        guard model.transport != .recording else { return }
        guard model.project.tracks.indices.contains(row) else { model.selectedClip = nil; return }
        let track = model.project.tracks[row]
        let frame = frames(seconds: Double(max(0, point.x - leadIn) / pointsPerSecond))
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
    func x(_ frame: Int64) -> CGFloat { CGFloat(seconds(frames: frame)) * pointsPerSecond - scrollX + leadIn }
    func frame(_ x: CGFloat) -> Int64 { frames(seconds: Double((x + scrollX - leadIn) / pointsPerSecond)) }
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
            .frame(width: 1)
            .offset(x: x - 0.5)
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
                    context.fill(Path(CGRect(x: a, y: 0, width: b - a, height: 5)), with: .color(Theme.accent))
                    context.fill(Path(CGRect(x: a, y: 5, width: b - a, height: size.height)), with: .color(Theme.accent.opacity(0.08)))
                    // Handles, so it's clear the ends can be dragged.
                    for x in [a, b - 3] { context.fill(Path(roundedRect: CGRect(x: x, y: 0, width: 3, height: 12), cornerRadius: 1), with: .color(Theme.accent)) }
                }
                var lastSignature: TimeSignature?
                for (x, beat, isBar) in scale.visibleBeats(model.project.tempo, width: size.width) {
                    context.fill(Path(CGRect(x: x, y: isBar ? 9 : 19, width: 0.67, height: size.height)), with: .color(.white.opacity(isBar ? 0.28 : 0.14)))
                    guard isBar else { continue }
                    let signature = model.project.tempo.signature(atBar: beat.bar)
                    let changed = lastSignature != nil && lastSignature != signature
                    lastSignature = signature
                    var label = Text("\(beat.bar + 1)").foregroundStyle(Theme.secondary)
                    if changed { label = label + Text("  \(signature.label)").foregroundStyle(Theme.accent) }
                    context.draw(label.font(.system(size: 10, weight: .semibold).monospacedDigit()), at: CGPoint(x: x + 5, y: 14), anchor: .leading)
                }
            }
            PlayheadMarker(model: model, scale: scale)
        }
        .frame(height: rulerHeight)
        .background(Theme.laneAlternate)
        .overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: 1) }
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
        Path { p in
            p.addLines([CGPoint(x: x - 5, y: 8), CGPoint(x: x + 5, y: 8), CGPoint(x: x + 5, y: 14), CGPoint(x: x, y: 19), CGPoint(x: x - 5, y: 14)])
            p.closeSubpath()
            p.addRect(CGRect(x: x - 0.5, y: 18, width: 1, height: 8))
        }
            .fill(model.transport == .recording ? Theme.red : .white)
            .allowsHitTesting(false)
    }
}

private struct LaneCanvas: View {
    var model: StudioModel
    var scale: TimelineScale
    var rows: Range<Int>

    var body: some View {
        // Read here, not inside the drawing closure, so changes redraw reliably.
        let project = model.project, waveforms = model.waveforms, live = model.liveTake, selected = model.selectedClip
        let selectedTrack = model.selectedTrack
        Canvas { context, size in
            let beats = scale.visibleBeats(project.tempo, width: size.width)
            shadeBars(beats, size: size, in: context)
            for (x, _, isBar) in beats {
                context.fill(Path(CGRect(x: x, y: 0, width: 0.67, height: size.height)), with: .color(.white.opacity(isBar ? 0.08 : 0.03)))
            }
            for (row, track) in project.tracks.enumerated() where rows.contains(row) {
                let top = CGFloat(row) * laneHeight
                if track.id == selectedTrack {
                    context.fill(Path(CGRect(x: 0, y: top, width: size.width, height: laneHeight)), with: .color(.white.opacity(0.025)))
                }
                context.fill(Path(CGRect(x: 0, y: top + laneHeight - 1, width: size.width, height: 1)), with: .color(.black))
                let color = project.isAudible(track) ? Theme.track(track.color) : Theme.silenced
                for clip in track.clips {
                    draw(clip, waveforms[clip.file], color: color, isSelected: clip.id == selected, top: top, size: size, in: context)
                }
                if let live, live.track == track.id { draw(live, top: top, size: size, in: context) }
            }
        }
        .accessibilityHidden(true)
    }

    /// Alternating bars are a touch lighter, which makes long songs easier to read.
    private func shadeBars(_ beats: [(x: CGFloat, beat: GridBeat, isBar: Bool)], size: CGSize, in context: GraphicsContext) {
        let bars = beats.filter(\.isBar)
        guard bars.count > 1 else { return }
        let step = max(1, bars[1].beat.bar - bars[0].beat.bar)
        for (i, bar) in bars.enumerated() where (bar.beat.bar / step) % 2 == 0 {
            let end = i + 1 < bars.count ? bars[i + 1].x : size.width
            context.fill(Path(CGRect(x: bar.x, y: 0, width: end - bar.x, height: size.height)), with: .color(Theme.laneAlternate))
        }
        if let first = bars.first, first.x > 0, (first.beat.bar / step) % 2 == 1 {
            context.fill(Path(CGRect(x: 0, y: 0, width: first.x, height: size.height)), with: .color(Theme.laneAlternate))
        }
    }

    private func draw(_ clip: Clip, _ waveform: Waveform?, color: Color, isSelected: Bool, top: CGFloat, size: CGSize, in context: GraphicsContext) {
        let a = scale.x(clip.start), b = scale.x(clip.end)
        guard b > 0, a < size.width else { return }
        let box = CGRect(x: a, y: top + 1.5, width: max(b - a, 3), height: laneHeight - 4)
        let shape = Path(roundedRect: box, cornerRadius: 4)
        let strip: CGFloat = 13
        var inner = context
        inner.clip(to: shape)
        inner.fill(Path(box), with: .color(Theme.background))
        inner.fill(Path(box), with: .color(color.opacity(isSelected ? 0.34 : 0.25)))
        inner.fill(Path(CGRect(x: box.minX, y: box.minY, width: box.width, height: strip)), with: .color(color.opacity(isSelected ? 0.95 : 0.5)))
        inner.draw(Text(clip.name).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(isSelected ? Theme.background : Theme.text),
                   at: CGPoint(x: max(box.minX, 0) + 6, y: box.minY + strip / 2), anchor: .leading)
        if let waveform {
            drawWave(from: max(0, box.minX), to: min(size.width, box.maxX), mid: box.minY + strip + (box.height - strip) / 2, half: (box.height - strip) / 2 - 2,
                     color: color, in: inner) { x in
                let f = Double(scale.frame(x) - clip.start + clip.sourceOffset)
                return waveform.peak(from: f, to: f + scale.framesPerPoint * 0.5)
            }
        }
        context.stroke(Path(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3.5), with: .color(isSelected ? .white : .black.opacity(0.45)), lineWidth: isSelected ? 1.5 : 1)
    }

    private func draw(_ take: StudioModel.LiveTake, top: CGFloat, size: CGSize, in context: GraphicsContext) {
        guard let fileStart = take.fileStart else { return }
        let end = min(fileStart + Int64(Double(take.peaks) * take.framesPerPeak), take.end ?? .max)
        let a = scale.x(max(take.start, fileStart)), b = scale.x(end)
        guard b > a else { return }
        let box = CGRect(x: a, y: top + 1.5, width: b - a, height: laneHeight - 4)
        context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(Theme.red.opacity(0.22)))
        let stretch = Double(Waveform.baseBin) / take.framesPerPeak
        drawWave(from: max(0, a), to: min(size.width, b), mid: box.midY, half: box.height / 2 - 3, color: Theme.red, in: context) { x in
            let f = Double(scale.frame(x) - fileStart) * stretch
            return take.waveform.peak(from: f, to: f + scale.framesPerPoint * stretch * 0.5)
        }
    }

    /// Peaks in a softer shade with the average loudness solid inside them.
    private func drawWave(from: CGFloat, to: CGFloat, mid: CGFloat, half: CGFloat, color: Color, in context: GraphicsContext, peak: (CGFloat) -> Peak) {
        guard to > from else { return }
        let step: CGFloat = 0.5
        var top: [CGPoint] = [], bottom: [CGPoint] = [], innerTop: [CGPoint] = [], innerBottom: [CGPoint] = []
        // Columns stay on a fixed grid in the song, so the shape doesn't shimmer while scrolling.
        var x = ((from + scale.scrollX) / step).rounded(.down) * step - scale.scrollX
        while x <= to + step {
            let p = peak(x)
            let high = CGFloat(min(p.high, 1)) * half, low = CGFloat(max(p.low, -1)) * half, rms = CGFloat(min(p.rms, 1)) * half
            top.append(CGPoint(x: x, y: mid - high - 0.35)); bottom.append(CGPoint(x: x, y: mid - low + 0.35))
            innerTop.append(CGPoint(x: x, y: mid - min(rms, high))); innerBottom.append(CGPoint(x: x, y: mid + min(rms, -low)))
            x += step
        }
        var shape = Path()
        shape.addLines(top + bottom.reversed()); shape.closeSubpath()
        var body = Path()
        body.addLines(innerTop + innerBottom.reversed()); body.closeSubpath()
        context.fill(shape, with: .color(color.opacity(0.62)))
        context.fill(body, with: .color(color))
    }
}

private struct TrackHeader: View {
    var model: StudioModel
    var track: Track
    @State private var isRenaming = false
    @State private var isDeleting = false
    @State private var name = ""

    private var isSelected: Bool { model.selectedTrack == track.id }
    private var isRecording: Bool { model.transport == .recording }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Theme.track(track.color)).frame(width: 3)
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    nameMenu
                    Button("R") { model.selectedTrack = track.id }
                        .buttonStyle(TrackSwitchStyle(color: isSelected ? Theme.red : nil)).disabled(isRecording)
                        .accessibilityLabel("Record to \(track.name)").accessibilityAddTraits(isSelected ? .isSelected : [])
                    Button("M") { model.edit { p in if let t = p.trackIndex(track.id) { p.tracks[t].isMuted.toggle() } } }
                        .buttonStyle(TrackSwitchStyle(color: track.isMuted ? Theme.blue : nil))
                        .accessibilityLabel("Mute \(track.name)").accessibilityAddTraits(track.isMuted ? .isSelected : [])
                    Button("S") { model.edit { p in if let t = p.trackIndex(track.id) { p.tracks[t].isSoloed.toggle() } } }
                        .buttonStyle(TrackSwitchStyle(color: track.isSoloed ? Theme.yellow : nil))
                        .accessibilityLabel("Solo \(track.name)").accessibilityAddTraits(track.isSoloed ? .isSelected : [])
                }
                HStack(spacing: 6) {
                    Fader(title: "Volume for \(track.name)", gain: track.volume) { gain in
                        model.edit("volume \(track.id)") { p in if let t = p.trackIndex(track.id) { p.tracks[t].volume = gain } }
                    } onEnd: { model.endGesture() }
                    Knob(title: "Pan for \(track.name)", value: track.pan, range: -1...1, reset: 0, label: panLabel) { value in
                        model.edit("pan \(track.id)") { p in
                            // A small notch makes center easy to find.
                            if let t = p.trackIndex(track.id) { p.tracks[t].pan = abs(value) < 0.05 ? 0 : value }
                        }
                    } onEnd: { model.endGesture() }
                }
            }
            .padding(.leading, 9).padding(.trailing, 5)
            TrackMeter(model: model, track: track.id).frame(width: 7).padding(.vertical, 5).padding(.trailing, 4)
        }
        .frame(height: laneHeight - 1)
        .background(isSelected ? Theme.raised : Theme.surface, ignoresSafeAreaEdges: .leading)
        .padding(.bottom, 1)
        .background(Color.black, ignoresSafeAreaEdges: .leading)
        .contentShape(Rectangle())
        .onTapGesture { if !isRecording { model.selectedTrack = track.id } }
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

    private var nameMenu: some View {
        Menu {
            Button("Rename", systemImage: "pencil") { name = track.name; isRenaming = true }
            Button("Delete track", systemImage: "trash", role: .destructive) { isDeleting = true }
        } label: {
            Text(track.name).font(.system(size: 13, weight: .medium)).foregroundStyle(model.project.isAudible(track) ? Theme.text : Theme.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(Rectangle())
        }
        .disabled(isRecording)
        .accessibilityLabel("Options for \(track.name)")
    }

    private func panLabel(_ pan: Float) -> String {
        let n = Int((abs(pan) * 100).rounded())
        return n == 0 ? "Center" : "\(pan < 0 ? "L" : "R")\(n)"
    }
}

/// Split out so that moving meters redraw only themselves, not the whole header.
private struct TrackMeter: View {
    var model: StudioModel
    var track: UUID

    var body: some View {
        let isLive = model.liveTake?.track == track || (model.transport == .stopped && model.audio.isMonitoring && model.selectedTrack == track)
        Meter(level: isLive ? StereoLevel(left: model.inputLevel, right: model.inputLevel) : model.levels[track] ?? .zero)
    }
}
