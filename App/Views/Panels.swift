import StudioCore
import SwiftUI

private struct PanelFrame<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

struct TempoPanel: View {
    var model: StudioModel
    @State private var tap = TapTempo()
    @State private var newBar = 5

    private static let choices = ["4/4", "3/4", "2/4", "5/4", "6/4", "7/4", "5/8", "6/8", "7/8", "9/8", "10/8", "11/8", "12/8", "13/8"]

    var body: some View {
        let tempo = model.project.tempo
        PanelFrame(title: "Tempo and time") {
            Form {
                Section {
                    HStack {
                        Text("\(tempo.bpm.formatted(.number.precision(.fractionLength(0...1)))) BPM").font(.title2.monospacedDigit().bold())
                        Spacer()
                        Button("Tap") {
                            if let bpm = tap.tap(at: ProcessInfo.processInfo.systemUptime) { set(bpm) }
                        }
                        .buttonStyle(PadButtonStyle(lit: Theme.amber, width: 90, height: 44))
                        Stepper("Tempo", value: Binding(get: { tempo.bpm }, set: set), in: TempoMap.bpmRange, step: 1).labelsHidden()
                    }
                    Slider(value: Binding(get: { tempo.bpm }, set: { set($0.rounded()) }), in: 40...220) { Text("Tempo") } onEditingChanged: { if !$0 { model.endGesture() } }
                } footer: { Text("Set this before recording. Changing it moves the beat grid and metronome, but doesn't speed up audio you already have.") }

                Section("Time signature") {
                    ForEach(tempo.changes, id: \.bar) { change in
                        HStack {
                            Text(change.bar == 0 ? "From the start" : "From bar \(change.bar + 1)")
                            Spacer()
                            picker(change)
                            if change.bar > 0 {
                                Button("Remove", systemImage: "minus.circle.fill") { model.edit { $0.tempo.removeChange(atBar: change.bar) } }
                                    .labelStyle(.iconOnly).foregroundStyle(Theme.red).buttonStyle(.borderless)
                            }
                        }
                    }
                    HStack {
                        Stepper("Change at bar \(newBar)", value: $newBar, in: 2...999)
                        Button("Add") {
                            let bar = newBar - 1
                            let now = model.project.tempo.signature(atBar: bar)
                            model.edit { $0.tempo.setSignature(now == TimeSignature(7, 8) ? .common : TimeSignature(7, 8), atBar: bar) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(tempo.changes.contains { $0.bar == newBar - 1 })
                    }
                }
                Section {
                    Toggle("One-bar count-in before recording", isOn: Binding(get: { model.project.countIn }, set: { _ in model.toggleCountIn() }))
                }
            }
        }
    }

    private func set(_ bpm: Double) { model.edit("tempo") { $0.tempo.setBPM(bpm) } }

    private func picker(_ change: SignatureChange) -> some View {
        Picker("Time signature", selection: Binding(get: { change.signature.label }, set: { label in
            let parts = label.split(separator: "/").compactMap { Int($0) }
            if parts.count == 2 { model.edit { $0.tempo.setSignature(TimeSignature(parts[0], parts[1]), atBar: change.bar) } }
        })) {
            ForEach(Self.choices, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden()
    }
}

struct TunerPanel: View {
    var audio: AudioController
    @State private var tuning = Tuning.all[1]
    @State private var reading: TunerReading?
    @State private var problem: String?

    private var isInTune: Bool { reading.map { abs($0.cents) < 4 } ?? false }

    var body: some View {
        PanelFrame(title: "Tuner") {
            VStack(spacing: 10) {
                Picker("Tuning", selection: $tuning) { ForEach(Tuning.all) { Text($0.name).tag($0) } }
                HStack(spacing: 14) {
                    ForEach(Array(tuning.strings.enumerated()), id: \.offset) { i, note in
                        Text(note.name).font(.headline).frame(width: 40, height: 40)
                            .background(reading?.string == i ? (isInTune ? Theme.green : Theme.amber) : Color(white: 0.2), in: .circle)
                            .foregroundStyle(reading?.string == i ? .black : .white)
                    }
                }
                Text(reading?.target.name ?? "–").font(.system(size: 60, weight: .heavy, design: .rounded)).foregroundStyle(isInTune ? Theme.green : Theme.amber)
                needle
                Text(message).font(.callout).foregroundStyle(Theme.dim)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .problemAlert($problem)
        .task { await listen() }
    }

    private var message: String {
        guard let reading else { return "Play one string at a time near the phone." }
        if isInTune { return "In tune" }
        return reading.cents < 0 ? "Too low: tighten" : "Too high: loosen"
    }

    private var needle: some View {
        GeometryReader { geo in
            let x = CGFloat(min(max((reading?.cents ?? 0) / 50, -1), 1)) * geo.size.width / 2
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Theme.well)
                ForEach(-5..<6) { i in
                    Rectangle().fill(i == 0 ? Theme.green : Color(white: 0.4)).frame(width: i == 0 ? 3 : 1, height: i == 0 ? 30 : 14)
                        .offset(x: CGFloat(i) / 5 * geo.size.width / 2 * 0.98)
                }
                if reading != nil {
                    Capsule().fill(isInTune ? Theme.green : Theme.amber).frame(width: 5, height: 34).offset(x: x * 0.98)
                        .animation(.easeOut(duration: 0.12), value: x)
                }
            }
        }
        .frame(maxWidth: 460).frame(height: 38)
        .accessibilityHidden(true)
    }

    private func listen() async {
        do { try await audio.setTuning(true) } catch { problem = error.localizedDescription; return }
        var quiet = 0
        while !Task.isCancelled {
            let heard = audio.recorder.recentSamples(), tuning = tuning
            let found = await Task.detached { PitchDetector().frequency(in: heard.samples, sampleRate: heard.sampleRate) }.value
            if let found {
                quiet = 0
                var new = TunerReading(frequency: found, tuning: tuning)
                // Smooth small wobbles, but jump straight to a new string.
                if let old = reading, old.target == new.target { new.cents = old.cents * 0.6 + new.cents * 0.4 }
                reading = new
            } else {
                quiet += 1
                if quiet > 12 { reading = nil }
            }
            try? await Task.sleep(for: .milliseconds(60))
        }
        try? await audio.setTuning(false)
    }
}

struct SoundPanel: View {
    var model: StudioModel
    @State private var isCalibrating = false
    @State private var calibrationResult: String?
    @State private var problem: String?

    var body: some View {
        @Bindable var audio = model.audio
        PanelFrame(title: "Headphones and mic") {
            Form {
                Section {
                    LabeledContent("Playing through", value: audio.outputName)
                    Toggle("Hear myself while recording", isOn: Binding(get: { audio.isMonitoring }, set: { on in
                        Task { do { try await audio.setMonitoring(on) } catch { problem = error.localizedDescription } }
                    }))
                    .disabled(!audio.output.allowsMonitoring)
                    if audio.isMonitoring {
                        HStack { Text("My level"); Slider(value: $audio.monitorLevel, in: 0...1) { Text("My level") } }
                    }
                } footer: { if let note = audio.output.monitoringNote { Text(note) } }

                Section("Microphone") {
                    if audio.inputs.count > 1 {
                        Picker("Record with", selection: Binding(get: { audio.inputID }, set: { id in
                            do { try audio.selectInput(id) } catch { problem = error.localizedDescription }
                        })) { ForEach(audio.inputs) { Text($0.isPhoneMic ? "Phone mic" : $0.name).tag($0.id) } }
                    } else {
                        LabeledContent("Record with", value: "Phone mic")
                    }
                    if audio.inputChannelCount > 1 {
                        Picker("Channel", selection: $audio.channels) { ForEach(InputChannels.allCases) { Text($0.rawValue).tag($0) } }
                    }
                    Toggle("Unprocessed mic sound", isOn: $audio.rawMic)
                }

                Section {
                    Button(isCalibrating ? "Listening… stay quiet" : "Line up my headphones") { calibrate() }.disabled(isCalibrating)
                    if let calibrationResult { Text(calibrationResult).foregroundStyle(Theme.green) }
                    if audio.calibration != 0 {
                        LabeledContent("Correction", value: "\(Int((audio.calibration * 1000).rounded())) ms")
                        Button("Remove correction", role: .destructive) { audio.clearCalibration(); calibrationResult = nil }
                    }
                } footer: {
                    Text("Do this once for each pair of headphones, especially Bluetooth. Turn the volume up, hold one earbud against the bottom of the phone, and tap the button. It takes about 8 seconds.")
                }
            }
        }
        .interactiveDismissDisabled(isCalibrating)
        .problemAlert($problem)
    }

    private func calibrate() {
        isCalibrating = true
        calibrationResult = nil
        Task {
            do { try await model.calibrate(); calibrationResult = "Done. New takes will line up with what you hear." } catch { problem = error.localizedDescription }
            isCalibrating = false
        }
    }
}

struct ExportPanel: View {
    var model: StudioModel
    @State private var progress = 0.0
    @State private var file: URL?
    @State private var problem: String?

    var body: some View {
        PanelFrame(title: "Export song") {
            VStack(spacing: 18) {
                if let file {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(Theme.green)
                    Text(file.lastPathComponent).font(.headline)
                    ShareLink(item: file) { Label("Save or share", systemImage: "square.and.arrow.up").frame(width: 200) }.buttonStyle(.borderedProminent)
                } else if let problem {
                    ContentUnavailableView("Couldn't export", systemImage: "exclamationmark.triangle", description: Text(problem))
                } else {
                    ProgressView(value: progress) { Text("Mixing down to a 24-bit WAV…") }.frame(maxWidth: 320)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task {
            do { file = try await model.export { value in Task { @MainActor in progress = value } } } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
}
