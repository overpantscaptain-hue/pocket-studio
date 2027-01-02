import StudioCore
import SwiftUI

/// The track panel shows icons only, or every control when it's swiped open.
private let railWidth: CGFloat = 60
private let controlsWidth: CGFloat = 212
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
    /// Where the lanes are on the screen.
    @State private var lanesFrame = CGRect(x: 0, y: 0, width: 600, height: 300)
    private var width: CGFloat { lanesFrame.width }
    @State private var grab: Grab?
    @State private var viewHeight: CGFloat = 300
    /// Rows outside this range aren't drawn.
    @State private var visibleRows = 0..<8
    @AppStorage("showsTrackControls") private var showsControls = false
    /// How far a swipe has moved the panel's edge so far.
    @GestureState(resetTransaction: Transaction(animation: .snappy(duration: 0.25))) private var swipe: CGFloat = 0

    private var panelWidth: CGFloat { min(max((showsControls ? controlsWidth : railWidth) + swipe, railWidth), controlsWidth) }
    private var isOpen: Bool { panelWidth > (railWidth + controlsWidth) / 2 }

    private var scale: TimelineScale { TimelineScale(pointsPerSecond: pointsPerSecond, scrollX: scrollX) }

    private var contentWidth: CGFloat {
        let end = max(model.project.end, model.reach) + frames(seconds: 60)
        return leadIn + CGFloat(seconds(frames: end)) * pointsPerSecond
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 0) {
                    if isOpen {
                        Text(model.project.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
                    }
                    Menu {
                        Button("New track", systemImage: "plus", action: model.addTrack)
                        Button("Import audio", systemImage: "square.and.arrow.down", action: onImport)
                    } label: {
                        Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                            .frame(width: 30, height: rulerHeight).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Add track")
                    .disabled(model.transport == .recording)
                    Button { setControls(!showsControls) } label: {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.secondary)
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                            .frame(width: 30, height: rulerHeight).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showsControls ? "Hide track controls" : "Show track controls")
                }
                .frame(width: panelWidth, height: rulerHeight)
                .background(Theme.surface, ignoresSafeAreaEdges: .leading)
                .overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: 1).ignoresSafeArea(edges: .leading) }
                Ruler(model: model, scale: scale)
            }
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(model.project.tracks) { track in TrackHeader(model: model, track: track, isOpen: isOpen, width: panelWidth) }
                        if model.project.canAddTrack {
                            Button(action: model.addTrack) {
                                HStack(spacing: 8) {
                                    Image(systemName: "plus")
                                    if isOpen { Text("New track") }
                                }
                                .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                                .padding(.leading, isOpen ? 12 : 0)
                                .frame(maxWidth: .infinity, minHeight: newTrackHeight, alignment: isOpen ? .leading : .center).contentShape(Rectangle())
                            }
                            .accessibilityLabel("New track")
                            .buttonStyle(.plain).disabled(model.transport == .recording)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: panelWidth)
                    .frame(minHeight: lanesHeight, alignment: .top)
                    .background(Theme.surface, ignoresSafeAreaEdges: .leading)
                    .contentShape(Rectangle())
                    .simultaneousGesture(panelSwipe)
                    .zIndex(1)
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

    /// Swipe the track panel right to open it, left to tuck it away.
    private var panelSwipe: some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($swipe) { value, swipe, _ in if isPanelSwipe(value) { swipe = value.translation.width } }
            .onEnded { value in
                guard isPanelSwipe(value) else { return }
                let travel = value.predictedEndTranslation.width
                if abs(travel) > 40 { setControls(travel > 0) }
            }
    }

    private func isPanelSwipe(_ value: DragGesture.Value) -> Bool {
        // The open panel's lower half holds the faders and pan knobs, which are dragged sideways too.
        if showsControls, Int(value.startLocation.y / laneHeight) < model.project.tracks.count,
           value.startLocation.y.truncatingRemainder(dividingBy: laneHeight) > laneHeight / 2 - 2 { return false }
        return abs(value.translation.width) > abs(value.translation.height)
    }

    private func setControls(_ shown: Bool) { withAnimation(.snappy(duration: 0.25)) { showsControls = shown } }

    /// A clip being dragged, as it was when the finger went down.
    private struct Grab {
        var part: ClipPart
        var clip: Clip
        var row: Int
        var scrollX: CGFloat
        var moved = CGSize.zero
        var at: CGPoint?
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
                    .overlay(alignment: .topLeading) { handles }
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
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { lanesFrame = $0 }
        .clipped()
        .onChange(of: scrollX) { if grab != nil { showDrag() } }
        .sensoryFeedback(.selection, trigger: draggedEdges)
    }

    /// Changes each time a dragged clip lands on another grid line, which you feel as a tick.
    private var draggedEdges: [Int64]? {
        guard grab != nil, model.snap != .off, let at = model.project.clip(model.selectedClip) else { return nil }
        let clip = model.project.tracks[at.track].clips[at.clip]
        return [clip.start, clip.end]
    }

    // MARK: Dragging clips

    @ViewBuilder private var handles: some View {
        if model.transport != .recording, let at = model.project.clip(model.selectedClip) {
            let clip = model.project.tracks[at.track].clips[at.clip]
            ClipHandles(clip: clip, pointsPerSecond: pointsPerSecond, height: laneHeight - 4, active: grab?.part) { x in
                model.seek(to: model.snapped(clip.start + frames(seconds: Double(x / pointsPerSecond))))
            } onBegin: { touch in
                let width = { (length: Int64) in CGFloat(seconds(frames: length)) * pointsPerSecond }
                let inClip = CGPoint(x: touch.x - lanesFrame.minX - scale.x(clip.start), y: touch.y - lanesFrame.minY - CGFloat(at.track) * laneHeight - 1.5)
                let part = ClipPart(at: inClip, width: width(clip.length), fadeIn: width(clip.fadeIn), fadeOut: width(clip.fadeOut))
                grab = Grab(part: part, clip: clip, row: at.track, scrollX: scrollX)
                model.beginClipDrag()
                if part != .fadeIn, part != .fadeOut { scrollAtEdges() }
            } onMove: { moved, place in
                grab?.moved = moved; grab?.at = place
                showDrag()
            } onEnd: {
                grab = nil
                model.endClipDrag()
            } onStep: { part, way in
                model.edit("step \(clip.id)") { change(&$0, clip, part, by: way * frames(seconds: part == .body ? 0.5 : 0.1), row: nil, snap: .off) }
            }
            .offset(x: leadIn + CGFloat(seconds(frames: clip.start)) * pointsPerSecond - ClipPart.reach, y: CGFloat(at.track) * laneHeight + 1.5)
        }
    }

    private func showDrag() {
        guard let grab else { return }
        let moved = frames(seconds: Double((grab.moved.width + scrollX - grab.scrollX) / pointsPerSecond))
        let row = grab.row + Int((grab.moved.height / laneHeight).rounded())
        model.dragClip { change(&$0, grab.clip, grab.part, by: moved, row: row, snap: model.snap) }
    }

    private func change(_ project: inout Project, _ clip: Clip, _ part: ClipPart, by moved: Int64, row: Int?, snap: Snap) {
        switch part {
        case .body: project.move(clip.id, to: clip.start + moved, track: row, snap: snap)
        case .start: project.trimStart(clip.id, to: clip.start + moved, snap: snap)
        case .end: project.trimEnd(clip.id, to: clip.end + moved, snap: snap, sourceLength: model.sourceLength(clip))
        case .fadeIn: project.setFade(clip.id, fadeIn: clip.fadeIn + moved)
        case .fadeOut: project.setFade(clip.id, fadeOut: clip.fadeOut - moved)
        }
    }

    /// Holding a clip near either side keeps the song scrolling that way.
    private func scrollAtEdges() {
        Task { @MainActor in
            while let now = grab {
                if let x = now.at?.x {
                    let left = lanesFrame.minX + 40 - x, right = x - (lanesFrame.maxX - 70)
                    // Only toward the side you're dragging to, so picking a clip up near the edge doesn't move the song.
                    if right > 0, now.moved.width > 8 { scroll.scrollTo(x: scrollX + min(right / 5, 12)) }
                    if left > 0, now.moved.width < -8, scrollX > 0 { scroll.scrollTo(x: max(0, scrollX - min(left / 5, 12))) }
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private var zoom: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard grab == nil else { return }
                let from = zoomStart ?? (pointsPerSecond, (scrollX + value.startLocation.x - leadIn) / pointsPerSecond, value.startLocation.x)
                zoomStart = from
                pointsPerSecond = min(max(from.scale * value.magnification, 4), 600)
                // Keep the spot under your fingers in place.
                scroll.scrollTo(x: max(0, from.time * pointsPerSecond + leadIn - from.x))
            }
            .onEnded { _ in zoomStart = nil }
    }

    private func follow() {
        guard model.transport != .stopped, zoomStart == nil, grab == nil else { return }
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
        if hit == nil, model.selectedClip == nil { model.seek(to: model.snapped(frame)) }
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
        let at = model.snapped(max(0, scale.frame(value.location.x)))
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
                let colors = Theme.clip(track.color, isAudible: project.isAudible(track))
                // In layers, so that where two clips crossfade you can see both.
                let shown = track.clips.indices.filter { scale.x(track.clips[$0].end) > 0 && scale.x(track.clips[$0].start) < size.width }
                for i in shown { drawBody(track.clips[i], colors: colors, isSelected: track.clips[i].id == selected, top: top, in: context) }
                for i in shown {
                    drawSound(track.clips[i], fades: track.fades(at: i), waveforms[track.clips[i].file], colors: colors, isSelected: track.clips[i].id == selected, top: top, size: size, in: context)
                }
                for i in shown { drawFrame(track.clips[i], colors: colors, isSelected: track.clips[i].id == selected, top: top, in: context) }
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

    private static let strip: CGFloat = 13

    private func box(_ clip: Clip, top: CGFloat) -> CGRect {
        let a = scale.x(clip.start)
        return CGRect(x: a, y: top + 1.5, width: max(scale.x(clip.end) - a, 3), height: laneHeight - 4)
    }

    private func drawBody(_ clip: Clip, colors: ClipColors, isSelected: Bool, top: CGFloat, in context: GraphicsContext) {
        context.fill(Path(roundedRect: box(clip, top: top), cornerRadius: 5), with: .color(isSelected ? colors.selectedBody : colors.body))
    }

    private func drawSound(_ clip: Clip, fades: (fadeIn: Int64, fadeOut: Int64), _ waveform: Waveform?, colors: ClipColors, isSelected: Bool,
                           top: CGFloat, size: CGSize, in context: GraphicsContext) {
        let box = box(clip, top: top), strip = Self.strip
        let mid = box.minY + strip + (box.height - strip) / 2, half = (box.height - strip) / 2 - 2
        var inner = context
        inner.clip(to: Path(roundedRect: box, cornerRadius: 5))
        // Half-level guides and a center line, so loudness can be judged by eye.
        for y in [mid - half / 2, mid + half / 2] {
            inner.fill(Path(CGRect(x: box.minX, y: y, width: box.width, height: 0.5)), with: .color(.black.opacity(0.18)))
        }
        inner.fill(Path(CGRect(x: box.minX, y: mid - 0.25, width: box.width, height: 0.5)), with: .color((isSelected ? .white : colors.wave).opacity(0.5)))
        // How loud the clip is at a place in the song, once its volume and fades are counted.
        func gain(_ frame: Int64) -> Float {
            var g = clip.gain
            if fades.fadeIn > 0, frame < clip.start + fades.fadeIn { g *= fadeGain(Float(frame - clip.start) / Float(fades.fadeIn)) }
            if fades.fadeOut > 0, frame > clip.end - fades.fadeOut { g *= fadeGain(Float(clip.end - frame) / Float(fades.fadeOut)) }
            return g
        }
        if let waveform {
            drawWave(from: max(0, box.minX), to: min(size.width, box.maxX), mid: mid, half: half, wave: isSelected ? .white.opacity(0.7) : colors.wave.opacity(0.75),
                     loud: isSelected ? .white : colors.loud, marksClipping: clip.isTake, in: inner) { x in
                let frame = scale.frame(x)
                let f = Double(frame - clip.start + clip.sourceOffset)
                return (waveform.peak(from: f, to: f + scale.framesPerPoint * 0.5), gain(frame))
            }
        }
        drawFade(from: box.minX, to: scale.x(clip.start + fades.fadeIn), in: box, context: inner)
        drawFade(from: box.maxX, to: scale.x(clip.end - fades.fadeOut), in: box, context: inner)
    }

    /// The fade's curve, with the part it takes away shaded.
    private func drawFade(from quiet: CGFloat, to full: CGFloat, in box: CGRect, context: GraphicsContext) {
        guard abs(full - quiet) > 3 else { return }
        let steps = 24
        let curve = (0...steps).map { i -> CGPoint in
            let t = CGFloat(i) / CGFloat(steps)
            return CGPoint(x: quiet + (full - quiet) * t, y: box.maxY - (box.height - 1) * CGFloat(fadeGain(Float(t))))
        }
        var shade = Path()
        shade.addLines(curve + [CGPoint(x: quiet, y: box.minY)]); shade.closeSubpath()
        context.fill(shade, with: .color(.black.opacity(0.3)))
        var line = Path()
        line.addLines(curve)
        context.stroke(line, with: .color(.white.opacity(0.75)), lineWidth: 1)
    }

    private static func caption(_ clip: Clip) -> String {
        [clip.name, clip.takes.count > 1 ? "take \(clip.take + 1)" : nil, clip.isReversed ? "reversed" : nil,
         clip.semitones == 0 ? nil : Varispeed.label(clip.semitones)].compactMap { $0 }.joined(separator: " · ")
    }

    private func drawFrame(_ clip: Clip, colors: ClipColors, isSelected: Bool, top: CGFloat, in context: GraphicsContext) {
        let box = box(clip, top: top)
        var inner = context
        inner.clip(to: Path(roundedRect: box, cornerRadius: 5))
        // The fade dot takes the corner while the clip is selected.
        let indent: CGFloat = isSelected && box.width >= 64 ? 20 : 7
        inner.draw(Text(Self.caption(clip)).font(.system(size: 10, weight: .semibold)).foregroundStyle(isSelected ? .white : colors.loud),
                   at: CGPoint(x: max(box.minX + indent, 7), y: box.minY + Self.strip / 2 + 1), anchor: .leading)
        context.stroke(Path(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 4.5), with: .color(isSelected ? .white.opacity(0.9) : .black.opacity(0.35)), lineWidth: 1)
    }

    private func draw(_ take: StudioModel.LiveTake, top: CGFloat, size: CGSize, in context: GraphicsContext) {
        guard var fileStart = take.fileStart else { return }
        let recorded = Int64(Double(take.peaks) * take.framesPerPeak)
        var pass: Int64?
        if let loop = take.loop {
            // Show only the pass being played now.
            let n = max(0, (fileStart + recorded - loop.lowerBound) / Int64(loop.count))
            fileStart -= n * Int64(loop.count)
            pass = n + 1
        }
        let end = min(fileStart + recorded, take.end ?? .max)
        let a = scale.x(max(take.start, fileStart)), b = scale.x(end)
        guard b > a else { return }
        let box = CGRect(x: a, y: top + 1.5, width: b - a, height: laneHeight - 4)
        context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(Theme.red.opacity(0.22)))
        if let pass {
            context.draw(Text("Take \(pass)").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.text), at: CGPoint(x: max(a, 0) + 7, y: box.minY + 8), anchor: .leading)
        }
        let stretch = Double(Waveform.baseBin) / take.framesPerPeak
        drawWave(from: max(0, a), to: min(size.width, b), mid: box.midY, half: box.height / 2 - 3, wave: Theme.red.opacity(0.62), loud: Theme.red, marksClipping: true, in: context) { x in
            let f = Double(scale.frame(x) - fileStart) * stretch
            return (take.waveform.peak(from: f, to: f + scale.framesPerPoint * stretch * 0.5), 1)
        }
    }

    /// Peaks in a softer shade with the average loudness solid inside them. `peak` also says how much to scale them by.
    private func drawWave(from: CGFloat, to: CGFloat, mid: CGFloat, half: CGFloat, wave: Color, loud: Color, marksClipping: Bool,
                          in context: GraphicsContext, peak: (CGFloat) -> (Peak, Float)) {
        guard to > from else { return }
        let step: CGFloat = 0.5
        var clipped = Path()
        var top: [CGPoint] = [], bottom: [CGPoint] = [], innerTop: [CGPoint] = [], innerBottom: [CGPoint] = []
        // Columns stay on a fixed grid in the song, so the shape doesn't shimmer while scrolling.
        var x = ((from + scale.scrollX) / step).rounded(.down) * step - scale.scrollX
        while x <= to + step {
            let (p, gain) = peak(x)
            let high = CGFloat(min(p.high * gain, 1)) * half, low = CGFloat(max(p.low * gain, -1)) * half, rms = CGFloat(min(p.rms * gain, 1)) * half
            top.append(CGPoint(x: x, y: mid - high - 0.35)); bottom.append(CGPoint(x: x, y: mid - low + 0.35))
            if marksClipping, p.isClipped { clipped.addRect(CGRect(x: x - 0.25, y: mid - half, width: 1, height: half * 2)) }
            innerTop.append(CGPoint(x: x, y: mid - min(rms, high))); innerBottom.append(CGPoint(x: x, y: mid + min(rms, -low)))
            x += step
        }
        var shape = Path()
        shape.addLines(top + bottom.reversed()); shape.closeSubpath()
        var body = Path()
        body.addLines(innerTop + innerBottom.reversed()); body.closeSubpath()
        context.fill(shape, with: .color(wave))
        context.fill(body, with: .color(loud))
        // Where a take was recorded too loud.
        if !clipped.isEmpty { context.fill(clipped, with: .color(Color(hex: 0xFF4B4B))) }
    }
}

private struct TrackHeader: View {
    var model: StudioModel
    var track: Track
    var isOpen: Bool
    var width: CGFloat
    @State private var isRenaming = false
    @State private var isDeleting = false
    @State private var name = ""

    private var isSelected: Bool { model.selectedTrack == track.id }
    private var isRecording: Bool { model.transport == .recording }

    var body: some View {
        Group {
            if isOpen { controls.frame(width: controlsWidth) } else { summary }
        }
        .frame(width: width, height: laneHeight - 1, alignment: .leading)
        .background(isSelected ? Theme.raised : Theme.surface, ignoresSafeAreaEdges: .leading)
        .padding(.bottom, 1)
        .background(Color.black, ignoresSafeAreaEdges: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .alert("Rename track", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let new = name.trimmingCharacters(in: .whitespaces)
                if !new.isEmpty { change { $0.name = new } }
            }
        }
        .confirmationDialog("Delete “\(track.name)”? You can undo this.", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete track", role: .destructive) { model.deleteTrack(track.id) }
        }
    }

    private func select() { if !isRecording { model.selectedTrack = track.id } }

    private func change(_ edit: @escaping (inout Track) -> Void) {
        model.editTrack(track.id, nil, edit)
    }

    /// Icons only: tap to pick the track, hold for its options.
    private var summary: some View {
        HStack(spacing: 0) {
            VStack(spacing: 4) {
                Image(systemName: TrackIcon(track).symbol).font(.system(size: 19, weight: .medium))
                    .foregroundStyle(model.project.isAudible(track) ? Theme.track(track.color) : Theme.silenced)
                    .frame(height: 24)
                Text(track.name).font(.system(size: 9, weight: .medium)).foregroundStyle(isSelected ? Theme.text : Theme.secondary)
                    // Names often differ only at the end, like "Acoustic L" and "Acoustic R".
                    .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
            }
            .padding(.leading, 3).padding(.trailing, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                if isSelected { Circle().fill(Theme.red).frame(width: 6, height: 6).padding(.top, 6).padding(.trailing, 3) }
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 2) {
                    if track.isMuted { badge("M", Theme.blue) }
                    if track.isSoloed { badge("S", Theme.yellow) }
                    if track.frozen != nil { badge("FX", Theme.ice) } else if track.effects.contains(where: \.isOn) { badge("FX", Theme.accent) }
                }
                .padding(.top, 2).padding(.leading, 1)
            }
            TrackMeter(model: model, track: track.id).frame(width: 5).padding(.vertical, 5).padding(.trailing, 3)
        }
        .contentShape(Rectangle())
        .contextMenu {
            if !isRecording {
                Button(track.isMuted ? "Unmute" : "Mute", systemImage: "speaker.slash") { change { $0.isMuted.toggle() } }
                Button(track.isSoloed ? "Turn off solo" : "Solo", systemImage: "headphones") { change { $0.isSoloed.toggle() } }
                options
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Record to \(track.name)")
        .accessibilityValue([track.isMuted ? "Muted" : nil, track.isSoloed ? "Soloed" : nil, track.frozen == nil ? nil : "Frozen"].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, select)
    }

    private func badge(_ letter: String, _ color: Color) -> some View {
        Text(letter).font(.system(size: letter.count > 1 ? 7 : 8, weight: .heavy)).foregroundStyle(Theme.background)
            .frame(width: letter.count > 1 ? 14 : 12, height: 10).background(color, in: .rect(cornerRadius: 2.5))
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Theme.track(track.color)).frame(width: 3)
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    nameMenu
                    Button("R") { model.selectedTrack = track.id }
                        .buttonStyle(TrackSwitchStyle(color: isSelected ? Theme.red : nil)).disabled(isRecording)
                        .accessibilityLabel("Record to \(track.name)").accessibilityAddTraits(isSelected ? .isSelected : [])
                    Button("M") { change { $0.isMuted.toggle() } }
                        .buttonStyle(TrackSwitchStyle(color: track.isMuted ? Theme.blue : nil))
                        .accessibilityLabel("Mute \(track.name)").accessibilityAddTraits(track.isMuted ? .isSelected : [])
                    Button("S") { change { $0.isSoloed.toggle() } }
                        .buttonStyle(TrackSwitchStyle(color: track.isSoloed ? Theme.yellow : nil))
                        .accessibilityLabel("Solo \(track.name)").accessibilityAddTraits(track.isSoloed ? .isSelected : [])
                }
                HStack(spacing: 6) {
                    Fader(title: "Volume for \(track.name)", gain: track.volume) { gain in
                        model.editTrack(track.id, "volume \(track.id)") { $0.volume = gain }
                    } onEnd: { model.endGesture() }
                    Knob(title: "Pan for \(track.name)", value: track.pan, range: -1...1, reset: 0, label: panLabel) { value in
                        model.editTrack(track.id, "pan \(track.id)") { $0.pan = value }
                    } onEnd: { model.endGesture() }
                    Button("FX") { model.openEffects(on: track.id) }
                        .buttonStyle(TrackSwitchStyle(color: track.frozen != nil ? Theme.ice : track.effects.contains(where: \.isOn) ? Theme.accent : nil)).disabled(isRecording)
                        .accessibilityLabel("Effects on \(track.name)")
                }
            }
            .padding(.leading, 9).padding(.trailing, 5)
            TrackMeter(model: model, track: track.id).frame(width: 7).padding(.vertical, 5).padding(.trailing, 4)
        }
    }

    private var nameMenu: some View {
        Menu {
            options
        } label: {
            Text(track.name).font(.system(size: 13, weight: .medium)).foregroundStyle(model.project.isAudible(track) ? Theme.text : Theme.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(Rectangle())
        }
        .disabled(isRecording)
        .accessibilityLabel("Options for \(track.name)")
    }

    @ViewBuilder private var options: some View {
        Button("Effects", systemImage: "dial.medium") { model.openEffects(on: track.id) }
        if track.frozen != nil || (!track.effects.isEmpty && !track.clips.isEmpty) {
            Button(track.frozen == nil ? "Freeze" : "Unfreeze", systemImage: "snowflake") { model.toggleFreeze(track.id) }
        }
        Button("Rename", systemImage: "pencil") { name = track.name; isRenaming = true }
        Picker("Change icon", systemImage: TrackIcon(track).symbol, selection: Binding(get: { TrackIcon(track) }, set: { new in change { $0.icon = new.rawValue } })) {
            ForEach(TrackIcon.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol) }
        }
        .pickerStyle(.menu)
        Button("Delete track", systemImage: "trash", role: .destructive) { isDeleting = true }
    }
}

/// Split out so that moving meters redraw only themselves, not the whole header.
struct TrackMeter: View {
    var model: StudioModel
    var track: UUID

    var body: some View {
        let isLive = model.liveTake?.track == track || (model.transport == .stopped && model.audio.isMonitoring && model.selectedTrack == track)
        Meter(level: isLive ? StereoLevel(left: model.inputLevel, right: model.inputLevel) : model.levels[track] ?? .zero)
    }
}
