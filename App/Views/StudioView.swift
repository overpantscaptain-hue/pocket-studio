import StudioCore
import SwiftUI
import UniformTypeIdentifiers

struct StudioView: View {
    typealias Panel = StudioModel.Panel

    @Bindable var model: StudioModel
    var onClose: () async -> Void

    @State private var isImporting = false
    @State private var isClosing = false

    private var showsDock: Bool { model.selectedClip != nil && model.transport != .recording && !model.isMixing }

    var body: some View {
        VStack(spacing: 0) {
            TransportBar(model: model, panel: model.panel, onPanel: toggle, onImport: { isImporting = true }) {
                guard !isClosing else { return }
                isClosing = true
                model.panel = nil
                Task { await onClose() }
            }
            ZStack(alignment: .trailing) {
                VStack(spacing: 0) {
                    SongTimeline(model: model) { isImporting = true }
                        .ignoresSafeArea(.container, edges: [.trailing, .bottom])
                    if showsDock { ClipDock(model: model).transition(.move(edge: .bottom)) }
                }
                // Kept over the song instead of in its place, so the song stays scrolled where it was.
                .accessibilityHidden(model.isMixing)
                if model.isMixing {
                    Mixer(model: model).padding(.trailing, model.panel == nil ? 0 : sidePanelWidth)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let panel = model.panel { sidePanel(panel).transition(.move(edge: .trailing)) }
            }
        }
        .animation(.snappy(duration: 0.22), value: showsDock)
        .animation(.snappy(duration: 0.24), value: model.panel)
        .animation(.snappy(duration: 0.24), value: model.isMixing)
        .background(Theme.lane, ignoresSafeAreaEdges: .all)
        .overlay {
            if let busy = model.busy {
                HStack(spacing: 10) { ProgressView(); Text(busy).font(.system(size: 13, weight: .medium)) }
                    .foregroundStyle(Theme.text).padding(.horizontal, 18).padding(.vertical, 14)
                    .background(Theme.raised, in: .rect(cornerRadius: 9)).shadow(color: .black.opacity(0.5), radius: 20)
            }
        }
        .onAppear { model.appear() }
        .onChange(of: model.transport) { if model.transport == .recording { model.panel = nil } }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): Task { await model.importAudio(url) }
            case .failure(let error): model.problem = error.localizedDescription
            }
        }
        .problemAlert($model.problem)
        .persistentSystemOverlays(.hidden)
    }

    private func toggle(_ new: Panel) {
        if new == .tuner { model.stop() }
        model.panel = model.panel == new ? nil : new
    }

    @ViewBuilder private func sidePanel(_ panel: Panel) -> some View {
        let close = { model.panel = nil }
        switch panel {
        case .tempo: TempoPanel(model: model, onClose: close)
        case .tuner: TunerPanel(audio: model.audio, onClose: close)
        case .sound: SoundPanel(model: model, onClose: close)
        case .export: ExportPanel(model: model, onClose: close)
        case .effects(let track): EffectsPanel(model: model, track: track, onClose: close)
        }
    }
}

private struct TransportBar: View {
    var model: StudioModel
    var panel: StudioView.Panel?
    var onPanel: (StudioView.Panel) -> Void
    var onImport: () -> Void
    var onClose: () -> Void

    private var isRecording: Bool { model.transport == .recording }
    private var isStopped: Bool { model.transport == .stopped }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                Button("Songs", systemImage: "chevron.left", action: onClose).buttonStyle(ToolbarIconStyle(width: 30))
                Button("Undo", systemImage: "arrow.uturn.backward", action: model.undo).buttonStyle(ToolbarIconStyle()).disabled(!model.canUndo || isRecording)
                Button("Redo", systemImage: "arrow.uturn.forward", action: model.redo).buttonStyle(ToolbarIconStyle()).disabled(!model.canRedo || isRecording)
            }
            transport
            PositionDisplay(model: model, isOpen: panel == .tempo) { onPanel(.tempo) }
            // Left out on small phones, where there's no room for it.
            ViewThatFits(in: .horizontal) {
                MasterMeter(model: model).frame(minWidth: 70, idealWidth: 70, maxWidth: 150)
                Color.clear.frame(width: 0, height: 1)
            }
            .frame(maxWidth: .infinity)
            HStack(spacing: 0) {
                Button("Metronome", systemImage: "metronome", action: model.toggleMetronome).buttonStyle(ToolbarIconStyle(isOn: model.project.metronome))
                Button("Headphones and mic", systemImage: model.audio.output == .speaker ? "speaker.wave.2" : "headphones") { onPanel(.sound) }
                    .buttonStyle(ToolbarIconStyle(isOn: panel == .sound || model.audio.isMonitoring)).disabled(isRecording)
                Button("Mixer", systemImage: "slider.vertical.3") { model.isMixing.toggle() }.buttonStyle(ToolbarIconStyle(isOn: model.isMixing))
                Menu {
                    Button("Tuner", systemImage: "tuningfork") { onPanel(.tuner) }
                    Button("Import audio", systemImage: "square.and.arrow.down", action: onImport)
                    Button("Export song", systemImage: "square.and.arrow.up") { onPanel(.export) }
                    SnapPicker(model: model).pickerStyle(.menu)
                } label: { Image(systemName: "ellipsis") }
                    .buttonStyle(ToolbarIconStyle(isOn: panel == .export || panel == .tuner)).disabled(isRecording)
                    .accessibilityLabel("More")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 46)
        .background(Theme.surface, ignoresSafeAreaEdges: [.top, .horizontal])
        .overlay(alignment: .bottom) { Rectangle().fill(.black).frame(height: 1).ignoresSafeArea(edges: .horizontal) }
        .zIndex(1)
    }

    private var transport: some View {
        HStack(spacing: 1) {
            Button("Back to start", systemImage: "backward.end.fill", action: model.returnToStart)
                .buttonStyle(TransportStyle(tint: Theme.text.opacity(0.82))).disabled(isRecording)
            Button(isStopped ? "Play" : "Stop", systemImage: isStopped ? "play.fill" : "stop.fill", action: model.togglePlay)
                .buttonStyle(TransportStyle(fill: model.transport == .playing ? Color(hex: 0x2F6B50) : .clear))
            Button(isRecording ? "Stop recording" : "Record", systemImage: "circle.fill", action: model.toggleRecord)
                .buttonStyle(TransportStyle(tint: isRecording ? .white : Theme.red, fill: isRecording ? Theme.red : .clear))
            Button("Loop", systemImage: "repeat", action: model.toggleLoop)
                .buttonStyle(TransportStyle(tint: model.project.loop?.isOn == true ? Theme.accent : Theme.text.opacity(0.82))).disabled(isRecording)
        }
        .background {
            // Hairline gaps between segments come from the darker layer showing through.
            HStack(spacing: 1) { ForEach(0..<4) { _ in Theme.raised } }
                .background(.black.opacity(0.5)).frame(height: 32).clipShape(.rect(cornerRadius: 7))
        }
        .mask { RoundedRectangle(cornerRadius: 7).frame(height: 32) }
    }
}

private struct PositionDisplay: View {
    var model: StudioModel
    var isOpen: Bool
    var onTap: () -> Void

    var body: some View {
        let tempo = model.project.tempo
        let at = tempo.barBeat(at: model.playhead)
        let isRecording = model.transport == .recording
        Button(action: onTap) {
            HStack(spacing: 0) {
                cell(model.isCountingIn ? "Ready" : "\(at.bar + 1).\(at.beat + 1)", "BAR", width: 56, color: isRecording ? Theme.red : Theme.text)
                divider
                cell(clock(model.playhead, tenths: true), "TIME", width: 62, color: isRecording ? Theme.red : Theme.text)
                divider
                let isNormal = model.project.semitones == 0
                cell(tempo.bpm.formatted(.number.precision(.fractionLength(0...1))), isNormal ? "BPM" : "AT \(Int((model.project.rate * 100).rounded()))%",
                     width: isNormal ? 42 : 50, color: isNormal ? Theme.text : Theme.accent)
                divider
                cell(tempo.signature(atBar: at.bar).label, "SIG", width: 42)
            }
            .frame(height: 32)
            .background(Theme.well, in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isOpen ? Theme.accent.opacity(0.7) : Theme.hairline))
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Not .disabled: that would dim the numbers just when they matter most.
        .allowsHitTesting(!isRecording)
        .accessibilityLabel("Tempo and time signature")
        .accessibilityValue("Bar \(at.bar + 1), beat \(at.beat + 1), \(Int(tempo.bpm)) BPM, \(tempo.signature(atBar: at.bar).label)")
    }

    private var divider: some View { Rectangle().fill(Theme.hairline).frame(width: 1, height: 20) }

    private func cell(_ value: String, _ label: String, width: CGFloat, color: Color = Theme.text) -> some View {
        VStack(spacing: 1) {
            Text(value).font(.system(size: 15, weight: .semibold).monospacedDigit()).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.system(size: 8, weight: .semibold)).kerning(0.6).foregroundStyle(Theme.tertiary)
        }
        .frame(width: width)
    }
}

extension Snap {
    var title: String {
        switch self {
        case .bar: "Bar"
        case .beat: "Beat"
        case .half: "1/2 beat"
        case .quarter: "1/4 beat"
        case .off: "Off"
        }
    }
}

struct SnapPicker: View {
    @Bindable var model: StudioModel
    var body: some View {
        Picker("Snap to", systemImage: "grid", selection: $model.snap) { ForEach(Snap.allCases, id: \.self) { Text($0.title) } }
    }
}

/// Tools for the selected clip, docked along the bottom.
private struct ClipDock: View {
    var model: StudioModel
    private enum Page { case tools, volume, speed, takes }
    @State private var page = Page.tools

    var body: some View {
        HStack(spacing: 0) {
            if let at = model.project.clip(model.selectedClip) {
                let clip = model.project.tracks[at.track].clips[at.clip]
                let bar = model.project.tempo.barBeat(at: clip.start)
                VStack(alignment: .leading, spacing: 3) {
                    Text(clip.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("Bar \(bar.bar + 1).\(bar.beat + 1) · \(clock(clip.length, tenths: true)) long").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondary)
                        .accessibilityIdentifier("clip info")
                }
                .lineLimit(1)
                .frame(width: 140, alignment: .leading)
                switch page {
                case .volume: volume(clip)
                case .speed: speed(clip)
                case .takes where clip.takes.count > 1: takes(clip)
                default: tools(clip)
                }
            }
            Spacer(minLength: 4)
            DockTool("Delete", "trash", label: "Delete clip") { model.deleteSelectedClip() }
            DockTool("Done", "checkmark", label: page == .tools ? "Deselect clip" : "Back to clip tools") {
                if page == .tools { model.selectedClip = nil } else { page = .tools }
            }
        }
        .padding(.leading, 12).padding(.trailing, 4)
        .frame(height: 52)
        .background(Theme.surface, ignoresSafeAreaEdges: [.horizontal, .bottom])
        .overlay(alignment: .top) { Rectangle().fill(.black).frame(height: 1).ignoresSafeArea(edges: .horizontal) }
    }

    private func tools(_ clip: Clip) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                if clip.takes.count > 1 {
                    DockTool("Take \(clip.take + 1)/\(clip.takes.count)", "square.stack", label: "Takes", tint: Theme.accent) { page = .takes }
                }
                SplitTool(model: model)
                DockTool("Duplicate", "plus.square.on.square", label: "Duplicate clip") { model.duplicateSelectedClip() }
                DockTool("Volume", "speaker.wave.2", label: "Clip volume") { page = .volume }
                if let track = model.project.clip(model.selectedClip).map({ model.project.tracks[$0.track] }) {
                    DockTool("Effects", "dial.medium", label: "Effects on this track", tint: track.effects.isEmpty ? Theme.text : Theme.accent) { model.openEffects(on: track.id) }
                }
                DockTool("Speed", "gauge.with.dots.needle.50percent", label: "Clip speed", tint: clip.semitones == 0 ? Theme.text : Theme.accent) { page = .speed }
                DockTool("Reverse", "arrow.uturn.left", label: "Reverse clip", tint: clip.isReversed ? Theme.accent : Theme.text) { model.processSelectedClip(flip: true) }
                    .accessibilityAddTraits(clip.isReversed ? .isSelected : [])
                Menu { SnapPicker(model: model).pickerStyle(.inline) } label: {
                    DockLabel(title: model.snap == .off ? "Snap off" : model.snap.title, icon: "grid", tint: model.snap == .off ? Theme.text : Theme.accent)
                }
                .accessibilityLabel("Snap").accessibilityValue(model.snap.title)
                DockTool("Double", "person.2", label: "Quick double") { model.quickDouble() }
                DockTool("Earlier", "arrow.left.to.line", label: "Move 5 ms earlier") { model.nudge(milliseconds: -5) }.buttonRepeatBehavior(.enabled)
                DockTool("Later", "arrow.right.to.line", label: "Move 5 ms later") { model.nudge(milliseconds: 5) }.buttonRepeatBehavior(.enabled)
            }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        // Tools fade out at the edge, which shows there are more to scroll to.
        .mask { HStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 26) } }
    }

    private func speed(_ clip: Clip) -> some View {
        SpeedControl(title: "Clip speed level", semitones: clip.semitones, isLive: false) { model.processSelectedClip(semitones: $0) }
            .disabled(model.isProcessing)
            .frame(maxWidth: 420).padding(.leading, 8)
    }

    /// Tap between takes while the song plays. Split the clip first to use a different take for each part.
    private func takes(_ clip: Clip) -> some View {
        HStack(spacing: 4) {
            SplitTool(model: model)
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(clip.takes.indices, id: \.self) { i in
                        let isOn = i == clip.take
                        Button { model.chooseTake(i) } label: {
                            Text("\(i + 1)").font(.system(size: 14, weight: .semibold).monospacedDigit())
                                .foregroundStyle(isOn ? Theme.onAccent : Theme.text)
                                .frame(width: 40, height: 34)
                                .background(isOn ? Theme.accent : Theme.control, in: .rect(cornerRadius: 6))
                                .frame(height: 50).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Take \(i + 1)").accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            DockTool("Keep this", "checkmark.rectangle.stack", label: "Keep only this take") { model.keepOnlyCurrentTake(); page = .tools }
        }
    }

    private func volume(_ clip: Clip) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.wave.2").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.secondary)
            Fader(title: "Clip volume level", gain: clip.gain) { gain in
                model.edit("gain \(clip.id)") { p in if let at = p.clip(clip.id) { p.tracks[at.track].clips[at.clip].gain = gain } }
            } onEnd: { model.endGesture() }
            .frame(maxWidth: 300)
            Text("\(FaderLaw.label(clip.gain)) dB").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
                .frame(width: 58, alignment: .leading)
        }
        .padding(.leading, 8)
    }
}

/// On its own because it follows the playhead, which moves 60 times a second.
private struct SplitTool: View {
    var model: StudioModel
    var body: some View {
        DockTool("Split", "scissors", label: "Split clip at playhead") { model.splitSelectedClip() }
            .disabled(!model.project.canSplit(model.selectedClip, at: model.playhead))
    }
}

private struct DockLabel: View {
    var title: String
    var icon: String
    var tint = Theme.text
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium)).frame(height: 18).foregroundStyle(tint)
            Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.secondary)
        }
        .frame(width: 62, height: 50)
        .contentShape(Rectangle())
    }
}

private struct DockTool: View {
    var title: String, icon: String, label: String, tint: Color, action: () -> Void

    init(_ title: String, _ icon: String, label: String, tint: Color = Theme.text, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.label = label; self.tint = tint; self.action = action
    }

    var body: some View {
        Button(action: action) { DockLabel(title: title, icon: icon, tint: tint) }
            .buttonStyle(DockStyle())
            .accessibilityLabel(label)
    }

    private struct DockStyle: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled
        func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(!isEnabled ? 0.3 : configuration.isPressed ? 0.5 : 1) }
    }
}
