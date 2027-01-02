import StudioCore
import SwiftUI

let sidePanelWidth: CGFloat = 308

/// A panel that slides in beside the timeline, so you can see the song while you change it.
struct SidePanel<Content: View>: View {
    var title: String
    var onClose: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Close panel", systemImage: "xmark", action: onClose).buttonStyle(ToolbarIconStyle(width: 40)).padding(.trailing, -10)
            }
            .frame(height: 42)
            ScrollView { content.padding(.bottom, 24) }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
        }
        .padding(.leading, 18).padding(.trailing, 12)
        .frame(width: sidePanelWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { Theme.surface.shadow(color: .black.opacity(0.5), radius: 20).ignoresSafeArea(edges: [.trailing, .bottom]) }
        .overlay(alignment: .leading) { Rectangle().fill(.black).frame(width: 1).ignoresSafeArea(edges: .bottom) }
    }
}

struct TempoPanel: View {
    var model: StudioModel
    var onClose: () -> Void
    @State private var tap = TapTempo()

    private static let choices = ["4/4", "3/4", "2/4", "5/4", "6/4", "7/4", "5/8", "6/8", "7/8", "9/8", "10/8", "11/8", "12/8", "13/8"]

    var body: some View {
        let tempo = model.project.tempo
        let here = tempo.barBeat(at: model.playhead).bar
        SidePanel(title: "Tempo and time", onClose: onClose) {
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(tempo.bpm.formatted(.number.precision(.fractionLength(0...1)))).font(.system(size: 34, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Theme.text).contentTransition(.numericText())
                        Text("BPM").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    Button("Slower", systemImage: "minus") { set(tempo.bpm - 1) }.labelStyle(.iconOnly).buttonStyle(FlatButtonStyle()).buttonRepeatBehavior(.enabled)
                    Button("Faster", systemImage: "plus") { set(tempo.bpm + 1) }.labelStyle(.iconOnly).buttonStyle(FlatButtonStyle()).buttonRepeatBehavior(.enabled)
                    Button("Tap") { if let bpm = tap.tap(at: ProcessInfo.processInfo.systemUptime) { set(bpm) } }.buttonStyle(FlatButtonStyle())
                }
                .frame(height: 44)

                Text("Time signature").panelHeading()
                ForEach(tempo.changes, id: \.bar) { change in
                    PanelRow(title: change.bar == 0 ? "From the start" : "From bar \(change.bar + 1)") {
                        picker(change)
                        if change.bar > 0 {
                            Button("Remove", systemImage: "minus.circle") { model.edit { $0.tempo.removeChange(atBar: change.bar) } }
                                .buttonStyle(ToolbarIconStyle(width: 30)).padding(.trailing, -6)
                        }
                    }
                }
                // The playhead's bar, or the next one that's free.
                let free = (max(here, 1)...).first { bar in !tempo.changes.contains { $0.bar == bar } } ?? 1
                Button { add(at: free) } label: {
                    Text("Add a change at bar \(free + 1)").foregroundStyle(Theme.accent).frame(maxWidth: .infinity, alignment: .leading)
                        .panelRow().contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Text("Tape speed").panelHeading()
                SpeedControl(title: "Song speed", semitones: model.project.semitones, isLive: true, onChange: model.setSongSpeed, onEnd: model.endGesture)
                    .panelRow()

                Text("Recording").panelHeading()
                PanelRow(title: "Count-in") {
                    Segments(options: [("Off", false), ("1 bar", true)], selection: Binding(get: { model.project.countIn }, set: { if $0 != model.project.countIn { model.toggleCountIn() } }))
                }
            }
        }
        .onDisappear { model.endGesture() }
    }

    private func set(_ bpm: Double) { model.edit("tempo") { $0.tempo.setBPM(bpm) } }

    private func add(at bar: Int) {
        let now = model.project.tempo.signature(atBar: bar)
        model.edit { $0.tempo.setSignature(now == TimeSignature(7, 8) ? .common : TimeSignature(7, 8), atBar: bar) }
    }

    private func picker(_ change: SignatureChange) -> some View {
        Menu {
            ForEach(Self.choices, id: \.self) { label in
                Button(label) {
                    let parts = label.split(separator: "/").compactMap { Int($0) }
                    if parts.count == 2 { model.edit { $0.tempo.setSignature(TimeSignature(parts[0], parts[1]), atBar: change.bar) } }
                }
            }
        } label: { MenuValue(text: change.signature.label) }
            .accessibilityLabel("Time signature, \(change.signature.label)")
    }
}

struct MenuValue: View {
    var text: String
    var body: some View {
        HStack(spacing: 5) {
            Text(text).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
        .frame(minHeight: 38).contentShape(Rectangle())
    }
}

struct TunerPanel: View {
    var audio: AudioController
    var onClose: () -> Void
    @State private var tuning = Tuning.all[1]
    @State private var reading: TunerReading?
    @State private var problem: String?

    private var isInTune: Bool { reading.map { abs($0.cents) < 4 } ?? false }
    private var color: Color { reading == nil ? Theme.tertiary : isInTune ? Theme.green : Theme.accent }

    var body: some View {
        SidePanel(title: "Tuner", onClose: onClose) {
            VStack(spacing: 0) {
                PanelRow(title: "Tuning") {
                    Menu { ForEach(Tuning.all) { t in Button(t.name) { tuning = t; reading = nil } } } label: { MenuValue(text: tuning.name) }
                }
                if !tuning.strings.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(tuning.strings.enumerated()), id: \.offset) { i, note in
                            let isHeard = reading?.string == i
                            Text(note.name).font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(isHeard ? Theme.background : Theme.secondary)
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .background(isHeard ? color : Theme.raised, in: .rect(cornerRadius: 6))
                        }
                    }
                    .padding(.vertical, 8)
                    .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
                }
                Text(reading?.target.name ?? "–").font(.system(size: 64, weight: reading == nil ? .ultraLight : .semibold)).foregroundStyle(color).frame(height: 78).padding(.top, 6)
                scale.frame(height: 40)
                HStack {
                    Text(message)
                    Spacer()
                    if let reading { Text("\(Int(reading.cents.rounded()).formatted(.number.sign(strategy: .always(includingZero: false)))) cents").monospacedDigit() }
                }
                .font(.system(size: 12)).foregroundStyle(Theme.secondary).padding(.top, 10)
            }
        }
        .problemAlert($problem)
        .task { await listen() }
    }

    private var message: String {
        guard let reading else { return "Play one string near the phone" }
        return isInTune ? "In tune" : reading.cents < 0 ? "Flat, tighten" : "Sharp, loosen"
    }

    private var scale: some View {
        Canvas { context, size in
            for i in -25...25 {
                let x = size.width / 2 + CGFloat(i) / 25 * (size.width / 2 - 2)
                let isMajor = i % 5 == 0
                let height: CGFloat = i == 0 ? 24 : isMajor ? 14 : 8
                context.fill(Path(CGRect(x: x - 0.5, y: size.height - height, width: 1, height: height)), with: .color(i == 0 ? Theme.green : .white.opacity(isMajor ? 0.35 : 0.16)))
            }
        }
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                if let reading {
                    let x = geo.size.width / 2 + CGFloat(min(max(reading.cents / 50, -1), 1)) * (geo.size.width / 2 - 2)
                    RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3, height: geo.size.height).offset(x: x - 1.5).animation(.easeOut(duration: 0.12), value: x)
                }
            }
        }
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
    var onClose: () -> Void
    @State private var isCalibrating = false
    @State private var calibrationResult: String?
    @State private var problem: String?

    var body: some View {
        @Bindable var audio = model.audio
        SidePanel(title: "Headphones and mic", onClose: { if !isCalibrating { onClose() } }) {
            VStack(spacing: 0) {
                PanelRow(title: "Playing through") { value(audio.outputName) }
                CompactToggle(title: "Hear myself", isOn: Binding(get: { audio.isMonitoring }, set: { on in
                    Task { do { try await audio.setMonitoring(on) } catch { problem = error.localizedDescription } }
                }))
                .disabled(!audio.mayMonitor).panelRow()
                if audio.isMonitoring {
                    PanelRow(title: "My level") { Slider(value: $audio.monitorLevel, in: 0...1) { Text("My level") }.frame(width: 150) }
                    #if DEBUG
                    if CommandLine.arguments.contains("-allowMonitoring") {
                        TimelineView(.periodic(from: .now, by: 0.5)) { _ in Text(verbatim: "\(audio.live.framesPlayed)").accessibilityIdentifier("live frames") }
                    }
                    #endif
                }
                if let note = audio.output.monitoringNote { Text(note).panelNote() }

                Text("Microphone").panelHeading()
                PanelRow(title: "Record with") {
                    if audio.inputs.count > 1 {
                        Menu {
                            ForEach(audio.inputs) { input in
                                Button(name(input)) { do { try audio.selectInput(input.id) } catch { problem = error.localizedDescription } }
                            }
                        } label: { MenuValue(text: audio.inputs.first { $0.id == audio.inputID }.map(name) ?? "Phone mic") }
                    } else {
                        value("Phone mic")
                    }
                }
                if audio.inputChannelCount > 1 {
                    PanelRow(title: "Channel") { Segments(options: InputChannels.allCases.map { ($0.rawValue, $0) }, selection: $audio.channels) }
                }
                CompactToggle(title: "Unprocessed sound", isOn: $audio.rawMic).panelRow()

                Text("Timing").panelHeading()
                PanelRow(title: audio.calibration == 0 ? "Not measured yet" : "Corrected by \(Int((audio.calibration * 1000).rounded())) ms") {
                    if audio.calibration != 0, !isCalibrating {
                        Button("Reset") { audio.clearCalibration(); calibrationResult = nil }.buttonStyle(.plain).foregroundStyle(Theme.secondary).frame(minHeight: 38)
                    }
                    Button(isCalibrating ? "Listening…" : "Measure") { calibrate() }.buttonStyle(FlatButtonStyle()).disabled(isCalibrating)
                }
                .frame(minHeight: 46)
                if let calibrationResult { Text(calibrationResult).foregroundStyle(Theme.green).panelNote() }
                Text("Lines up your headphones so takes land on the beat. Do it once per pair, especially Bluetooth. Turn the volume up, hold an earbud against the bottom of the phone, and tap Measure. It takes 8 seconds.").panelNote()
            }
        }
        .problemAlert($problem)
    }

    private func name(_ input: InputOption) -> String { input.isPhoneMic ? "Phone mic" : input.name }
    private func value(_ text: String) -> some View { Text(text).foregroundStyle(Theme.secondary).lineLimit(1) }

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
    var onClose: () -> Void
    @State private var progress = 0.0
    @State private var file: URL?
    @State private var problem: String?

    var body: some View {
        SidePanel(title: "Export song", onClose: onClose) {
            VStack(spacing: 0) {
                PanelRow(title: "Length") { Text(clock(Int64(Double(model.project.end) / model.project.rate))).monospacedDigit().foregroundStyle(Theme.secondary) }
                PanelRow(title: "Format") { Text("WAV, 24-bit, 48 kHz").foregroundStyle(Theme.secondary) }
                if let problem {
                    Text(problem).foregroundStyle(Theme.red).panelNote()
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        GeometryReader { geo in
                            Capsule().fill(Theme.well).overlay(alignment: .leading) { Capsule().fill(file == nil ? Theme.accent : Theme.green).frame(width: geo.size.width * progress) }
                        }
                        .frame(height: 4)
                        Text(file.map { "\($0.lastPathComponent) is ready" } ?? "Mixing down…").font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                    .padding(.top, 14)
                }
                if let file {
                    ShareLink(item: file) { Text("Save or share").frame(maxWidth: .infinity) }.buttonStyle(FlatButtonStyle(isProminent: true)).padding(.top, 16)
                }
            }
        }
        .task {
            do {
                file = try await model.export { value in Task { @MainActor in progress = max(progress, value) } }
                progress = 1
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
}
