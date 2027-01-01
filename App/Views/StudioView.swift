import StudioCore
import SwiftUI
import UniformTypeIdentifiers

struct StudioView: View {
    enum Panel: String, Identifiable { case tempo, tuner, sound, export; var id: String { rawValue } }

    @Bindable var model: StudioModel
    var onClose: () async -> Void

    @State private var panel: Panel?
    @State private var isImporting = false
    @State private var isClosing = false

    var body: some View {
        VStack(spacing: 0) {
            TransportBar(model: model, panel: $panel, isImporting: $isImporting) {
                guard !isClosing else { return }
                isClosing = true
                Task { await onClose() }
            }
            SongTimeline(model: model).ignoresSafeArea(.container, edges: [.trailing, .bottom])
        }
        .background(Theme.lane.ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if model.selectedClip != nil, model.transport != .recording { ClipBar(model: model).padding(.bottom, 6) }
        }
        .overlay {
            if let busy = model.busy {
                ProgressView(busy).padding(24).background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
        }
        .onAppear { model.appear() }
        .sheet(item: $panel) { panel in
            switch panel {
            case .tempo: TempoPanel(model: model)
            case .tuner: TunerPanel(audio: model.audio)
            case .sound: SoundPanel(model: model)
            case .export: ExportPanel(model: model)
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let url): Task { await model.importAudio(url) }
            case .failure(let error): model.problem = error.localizedDescription
            }
        }
        .problemAlert($model.problem)
        .persistentSystemOverlays(.hidden)
    }
}

private struct TransportBar: View {
    var model: StudioModel
    @Binding var panel: StudioView.Panel?
    @Binding var isImporting: Bool
    var onClose: () -> Void

    private var isRecording: Bool { model.transport == .recording }

    var body: some View {
        HStack(spacing: 6) {
            Button("Songs", systemImage: "chevron.left", action: onClose).buttonStyle(PadButtonStyle(width: 32))
            Button("Undo", systemImage: "arrow.uturn.backward", action: model.undo).buttonStyle(PadButtonStyle(width: 34)).disabled(!model.canUndo || isRecording)
            Button("Redo", systemImage: "arrow.uturn.forward", action: model.redo).buttonStyle(PadButtonStyle(width: 34)).disabled(!model.canRedo || isRecording)
            Spacer(minLength: 4)
            Button("Back to start", systemImage: "backward.end.fill", action: model.returnToStart).buttonStyle(PadButtonStyle()).disabled(isRecording)
            Button(model.transport == .stopped ? "Play" : "Stop", systemImage: model.transport == .stopped ? "play.fill" : "stop.fill", action: model.togglePlay)
                .buttonStyle(PadButtonStyle(lit: model.transport == .playing ? Theme.green : nil, width: 50))
            Button(isRecording ? "Stop recording" : "Record", systemImage: "circle.fill", action: model.toggleRecord)
                .buttonStyle(PadButtonStyle(lit: isRecording ? Theme.red : Theme.red.opacity(0.7), width: 50))
            PositionDisplay(model: model) { panel = .tempo }
            Button("Loop", systemImage: "repeat", action: model.toggleLoop)
                .buttonStyle(PadButtonStyle(lit: model.project.loop?.isOn == true ? Theme.amber : nil)).disabled(isRecording)
            Button("Metronome", systemImage: "metronome.fill", action: model.toggleMetronome)
                .buttonStyle(PadButtonStyle(lit: model.project.metronome ? Theme.blue : nil))
            Spacer(minLength: 4)
            Button("Headphones and mic", systemImage: model.audio.output == .speaker ? "speaker.wave.2.fill" : "headphones") { panel = .sound }
                .buttonStyle(PadButtonStyle(lit: model.audio.isMonitoring ? Theme.green : nil)).disabled(isRecording)
            Button("Tuner", systemImage: "tuningfork") { model.stop(); panel = .tuner }.buttonStyle(PadButtonStyle()).disabled(isRecording)
            Menu {
                Button("Import audio", systemImage: "square.and.arrow.down") { isImporting = true }
                Button("Add track", systemImage: "plus", action: model.addTrack)
                Button("Export song", systemImage: "square.and.arrow.up") { panel = .export }
            } label: { Image(systemName: "plus") }
                .buttonStyle(PadButtonStyle(lit: Theme.amber)).disabled(isRecording)
                .accessibilityLabel("Add and export")
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 8)
        .frame(height: 50)
        .background(Theme.panel.shadow(.drop(radius: 2, y: 1)))
        .zIndex(1)
    }
}

private struct PositionDisplay: View {
    var model: StudioModel
    var onTap: () -> Void

    var body: some View {
        let tempo = model.project.tempo
        let at = tempo.barBeat(at: model.playhead)
        Button(action: onTap) {
            LCD {
                HStack(spacing: 10) {
                    VStack(spacing: -1) {
                        Text(model.isCountingIn ? "READY" : "\(at.bar + 1).\(at.beat + 1)").font(.system(size: 17, weight: .bold, design: .monospaced))
                        Text(clock(model.playhead)).font(.system(size: 10, weight: .medium, design: .monospaced)).opacity(0.75)
                    }
                    .frame(width: 62)
                    VStack(spacing: -1) {
                        Text(tempo.bpm.formatted(.number.precision(.fractionLength(0...1)))).font(.system(size: 14, weight: .bold, design: .monospaced))
                        Text(tempo.signature(atBar: at.bar).label).font(.system(size: 10, weight: .medium, design: .monospaced)).opacity(0.75)
                    }
                    .frame(width: 40)
                    VStack(spacing: 2) { LevelBar(level: model.masterLevel.left); LevelBar(level: model.masterLevel.right) }
                        .frame(width: 44, height: 12)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(model.transport == .recording)
        .accessibilityLabel("Tempo and time signature")
        .accessibilityValue("Bar \(at.bar + 1), beat \(at.beat + 1), \(Int(tempo.bpm)) BPM, \(tempo.signature(atBar: at.bar).label)")
    }
}

private struct ClipBar: View {
    var model: StudioModel

    var body: some View {
        HStack(spacing: 8) {
            Button { model.quickDouble() } label: { Label("Quick double", systemImage: "square.fill.on.square.fill") }
                .buttonStyle(PadButtonStyle(lit: Theme.red, width: 148))
            Divider().frame(height: 26)
            Button("Move 5 ms earlier", systemImage: "chevron.left") { model.nudge(milliseconds: -5) }.buttonStyle(PadButtonStyle()).labelStyle(.iconOnly)
            Text("TIMING").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.dim)
            Button("Move 5 ms later", systemImage: "chevron.right") { model.nudge(milliseconds: 5) }.buttonStyle(PadButtonStyle()).labelStyle(.iconOnly)
            Divider().frame(height: 26)
            Button("Delete clip", systemImage: "trash") { model.deleteSelectedClip() }.buttonStyle(PadButtonStyle()).labelStyle(.iconOnly)
        }
        .padding(7)
        .background(Theme.panel, in: .rect(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.panelEdge))
        .shadow(radius: 8)
    }
}
