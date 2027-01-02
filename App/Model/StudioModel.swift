import Foundation
import StudioCore
import SwiftUI

/// One open song: what's in it, what's playing, and everything the screens can do to it.
@MainActor @Observable
final class StudioModel {
    enum Transport: Equatable { case stopped, playing, recording }
    /// What's open beside the song. Effects are for one track, or for the whole song when there's no track.
    enum Panel: Equatable { case tempo, tuner, sound, export, effects(UUID?) }

    struct LiveTake {
        var track: UUID
        var start: Int64
        var end: Int64?
        /// Measured at the start, because unplugging headphones mid-take changes what iOS reports.
        var latency: Double
        /// Set when recording take after take over a loop.
        var loop: Range<Int64>?
        /// The whole song's speed, which can't change until the take is done.
        var rate = 1.0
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
    var selectedTrack: UUID? {
        // Open effects follow you from track to track.
        didSet {
            if case .effects(.some(let old)) = panel, old != selectedTrack { panel = selectedTrack.map { .effects($0) } }
            loadLiveEffects()
        }
    }
    var panel: Panel?
    var isMixing = false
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
    @ObservationIgnored private var lastHeard: Int64 = 0
    @ObservationIgnored private var isWaitingForSound = false
    @ObservationIgnored private var beforeDouble: Project?
    /// The song as it was when a clip drag began. Every step is worked out from here,
    /// so passing over other clips on the way doesn't cut them.
    @ObservationIgnored private var beforeDrag: Project?
    private(set) var isProcessing = false
    /// Reversed and varispeed copies made since the song was opened.
    @ObservationIgnored private var processedFiles: Set<String> = []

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
        // In the background, so the song can be looked through and edited right away.
        Task { do { try await audio.prepare() } catch is CancellationError {} catch { problem = error.localizedDescription } }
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
        // A take may still be finishing; never walk away from it, or leave files from half-done work behind.
        while isSwitching || isProcessing { try? await Task.sleep(for: .milliseconds(30)) }
        ticker?.cancel()
        audio.onMustStop = nil
        audio.shutDown()
        saveNow()
        // Undo ends here, so copies that nothing uses anymore can go. Recordings are never touched.
        for file in processedFiles.subtracting(project.files) { try? FileManager.default.removeItem(at: folder.audioURL(file)) }
    }

    private func loadAudio() {
        var missing: [String] = []
        for file in project.files where sources[file] == nil {
            do { try addSource(file) } catch { missing.append(file) }
        }
        for t in project.tracks.indices {
            guard let file = project.tracks[t].frozen else { continue }
            processedFiles.insert(file)
            // Nothing is lost without it: the track just plays from its clips and effects again.
            if missing.contains(file) { project.tracks[t].frozen = nil; missing.removeAll { $0 == file } }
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

    func editTrack(_ id: UUID, _ key: String? = nil, _ change: (inout Track) -> Void) {
        edit(key) { p in if let t = p.trackIndex(id) { change(&p.tracks[t]) } }
    }

    /// Shows the effects on a track, or on the whole song. Asking again closes them.
    func openEffects(on track: UUID?) {
        guard transport != .recording else { return }
        if panel == .effects(track) { panel = nil; return }
        if let track { selectedTrack = track }
        panel = .effects(track)
    }

    /// Settings that undo shouldn't touch, like the metronome.
    private func adjust(_ change: (inout Project) -> Void) {
        endClipDrag()
        var new = project
        change(&new)
        if new != project { apply(new) }
    }

    private func apply(_ new: Project) {
        var new = new
        new.thaw(since: project)
        let leavesNormalSpeed = project.semitones == 0 && new.semitones != 0
        project = new
        project.modified = Date()
        canUndo = history.canUndo; canRedo = history.canRedo
        if project.clip(selectedClip) == nil { selectedClip = nil }
        if project.trackIndex(selectedTrack) == nil { selectedTrack = project.tracks.first?.id }
        pushToEngine()
        // The engine only bends the speed of playback that started out that way, so start it again from here.
        if leavesNormalSpeed, transport == .playing { seek(to: playhead) }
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
        audio.renderer.load(project, sources: sources, metronome: project.metronome, useLoop: transport != .recording || liveTake?.loop != nil)
        loadLiveEffects()
    }

    /// What you play is heard through the track you'd record it on.
    private func loadLiveEffects() {
        audio.live.load(project.trackIndex(selectedTrack).map { project.tracks[$0].effects } ?? [], tempo: project.tempo)
    }

    /// Turns a track into plain audio for the time being, so its effects take no work to play. Again turns it back.
    func toggleFreeze(_ id: UUID) {
        guard transport != .recording, !isProcessing, busy == nil, let t = project.trackIndex(id) else { return }
        if project.tracks[t].frozen != nil { editTrack(id) { $0.frozen = nil }; return }
        isProcessing = true; busy = "Freezing…"
        let song = project, sources = sources, file = "frozen \(UUID().uuidString).wav", url = folder.audioURL(file)
        Task {
            defer { busy = nil; isProcessing = false }
            do {
                try await Task.detached(priority: .userInitiated) { try Exporter.freeze(id, of: song, sources: sources, to: url) }.value
                processedFiles.insert(file)
                // Changed while it was working, so it no longer matches.
                guard let now = project.trackIndex(id), project.tracks[now].clips == song.tracks[t].clips,
                      project.tracks[now].effects == song.tracks[t].effects, project.tempo == song.tempo else { return }
                try addSource(file)
                editTrack(id) { $0.frozen = file }
            } catch { problem = error.localizedDescription }
        }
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

    /// Changes a clip's speed or flips it. The app plays a processed copy, so the recording itself never changes.
    func processSelectedClip(semitones: Double? = nil, flip: Bool = false) {
        guard let id = selectedClip, transport != .recording, !isProcessing, busy == nil, let at = project.clip(id) else { return }
        let clip = project.tracks[at.track].clips[at.clip]
        let semitones = Varispeed.clamp(semitones ?? clip.semitones), isReversed = clip.isReversed != flip
        guard semitones != clip.semitones || isReversed != clip.isReversed else { return }
        isProcessing = true
        Task {
            // Most clips take a moment too short to mention.
            let notice = Task { try? await Task.sleep(for: .seconds(0.4)); if !Task.isCancelled { busy = "Processing…" } }
            defer { notice.cancel(); busy = nil; isProcessing = false }
            do {
                let original = clip.original ?? clip.file
                let source = try sources[original] ?? AudioSource(wav: folder.audioURL(original))
                let file = Varispeed.fileName(original, semitones: semitones, isReversed: isReversed)
                if sources[file] == nil {
                    let url = folder.audioURL(file)
                    if !FileManager.default.fileExists(atPath: url.path) {
                        try await Task.detached(priority: .userInitiated) {
                            try Varispeed.render(source, rate: Varispeed.rate(semitones), isReversed: isReversed, to: url)
                        }.value
                        processedFiles.insert(file)
                    }
                    try addSource(file)
                }
                edit { $0.process(id, file: file, original: original, originalLength: source.frameCount, semitones: semitones, isReversed: isReversed) }
            } catch { problem = error.localizedDescription }
        }
    }

    func chooseTake(_ index: Int) {
        guard let id = selectedClip else { return }
        edit { $0.choose(take: index, for: id) }
    }

    func keepOnlyCurrentTake() {
        guard let id = selectedClip else { return }
        edit { $0.keepOnlyCurrentTake(of: id) }
    }

    /// Speeds up or slows down the whole song, like the speed knob on a tape machine.
    func setSongSpeed(_ semitones: Double) {
        guard transport != .recording else { return }
        edit("song speed") { $0.semitones = Varispeed.clamp(semitones) }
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
        project.thaw(since: before)
        apply(project)
        if let at = project.clip(selectedClip) { selectedTrack = project.tracks[at.track].id }
    }

    // MARK: Playing

    func togglePlay() { transport == .stopped ? play() : stop() }

    func play() {
        guard transport == .stopped, !isSwitching, !isWaitingForSound else { return }
        if audio.isReady { startPlaying(); return }
        isWaitingForSound = true
        Task {
            let message = "Starting sound…"
            let notice = Task { try? await Task.sleep(for: .seconds(0.6)); if !Task.isCancelled, busy == nil { busy = message } }
            defer { notice.cancel(); if busy == message { busy = nil }; isWaitingForSound = false }
            do { try await audio.prepare() } catch is CancellationError { return } catch { problem = error.localizedDescription; return }
            // A recording may have begun during the wait.
            if transport == .stopped, !isSwitching { startPlaying() }
        }
    }

    private func startPlaying() {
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
        // With the loop on, it goes round and round and every pass is kept.
        var start = start, loop: Range<Int64>?
        if end == nil, let l = project.loop, l.isOn, l.end - l.start >= frames(seconds: 0.5) { loop = l.start..<l.end; start = l.start }
        transport = .recording
        liveTake = LiveTake(track: track.id, start: start, end: end, latency: audio.latency, loop: loop, rate: project.rate)
        pushToEngine()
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
        // Lets go of the microphone. The take is kept without waiting for it.
        Task { try? await audio.prepare() }
        pushToEngine()
        guard let recorded, let anchor else {
            abandonTake()
            problem = problem ?? "Nothing came in from the microphone, so there's no take to keep. Check “Record with” in the headphones panel and try again."
            return
        }
        do {
            let file = try await normalize(recorded, rate: take.rate)
            try addSource(file)
            let timing = RecordingTiming(firstSampleHost: recorded.firstSampleHost, anchor: anchor, latency: latency, rate: take.rate)
            let name = project.tracks.first { $0.id == take.track }?.name ?? "Take"
            let length = sources[file]?.frameCount ?? 0
            let made = take.loop.map { timing.takes(name: name, file: file, recorded: length, loop: $0) }
                ?? timing.clip(name: name, file: file, recorded: length, start: take.start, end: take.end ?? max(stoppedAt, take.start))
            guard let clip = made else {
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
    /// One sung along to a slowed-down song is sped up to match, so it plays at the right speed in the song.
    private func normalize(_ take: RecordedFile, rate: Double) async throws -> String {
        guard take.sampleRate != studioSampleRate || rate != 1 else { return take.url.lastPathComponent }
        let name = folder.newAudioName(take.url.deletingPathExtension().lastPathComponent)
        let target = folder.audioURL(name)
        try await Task.detached {
            if rate == 1 { try AudioFiles.convert(take.url, to: target); return }
            var source = take.url
            let converted = target.appendingPathExtension("converted")
            defer { try? FileManager.default.removeItem(at: converted) }
            if take.sampleRate != studioSampleRate { try AudioFiles.convert(take.url, to: converted); source = converted }
            try Varispeed.render(AudioSource(wav: source), rate: 1 / rate, isReversed: false, to: target)
        }.value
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
        let heard = now - frames(seconds: audio.outputLatency * project.rate)
        playhead = max(heard, min(now, playStart))
        if playhead > reach { reach = playhead + frames(seconds: 30) }
        // Once over it stays over, even when a loop comes back to where it began.
        let counting = isCountingIn && transport == .recording && now <= playStart
        if counting != isCountingIn { isCountingIn = counting }

        for track in project.tracks { levels[track.id] = decay(levels[track.id], renderer.takeLevel(track: track.id)) }
        masterLevel = decay(masterLevel, renderer.takeMasterLevel())

        if transport == .recording { tickRecording(now) } else if project.loop?.isOn != true, playStart < project.end, isOver(now) {
            stop()
            playhead = playStart
        }
    }

    /// Past the last clip, with echoes and reverb given time to die away.
    private func isOver(_ now: Int64) -> Bool {
        guard now > project.end + 24_000 else { lastHeard = now; return false }
        if max(masterLevel.left, masterLevel.right) > 0.001 { lastHeard = now }
        // A slow echo can be silent for a couple of seconds between repeats.
        return now > project.end + project.tail || now > lastHeard + 130_000
    }

    private func tickRecording(_ now: Int64) {
        inputLevel = max(audio.recorder.takeLevel(), inputLevel * 0.85)
        if var take = liveTake {
            if take.fileStart == nil, let host = audio.recorder.firstSampleHost, let anchor {
                take.fileStart = RecordingTiming(firstSampleHost: host, anchor: anchor, latency: take.latency, rate: take.rate).fileStart
                take.framesPerPeak = Double(Waveform.baseBin) * studioSampleRate / audio.recorder.recentSamples().sampleRate * take.rate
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
