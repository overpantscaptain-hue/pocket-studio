import AVFoundation
import StudioCore
import UIKit

enum AudioProblem: LocalizedError {
    case microphoneDenied, noInput, testNotHeard
    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "The app isn't allowed to use the microphone. Turn it on in Settings > Privacy & Security > Microphone."
        case .noInput: "No microphone is available right now. Unplug and reconnect your audio device, then try again."
        case .testNotHeard: "The test sounds weren't heard clearly. Turn the volume up, hold an earbud right against the bottom of the phone, and try again somewhere quiet."
        }
    }
}

struct InputOption: Identifiable, Hashable {
    var id: String
    var name: String
    var isPhoneMic: Bool
}

/// Owns the connection to the phone's audio hardware.
@MainActor @Observable
final class AudioController {
    @ObservationIgnored let renderer = Renderer()
    @ObservationIgnored let recorder = MicRecorder()

    private(set) var output = OutputKind.speaker
    private(set) var outputName = "Speaker"
    private(set) var inputs: [InputOption] = []
    private(set) var inputID = ""
    private(set) var inputChannelCount = 1
    private(set) var isMonitoring = false
    private(set) var isTuning = false
    private(set) var calibration = 0.0

    /// Called when something outside the app (a call, unplugged headphones) means the song must stop.
    @ObservationIgnored var onMustStop: (() -> Void)?

    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var engineHasMic = false
    /// Sound being switched on in the background. Ends with what went wrong, if anything.
    @ObservationIgnored private var starting: Task<(any Error)?, Never>?
    /// Goes up when a song closes, so a start that was meant for it can tell.
    @ObservationIgnored private var visit = 0
    @ObservationIgnored private var isRecording = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private let session = AVAudioSession.sharedInstance()
    @ObservationIgnored private let defaults = UserDefaults.standard

    var channels: InputChannels {
        didSet { defaults.set(channels.rawValue, forKey: "inputChannels"); rebuildIfMicIsOn() }
    }
    /// Turns off iOS's microphone processing. Flatter, but quieter.
    var rawMic: Bool {
        didSet { defaults.set(rawMic, forKey: "rawMic"); rebuildIfMicIsOn() }
    }
    var monitorLevel: Float {
        didSet { defaults.set(monitorLevel, forKey: "monitorLevel"); live.level = monitorLevel }
    }
    /// What you hear yourself through.
    var live: LiveEffects { LiveEffectsUnit.effects }
    @ObservationIgnored private var engineMonitors = false

    init() {
        channels = InputChannels(rawValue: defaults.string(forKey: "inputChannels") ?? "") ?? .first
        rawMic = defaults.bool(forKey: "rawMic")
        monitorLevel = defaults.object(forKey: "monitorLevel") as? Float ?? 1
        live.level = monitorLevel
        observe()
    }

    // MARK: Running

    private var needsMic: Bool { isRecording || isMonitoring || isTuning }

    /// True when sound is flowing, with the microphone connected only when something needs it.
    var isReady: Bool {
        guard let engine else { return false }
        return engine.isRunning && engineHasMic == needsMic && engineMonitors == isMonitoring
    }

    /// Gets the sound going. The phone's audio hardware can take seconds to answer, so for playback
    /// this happens in the background and the screen stays usable.
    func prepare() async throws {
        let visit = visit
        while let starting { _ = await starting.value }
        guard visit == self.visit else { throw CancellationError() }
        if isReady { return }
        if needsMic { try rebuild(); return }
        tearDown()
        let renderer = renderer, setup = sessionSetup
        let task = Task { () async -> (any Error)? in
            defer { starting = nil }
            let started = await Task.detached(priority: .userInitiated) {
                #if DEBUG
                // Lets the tests check that slow hardware keeps nobody waiting.
                if CommandLine.arguments.contains("-slowAudio") { try? await Task.sleep(for: .seconds(20)) }
                #endif
                return Started { try Self.startPlayback(renderer, setup) }
            }.value
            guard visit == self.visit else {
                await Task.detached { started.discard() }.value
                return CancellationError()
            }
            if let error = started.error { return error }
            engine = started.engine
            // The app was put away in the meantime. It starts again on the next play.
            if UIApplication.shared.applicationState == .background { tearDown(); return CancellationError() }
            restartIfNeeded(force: false)
            refreshRoute()
            return nil
        }
        starting = task
        if let error = await task.value { throw error }
        guard visit == self.visit else { throw CancellationError() }
    }

    /// Carries a running engine, or the reason there isn't one, back from the background.
    private struct Started: @unchecked Sendable {
        var engine: AVAudioEngine?
        var error: (any Error)?
        init(_ start: () throws -> AVAudioEngine) { do { engine = try start() } catch { self.error = error } }
        func discard() {
            engine?.stop()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func shutDown() {
        visit += 1
        isMonitoring = false; isTuning = false; isRecording = false
        tearDown()
        // Sound that is still starting switches itself off when it's done.
        if starting == nil { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
    }

    private func tearDown() {
        if engineHasMic { engine?.inputNode.removeTap(onBus: 0) }
        engine?.stop()
        engine = nil; engineMonitors = false; engineHasMic = false
        recorder.clearRecent()
    }

    private struct SessionSetup: Sendable { var rawMic: Bool, isMonitoring: Bool, input: String? }
    private var sessionSetup: SessionSetup { SessionSetup(rawMic: rawMic, isMonitoring: isMonitoring, input: defaults.string(forKey: "input")) }

    private nonisolated static func configureSession(_ setup: SessionSetup) throws {
        let session = AVAudioSession.sharedInstance()
        // Without the "hands-free" Bluetooth option, AirPods stay in high quality and the phone's own mic is used.
        try session.setCategory(.playAndRecord, mode: setup.rawMic ? .measurement : .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setPreferredSampleRate(studioSampleRate)
        try session.setPreferredIOBufferDuration(setup.isMonitoring ? 0.0027 : 0.008)
        try session.setActive(true)
        // The phone's own mic, unless the user picked something else that is still plugged in.
        let available = session.availableInputs ?? []
        let port = available.first { $0.uid == setup.input } ?? available.first { $0.portType == .builtInMic }
        if let port, session.currentRoute.inputs.first?.uid != port.uid { try? session.setPreferredInput(port) }
    }

    private nonisolated static func makeEngine(_ renderer: Renderer) -> AVAudioEngine {
        let engine = AVAudioEngine()
        let source = makeSource(renderer)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: studioSampleRate, channels: 2))
        return engine
    }

    private nonisolated static func startPlayback(_ renderer: Renderer, _ setup: SessionSetup) throws -> AVAudioEngine {
        try configureSession(setup)
        let engine = makeEngine(renderer)
        engine.prepare()
        try engine.start()
        return engine
    }

    private func rebuild() throws {
        tearDown()
        let wantsMic = needsMic
        do {
            try Self.configureSession(sessionSetup)
            let engine = Self.makeEngine(renderer)
            if wantsMic {
                let format = engine.inputNode.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioProblem.noInput }
                if isMonitoring {
                    let fold = AVAudioMixerNode(), spread = AVAudioMixerNode(), effects = LiveEffectsUnit.makeNode()
                    for node in [fold, spread, effects] { engine.attach(node) }
                    engine.connect(engine.inputNode, to: fold, format: format)
                    // Folding to mono puts a guitar on input 1 in both ears. The effects then get both sides to work with.
                    let width: AVAudioChannelCount = channels == .both && format.channelCount > 1 ? 2 : 1
                    engine.connect(fold, to: spread, format: AVAudioFormat(standardFormatWithSampleRate: studioSampleRate, channels: width))
                    let stereo = AVAudioFormat(standardFormatWithSampleRate: studioSampleRate, channels: 2)
                    engine.connect(spread, to: effects, format: stereo)
                    engine.connect(effects, to: engine.mainMixerNode, format: stereo)
                    engineMonitors = true
                    live.startOver()
                }
                Self.installTap(on: engine.inputNode, recorder: recorder, channels: channels)
            }
            engine.prepare()
            self.engine = engine
            engineHasMic = wantsMic
            try engine.start()
        } catch {
            tearDown()
            throw error
        }
        refreshRoute()
    }

    private func rebuildIfMicIsOn() {
        if engineHasMic, !isRecording { try? rebuild() }
    }

    // These two closures run off the main thread, so they are built outside the main actor.
    private nonisolated static func makeSource(_ renderer: Renderer) -> AVAudioSourceNode {
        AVAudioSourceNode(format: AVAudioFormat(standardFormatWithSampleRate: studioSampleRate, channels: 2)!) { _, time, count, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            guard buffers.count == 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let stamp = time.pointee
            let host = stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : mach_absolute_time()
            renderer.render(frames: Int(count), hostSeconds: HostClock.seconds(host), left: left, right: right)
            return noErr
        }
    }

    private nonisolated static func installTap(on node: AVAudioInputNode, recorder: MicRecorder, channels: InputChannels) {
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, time in
            recorder.receive(buffer, at: time, choosing: channels)
        }
    }

    // MARK: Microphone

    private func askForMic() async throws {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return
        case .denied: throw AudioProblem.microphoneDenied
        default: guard await AVAudioApplication.requestRecordPermission() else { throw AudioProblem.microphoneDenied }
        }
    }

    /// Through the speaker it would only howl.
    var mayMonitor: Bool {
        #if DEBUG
        // The build server has no headphones to plug in.
        if CommandLine.arguments.contains("-allowMonitoring") { return true }
        #endif
        return output.allowsMonitoring
    }

    func setMonitoring(_ on: Bool) async throws {
        guard on != isMonitoring, !isRecording else { return }
        if on { try await askForMic() }
        guard !on || mayMonitor else { return }
        isMonitoring = on
        do { try await prepare() } catch { isMonitoring = false; throw error }
    }

    func setTuning(_ on: Bool) async throws {
        guard on != isTuning else { return }
        if on { try await askForMic() }
        isTuning = on
        do { try await prepare() } catch { isTuning = false; throw error }
    }

    /// Everything between a note leaving the app, reaching your ears, and your response getting back in.
    var latency: Double { session.outputLatency + session.inputLatency + calibration }
    var outputLatency: Double { session.outputLatency }

    func beginRecording(to url: URL) async throws {
        try await askForMic()
        isRecording = true
        do {
            try await prepare()
            guard let engine, engineHasMic else { throw AudioProblem.noInput }
            let format = engine.inputNode.outputFormat(forBus: 0)
            try recorder.begin(url: url, sampleRate: format.sampleRate, channels: format.channelCount > 1 ? channels : .first)
        } catch {
            isRecording = false
            throw error
        }
    }

    func finishRecording() throws -> RecordedFile? {
        isRecording = false
        return try recorder.finish()
    }

    func selectInput(_ id: String) throws {
        guard let port = session.availableInputs?.first(where: { $0.uid == id }) else { return }
        defaults.set(port.portType == .builtInMic ? nil : id, forKey: "input")
        try session.setPreferredInput(port)
        refreshRoute()
        rebuildIfMicIsOn()
    }

    // MARK: Calibration

    private var calibrationKey: String {
        "calibration|\(session.currentRoute.outputs.first?.uid ?? "")|\(session.currentRoute.inputs.first?.uid ?? "")"
    }

    /// Plays test sounds and measures how late they come back. The caller reloads the song afterward.
    func calibrate() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("calibration.wav")
        let file = "test"
        let test = Project(name: "Test", tracks: [Track(name: "Test", clips: [Clip(name: file, file: file, start: 0, length: Calibration.duration)])])
        try await beginRecording(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        renderer.load(test, sources: [file: AudioSource(samples: Calibration.testSignal())], metronome: false)
        let asked = HostClock.now
        renderer.play(from: 0)
        try? await Task.sleep(for: .seconds(0.5))
        let anchor = renderer.clockAnchor
        try? await Task.sleep(for: .seconds(seconds(frames: Calibration.duration) + 0.3))
        renderer.stop(at: 0)
        let reported = session.outputLatency + session.inputLatency
        let recorded = try finishRecording()
        try? await prepare()
        guard let recorded, let anchor, anchor.hostSeconds > asked else { throw AudioProblem.testNotHeard }
        let timing = RecordingTiming(firstSampleHost: recorded.firstSampleHost, anchor: anchor, latency: reported)
        let result = try await Task.detached { () -> Calibration.Result? in
            var heard = url
            if recorded.sampleRate != studioSampleRate {
                heard = url.deletingLastPathComponent().appendingPathComponent("calibration-48k.wav")
                try AudioFiles.convert(url, to: heard)
            }
            let source = try AudioSource(wav: heard)
            let first = (0..<Int(source.frameCount)).map { source.samples[$0 * source.channels] }
            return first.withUnsafeBufferPointer { Calibration.measure($0, recordingStart: timing.fileStart) }
        }.value
        guard let result else { throw AudioProblem.testNotHeard }
        calibration = result.offset
        defaults.set(result.offset, forKey: calibrationKey)
    }

    func clearCalibration() {
        calibration = 0
        defaults.removeObject(forKey: calibrationKey)
    }

    // MARK: Route changes

    private func observe() {
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ action: @escaping @MainActor (AudioController, [AnyHashable: Any]) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let info = note.userInfo ?? [:]
                MainActor.assumeIsolated { if let self { action(self, info) } }
            })
        }
        on(AVAudioSession.routeChangeNotification) { me, info in
            let reason = (info[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            let previous = me.output
            me.refreshRoute()
            if me.isMonitoring, !me.mayMonitor { me.isMonitoring = false; me.restartIfNeeded(force: true) }
            // Unplugging headphones shouldn't blast the song out of the speaker.
            if reason == .oldDeviceUnavailable || (me.isRecording && me.output != previous) { me.onMustStop?() }
        }
        on(AVAudioSession.interruptionNotification) { me, info in
            let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            if type == .began { me.onMustStop?() } else { me.restartIfNeeded(force: false) }
        }
        on(.AVAudioEngineConfigurationChange) { me, _ in me.restartIfNeeded(force: false) }
        on(AVAudioSession.mediaServicesWereResetNotification) { me, _ in
            me.onMustStop?()
            me.restartIfNeeded(force: true)
        }
        on(UIApplication.didEnterBackgroundNotification) { me, _ in
            // Keep going in the background only while there is something to hear or record.
            if !me.renderer.isPlaying, !me.isRecording { me.isMonitoring = false; me.isTuning = false; me.tearDown() }
        }
    }

    private func restartIfNeeded(force: Bool) {
        guard let engine, force || !engine.isRunning else { return }
        if isRecording { onMustStop?() }
        try? rebuild()
    }

    private func refreshRoute() {
        let route = session.currentRoute
        let port = route.outputs.first
        output = switch port?.portType {
        case .headphones?, .lineOut?: .wired
        case .usbAudio?: .usb
        case .bluetoothA2DP?, .bluetoothLE?, .bluetoothHFP?: .bluetooth
        case .builtInSpeaker?, .builtInReceiver?, nil: .speaker
        default: .other
        }
        outputName = port?.portName ?? "Speaker"
        inputs = (session.availableInputs ?? []).map { InputOption(id: $0.uid, name: $0.portName, isPhoneMic: $0.portType == .builtInMic) }
        inputID = route.inputs.first?.uid ?? inputs.first(where: \.isPhoneMic)?.id ?? ""
        inputChannelCount = max(1, session.inputNumberOfChannels)
        calibration = defaults.double(forKey: calibrationKey)
    }
}
