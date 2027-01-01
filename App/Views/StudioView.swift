import StudioCore
import SwiftUI
import UniformTypeIdentifiers

struct StudioView: View {
    enum Panel { case tempo, tuner, sound, export }

    @Bindable var model: StudioModel
    var onClose: () async -> Void

    @State private var panel: Panel?
    @State private var isImporting = false
    @State private var isClosing = false

    private var showsDock: Bool { model.selectedClip != nil && model.transport != .recording }

    var body: some View {
        VStack(spacing: 0) {
            TransportBar(model: model, panel: panel, onPanel: toggle, onImport: { isImporting = true }) {
                guard !isClosing else { return }
                isClosing = true
                panel = nil
                Task { await onClose() }
            }
            ZStack(alignment: .trailing) {
                VStack(spacing: 0) {
                    SongTimeline(model: model) { isImporting = true }
                        .ignoresSafeArea(.container, edges: [.trailing, .bottom])
                    if showsDock { ClipDock(model: model).transition(.move(edge: .bottom)) }
                }
                if let panel { sidePanel(panel).transition(.move(edge: .trailing)) }
            }
        }
        .animation(.snappy(duration: 0.22), value: showsDock)
        .animation(.snappy(duration: 0.24), value: panel)
        .background(Theme.lane, ignoresSafeAreaEdges: .all)
        .overlay {
            if let busy = model.busy {
                HStack(spacing: 10) { ProgressView(); Text(busy).font(.system(size: 13, weight: .medium)) }
                    .foregroundStyle(Theme.text).padding(.horizontal, 18).padding(.vertical, 14)
                    .background(Theme.raised, in: .rect(cornerRadius: 9)).shadow(color: .black.opacity(0.5), radius: 20)
            }
        }
        .onAppear { model.appear() }
        .onChange(of: model.transport) { if model.transport == .recording { panel = nil } }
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
        panel = panel == new ? nil : new
    }

    @ViewBuilder private func sidePanel(_ panel: Panel) -> some View {
        let close = { self.panel = nil }
        switch panel {
        case .tempo: TempoPanel(model: model, onClose: close)
        case .tuner: TunerPanel(audio: model.audio, onClose: close)
        case .sound: SoundPanel(model: model, onClose: close)
        case .export: ExportPanel(model: model, onClose: close)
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
                Text(model.project.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.tail).padding(.leading, 2)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                Button("Undo", systemImage: "arrow.uturn.backward", action: model.undo).buttonStyle(ToolbarIconStyle()).disabled(!model.canUndo || isRecording)
                Button("Redo", systemImage: "arrow.uturn.forward", action: model.redo).buttonStyle(ToolbarIconStyle()).disabled(!model.canRedo || isRecording)
            }
            transport
            PositionDisplay(model: model, isOpen: panel == .tempo) { onPanel(.tempo) }
            HStack(spacing: 0) {
                Button("Metronome", systemImage: "metronome", action: model.toggleMetronome).buttonStyle(ToolbarIconStyle(isOn: model.project.metronome))
                Button("Headphones and mic", systemImage: model.audio.output == .speaker ? "speaker.wave.2" : "headphones") { onPanel(.sound) }
                    .buttonStyle(ToolbarIconStyle(isOn: panel == .sound || model.audio.isMonitoring)).disabled(isRecording)
                Button("Tuner", systemImage: "tuningfork") { onPanel(.tuner) }.buttonStyle(ToolbarIconStyle(isOn: panel == .tuner)).disabled(isRecording)
                Menu {
                    Button("Import audio", systemImage: "square.and.arrow.down", action: onImport)
                    Button("Export song", systemImage: "square.and.arrow.up") { onPanel(.export) }
                } label: { Image(systemName: "ellipsis") }
                    .buttonStyle(ToolbarIconStyle(isOn: panel == .export)).disabled(isRecording)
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
                cell(tempo.bpm.formatted(.number.precision(.fractionLength(0...1))), "BPM", width: 42)
                divider
                cell(tempo.signature(atBar: at.bar).label, "SIG", width: 42)
                Meter(level: model.masterLevel).frame(width: 7, height: 24).padding(.trailing, 6)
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

/// Tools for the selected clip, docked along the bottom.
private struct ClipDock: View {
    var model: StudioModel

    var body: some View {
        HStack(spacing: 0) {
            if let at = model.project.clip(model.selectedClip) {
                let clip = model.project.tracks[at.track].clips[at.clip]
                let bar = model.project.tempo.barBeat(at: clip.start)
                VStack(alignment: .leading, spacing: 3) {
                    Text(clip.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("Bar \(bar.bar + 1).\(bar.beat + 1) · \(clock(clip.length, tenths: true)) long").font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.secondary)
                }
                .lineLimit(1)
                .frame(width: 190, alignment: .leading)
            }
            tool("Quick double", "square.on.square") { model.quickDouble() }
            tool("Earlier", "arrow.left.to.line", label: "Move 5 ms earlier") { model.nudge(milliseconds: -5) }.buttonRepeatBehavior(.enabled)
            tool("Later", "arrow.right.to.line", label: "Move 5 ms later") { model.nudge(milliseconds: 5) }.buttonRepeatBehavior(.enabled)
            Spacer()
            tool("Delete", "trash", label: "Delete clip") { model.deleteSelectedClip() }
            tool("Done", "checkmark", label: "Deselect clip") { model.selectedClip = nil }
        }
        .padding(.leading, 12).padding(.trailing, 4)
        .frame(height: 52)
        .background(Theme.surface, ignoresSafeAreaEdges: [.horizontal, .bottom])
        .overlay(alignment: .top) { Rectangle().fill(.black).frame(height: 1).ignoresSafeArea(edges: .horizontal) }
    }

    private func tool(_ title: String, _ icon: String, label: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium)).frame(height: 18)
                Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.secondary)
            }
            .foregroundStyle(Theme.text)
            .frame(width: 78, height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(DockStyle())
        .accessibilityLabel(label ?? title)
    }

    private struct DockStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.5 : 1) }
    }
}
