import Foundation
import StudioCore
import SwiftUI

/// One open song: what's in it, what's playing, and everything the screens can do to it.
@MainActor @Observable
final class StudioModel {
    enum Transport: Equatable { case stopped, playing, recording }

    struct LiveTake {
        var track: UUID
        var start: Int64
        var end: Int64?
        /// Measured at the start, because unplugging headphones mid-take changes what iOS reports.
        var latency: Double
        var fileStart: Int64?
        /// Timeline frames for each drawn peak.
        var framesPerPeak = Double(Waveform.baseBin)
        var waveform = Waveform()
        var peaks = 0
    }

    @ObservationIgnored let store: ProjectStore
    @ObservationIgnored let audio: AudioController
    let folder: ProjectFolder

    private(set) var project: Project
    private(set) var transport = Transport.stopped
    /// Where the song is as heard, allowing for headphone delay.
    private(set) var playhead: Int64 = 0
    private(set) var isCountingIn = false
    /// How far the timeline must scroll. Moves in big steps so the timeline isn't rebuilt on every frame.
    private(set) var reach: Int64 = 0
    private(set) var liveTake: LiveTake?
    private(set) var levels: [UUID: StereoLevel] = [:]
    private(set) var masterLevel = StereoLevel.zero
    private(set) var inputLevel: Float = 0
    private(set) var waveforms: [String: Waveform] = [:]
    private(set) var busy: String?
    var selectedClip: UUID?
    var selectedTrack: UUID?
    var problem: String?
    /// What clips and the playhead line up with.
    var snap = Snap(rawValue: UserDefaults.standard.string(forKey: "snap") ?? "") ?? .beat {
        didSet { UserDefaults.standard.set(snap.rawValue, forKey: "snap") }
    }

    @ObservationIgnored private var sources: [String: AudioSource] = [:]
    @ObservationIgnored private var history = UndoStack()
    private(set) var canUndo = false
    private(set) var canRedo = false
    @ObservationIgnored private var editKey: String?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var playStart: Int64 = 0
    @ObservationIgnored private var playAsked = 0.0
    @ObservationIgnored private var anchor: ClockAnchor?
    @ObservationIgnored private var isSwitching = false
    @ObservationIgnored private var beforeDouble: Project?
    /// The song as it was when a clip drag began. Every step is worked out from here,
    /// so passing over other clips on the way doesn't cut them.
    @ObservationIgnored private var beforeDrag: Project?

    init(folder: ProjectFolder, store: ProjectStore, audio: AudioController) throws {
        self.folder = folder; self.store = store; self.audio = audio
        project = try store.load(folder)
        selectedTrack = project.tracks.first?.id
        loadAudio()
    }

    // MARK: Opening and closing

    func appear() {
        audio.onMustStop = { [weak self] in self?.stop() }
        pushToEngine()
        do { try audio.start() } catch { problem = error.localizedDescription }
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    func close() async {
        endClipDrag()
        await stopAndWait()
        // A take may still be finishing; never walk away from it.
        while isSwitching { try? await Task.sleep(for: .milliseconds(30)) }
        ticker?.cancel()
        audio.onMustStop = nil
        audio.shutDown()
        saveNow()
    }

    private func loadAudio() {
        var missing: [String] = []
        for file in Set(project.tracks.flatMap(\.clips).map(\.file)) where sources[file] == nil {
            do { try addSource(file) } catch { missing.append(file) }
        }
        if !missing.isEmpty {
            problem = "Some audio in this song couldn't be found, so those clips will be silent: \(missing.sorted().joined(separator: ", "))"
        }
    }

    private func addSource(_ file: String) throws {
        let source = try AudioSource(wav: folder.audioURL(file))
        guard source.sampleRate == studioSampleRate else { throw WavError.unsupported }
        sources[file] = source
        Task { waveforms[file] = await Task.detached(priority: .userInitiated) { Waveform(source: source) }.value }
    }

    // MARK: Editing

    /// Changes the song with undo. Edits sharing a `key`, such as one fader drag, undo as a single step.
    func edit(_ key: String? = nil, _ change: (inout Project) -> Void) {
        endClipDrag()
        var new = project
        change(&new)
        guard new != project else { return }
        if key == nil || key != editKey { history.record(project) }
        editKey = key
        apply(new)
    }

    func endGesture() { editKey = nil }

    /// Settings that undo shouldn't touch, like the metronome.
    private func adjust(_ change: (inout Project) -> Void) {
        endClipDrag()
        var new = project
        change(&new)
        if new != project { apply(new) }
    }

    private func apply(_ new: Project) {
        project = new
        project.modified = Date()
        canUndo = history.canUndo; canRedo = history.canRedo
        if project.clip(selectedClip) == nil { selectedClip = nil }
        if project.trackIndex(selectedTrack) == nil { selectedTrack = project.tracks.first?.id }
        pushToEngine()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    func saveNow() {
        saveTask?.cancel()
        do { try store.save(project, in: folder) } catch { problem = "The song couldn't be saved: \(error.localizedDescription)" }
    }

    private func pushToEngine() {
        audio.renderer.load(project, sources: sources, metronome: project.metronome, useLoop: transport != .recording)
    }

    func undo() { endClipDrag(); guard transport != .recording, let p = history.undo(project) else { return }; restore(p) }
    func redo() { endClipDrag(); guard transport != .recording, let p = history.redo(project) else { return }; restore(p) }

    private func restore(_ p: Project) {
        editKey = nil
        var p = p
        p.metronome = project.metronome; p.countIn = project.countIn
        apply(p)
    }

    func toggleMetronome() { adjust { $0.metronome.toggle() } }
    func toggleCountIn() { adjust { $0.countIn.toggle() } }

    func toggleLoop() {
        adjust { p in
            if p.loop != nil { p.loop?.isOn.toggle(); return }
            let bar = p.tempo.barBeat(at: playhead).bar
            p.loop = LoopRegion(isOn: true, start: p.tempo.frame(bar: bar), end: p.tempo.frame(bar: bar + 4))
        }
    }

    func moveLoop(start: Int64? = nil, end: Int64? = nil) {
        adjust { p in
            guard var loop = p.loop else { return }
            if let start, start < loop.end { loop.start = start }
            if let end, end > loop.start { loop.end = end }
            p.loop = loop
        }
    }

    func addTrack() {
        guard project.canAddTrack else { problem = "A song can have up to \(Project.maxTracks) tracks."; return }
        edit { selectedTrack = $0.addTrack() }
    }

    func deleteTrack(_ id: UUID) { edit { $0.tracks.removeAll { $0.id == id } } }

    func deleteSelectedClip() {
        guard let id = selectedClip else { return }
        edit { p in for t in p.tracks.indices { p.tracks[t].clips.removeAll { $0.id == id } } }
    }

    /// Slides a take earlier or later by a few milliseconds.
    func nudge(milliseconds: Double) {
        guard let id = selectedClip else { return }
        edit("nudge \(id)") { p in
            guard let at = p.clip(id) else { return }
            p.move(id, to: p.tracks[at.track].clips[at.clip].start + frames(seconds: milliseconds / 1000), snap: .off)
        }
    }

    func splitSelectedClip() {
        guard let id = selectedClip, project.canSplit(id, at: playhead) else { return }
        var right: UUID?
        edit { right = $0.split(id, at: playhead) }
        if let right { selectedClip = right }
    }

    func duplicateSelectedClip() {
        guard let id = selectedClip else { return }
        var copy: UUID?
        edit { copy = $0.duplicate(id) }
        if let copy { selectedClip = copy }
    }

    func snapped(_ frame: Int64) -> Int64 { project.tempo.snapped(frame, to: snap) }

    /// How much audio there is behind a clip, for trimming it back out.
    func sourceLength(_ clip: Clip) -> Int64 { sources[clip.file]?.frameCount ?? clip.sourceOffset + clip.length }

    func beginClipDrag() {
        guard transport != .recording, beforeDrag == nil else { return }
        editKey = nil
        beforeDrag = project
    }

    /// Shows a drag in progress. It's heard, saved and added to undo once, when the finger lifts.
    func dragClip(_ change: (inout Project) -> Void) {
        guard var new = beforeDrag else { return }
        change(&new)
        if new.tracks != project.tracks { project.tracks = new.tracks }
    }

    func endClipDrag() {
        guard let before = beforeDrag else { return }
        beforeDrag = nil
        guard project.tracks != before.tracks else { return }
        var recorded = project
        recorded.tracks = before.tracks
        history.record(recorded)
        apply(project)
        if let at = project.clip(selectedClip) { selectedTrack = project.tracks[at.track].id }
    }

    // MARK: Playing

    func togglePlay() { transport == .stopped ? play() : stop() }

    func play() {
        guard transport == .stopped, !isSwitching else { return }
        do { try audio.start() } catch { problem = error.localizedDescription; return }
        transport = .playing
        pushToEngine()
        startClock(at: playhead)
        audio.renderer.play(from: playhead)
    }

    private func startClock(at frame: Int64) {
        for source in sources.values { source.preload(from: 0, count: source.frameCount) }
        playStart = frame
        playAsked = HostClock.now
        anchor = nil
    }

    func seek(to frame: Int64) {
        guard transport != .recording else { return }
        playhead = max(0, frame)
        if transport == .playing {
            startClock(at: playhead)
            audio.renderer.play(from: playhead)
        }
    }

    func returnToStart() { seek(to: 0) }

    func stop() { Task { await stopAndWait() } }

    private func stopAndWait() async {
        switch transport {
        case .stopped: return
        case .playing:
            transport = .stopped
            audio.renderer.stop(at: playhead)
        case .recording: await finishTake()
        }
        levels = [:]; masterLevel = .zero
    }

    // MARK: Recording

    func toggleRecord() {
        if transport == .recording { stop(); return }
        Task { await record(from: playhead, until: nil) }
    }

    /// Records the selected clip's part again, panned to the other side.
    func quickDouble() {
        guard let id = selectedClip, transport != .recording, !isSwitching else { return }
        guard project.canAddTrack else { problem = "A song can have up to \(Project.maxTracks) tracks."; return }
        let before = project
        var target: DoubleTarget?
        edit { target = $0.prepareDouble(of: id) }
        guard let target else { return }
        selectedTrack = target.track
        Task { await record(from: target.start, until: target.end, undoing: before) }
    }

    private func record(from start: Int64, until end: Int64?, undoing before: Project? = nil) async {
        endClipDrag()
        guard !isSwitching else { return }
        isSwitching = true
        defer { isSwitching = false }
        if transport == .playing { transport = .stopped; audio.renderer.stop(at: start) }
        if project.tracks.isEmpty { addTrack() }
        guard let track = project.tracks.first(where: { $0.id == selectedTrack }) ?? project.tracks.first else { return }
        let url = folder.audioURL(folder.newAudioName(track.name))
        do {
            try await audio.beginRecording(to: url)
        } catch {
            if before != nil { undo() }
            problem = error.localizedDescription
            return
        }
        beforeDouble = before
        selectedClip = nil
        transport = .recording
        pushToEngine()
        liveTake = LiveTake(track: track.id, start: start, end: end, latency: audio.latency)
        playhead = start
        isCountingIn = project.countIn
        startClock(at: start)
        audio.renderer.play(from: start, countIn: project.countIn ? project.tempo.countIn(before: start) : nil)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func finishTake() async {
        guard let take = liveTake, !isSwitching else { return }
        isSwitching = true
        defer { isSwitching = false }
        let stoppedAt = audio.renderer.currentFrame
        let anchor = self.anchor ?? audio.renderer.clockAnchor.flatMap { $0.hostSeconds > playAsked ? $0 : nil }
        let latency = take.latency
        audio.renderer.stop(at: take.start)
        // The last notes are still on their way through the headphones and mic, so wait for them.
        try? await Task.sleep(for: .seconds(max(0, latency) + 0.15))
        UIApplication.shared.isIdleTimerDisabled = false
        transport = .stopped
        liveTake = nil
        isCountingIn = false
        playhead = take.start

        var recorded: RecordedFile?
        do { recorded = try audio.finishRecording() } catch { problem = error.localizedDescription }
        let failure = audio.recorder.failure
        try? audio.start()
        pushToEngine()
        guard let recorded, let anchor else {
            abandonTake()
            problem = problem ?? "Nothing came in from the microphone, so there's no take to keep. Check “Record with” in the headphones panel and try again."
            return
        }
        do {
            let file = try await normalize(recorded)
            try addSource(file)
            let timing = RecordingTiming(firstSampleHost: recorded.firstSampleHost, anchor: anchor, latency: latency)
            let name = project.tracks.first { $0.id == take.track }?.name ?? "Take"
            guard let clip = timing.clip(name: name, file: file, recorded: sources[file]?.frameCount ?? 0,
                                         start: take.start, end: take.end ?? max(stoppedAt, take.start)) else {
                sources[file] = nil
                try? FileManager.default.removeItem(at: folder.audioURL(file))
                abandonTake()
                return
            }
            let add: (inout Project) -> Void = { p in
                if let t = p.trackIndex(take.track) { p.tracks[t].punchIn(clip) }
            }
            // A double is one action to the user, so it should undo in one step.
            if beforeDouble != nil { adjust(add) } else { edit(nil, add) }
            beforeDouble = nil
            selectedClip = clip.id
            saveNow()
        } catch {
            abandonTake()
            problem = error.localizedDescription
        }
        if let failure { problem = "Recording stopped early: \(failure.localizedDescription) Everything up to that point was kept." }
    }

    private func abandonTake() {
        if beforeDouble != nil { beforeDouble = nil; undo() }
    }

    /// Takes are kept at the project's rate. Some audio interfaces record at others.
    private func normalize(_ take: RecordedFile) async throws -> String {
        guard take.sampleRate != studioSampleRate else { return take.url.lastPathComponent }
        let name = folder.newAudioName(take.url.deletingPathExtension().lastPathComponent)
        let target = folder.audioURL(name)
        try await Task.detached { try AudioFiles.convert(take.url, to: target) }.value
        try? FileManager.default.removeItem(at: take.url)
        return name
    }

    // MARK: Import, export, calibration

    func importAudio(_ url: URL) async {
        guard transport != .recording, busy == nil else { return }
        guard project.canAddTrack else { problem = "A song can have up to \(Project.maxTracks) tracks."; return }
        busy = "Importing…"
        defer { busy = nil }
        let name = url.deletingPathExtension().lastPathComponent
        let file = folder.newAudioName(name)
        let target = folder.audioURL(file)
        do {
            try await Task.detached {
                let secured = url.startAccessingSecurityScopedResource()
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                try AudioFiles.convert(url, to: target)
            }.value
            try addSource(file)
            let clip = Clip(name: name, file: file, start: playhead, length: sources[file]?.frameCount ?? 0)
            edit { p in
                // An untouched first track is the natural home for the beat.
                if p.tracks.count == 1, p.tracks[0].clips.isEmpty {
                    p.tracks[0].name = name; p.tracks[0].clips = [clip]
                    p.addTrack()
                } else if let id = p.addTrack(name: name), let t = p.trackIndex(id) {
                    p.tracks[t].clips = [clip]
                }
            }
            if let empty = project.tracks.first(where: { $0.clips.isEmpty }) { selectedTrack = empty.id }
            selectedClip = clip.id
        } catch { problem = error.localizedDescription }
    }

    func export(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        await stopAndWait()
        let project = project, sources = sources
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Export", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(self.folder.id + ".wav")
        let work = Task.detached { try Exporter.writeWav(project, sources: sources, to: url, progress: progress) }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        return url
    }

    func calibrate() async throws {
        await stopAndWait()
        defer { pushToEngine() }
        try await audio.calibrate()
    }

    // MARK: Clock

    /// Reads the engine's state for the screen, about 60 times a second.
    private func tick() {
        guard transport != .stopped else {
            if audio.isMonitoring { inputLevel = max(audio.recorder.takeLevel(), inputLevel * 0.85) } else if inputLevel != 0 { inputLevel = 0 }
            return
        }
        let renderer = audio.renderer
        if anchor == nil, let a = renderer.clockAnchor, a.hostSeconds > playAsked { anchor = a }
        guard anchor != nil else { return }

        let now = renderer.currentFrame
        let heard = now - frames(seconds: audio.outputLatency)
        playhead = max(heard, min(now, playStart))
        if playhead > reach { reach = playhead + frames(seconds: 30) }
        let counting = transport == .recording && project.countIn && now <= playStart
        if counting != isCountingIn { isCountingIn = counting }

        for track in project.tracks { levels[track.id] = decay(levels[track.id], renderer.takeLevel(track: track.id)) }
        masterLevel = decay(masterLevel, renderer.takeMasterLevel())

        if transport == .recording { tickRecording(now) } else if project.loop?.isOn != true, playStart < project.end, now > project.end + 24_000 {
            stop()
            playhead = playStart
        }
    }

    private func tickRecording(_ now: Int64) {
        inputLevel = max(audio.recorder.takeLevel(), inputLevel * 0.85)
        if var take = liveTake {
            if take.fileStart == nil, let host = audio.recorder.firstSampleHost, let anchor {
                take.fileStart = RecordingTiming(firstSampleHost: host, anchor: anchor, latency: take.latency).fileStart
                take.framesPerPeak = Double(Waveform.baseBin) * studioSampleRate / audio.recorder.recentSamples().sampleRate
            }
            let new = audio.recorder.takePeaks()
            if !new.isEmpty { take.waveform.append(new); take.peaks += new.count }
            liveTake = take
            if let end = take.end, now >= end, !isSwitching { stop() }
        }
        if audio.recorder.failure != nil, !isSwitching { stop() }
    }

    private func decay(_ old: StereoLevel?, _ new: StereoLevel) -> StereoLevel {
        StereoLevel(left: max(new.left, (old?.left ?? 0) * 0.88), right: max(new.right, (old?.right ?? 0) * 0.88))
    }
}
