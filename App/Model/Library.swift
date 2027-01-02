import Foundation
import StudioCore

/// The list of songs on the phone.
@MainActor @Observable
final class Library {
    @ObservationIgnored let store: ProjectStore
    @ObservationIgnored let audio = AudioController()
    private(set) var songs: [ProjectSummary] = []
    var problem: String?

    init() {
        store = ProjectStore(root: URL.documentsDirectory)
        #if DEBUG
        if CommandLine.arguments.contains("-demoSong") { DemoSong.install(in: store) }
        #endif
        refresh()
    }

    func refresh() { songs = store.list() }

    func create() -> ProjectFolder? {
        let names = Set(songs.map(\.name))
        var n = 1
        while names.contains("Song \(n)") { n += 1 }
        var song = Project(name: "Song \(n)")
        song.addTrack()
        return attempt { try store.create(song) }
    }

    func rename(_ song: ProjectSummary, to name: String) { attempt { try store.rename(song.folder, to: name) } }
    func duplicate(_ song: ProjectSummary) { attempt { try store.duplicate(song.folder) } }
    func delete(_ song: ProjectSummary) { attempt { try store.delete(song.folder) } }

    @discardableResult
    private func attempt<T>(_ work: () throws -> T) -> T? {
        defer { refresh() }
        do { return try work() } catch { problem = error.localizedDescription; return nil }
    }
}

#if DEBUG
/// A made-up song used to check the screens automatically on the build server.
enum DemoSong {
    private struct Part {
        var name: String, pitch: Double, notesPerSecond: Double, decay: Double, grit: Double, pan: Float, volume: Float
        /// Start and length in seconds.
        var clips: [(Double, Double)]
    }

    static func install(in store: ProjectStore) {
        for song in store.list() where song.name.hasPrefix("Demo") { try? store.delete(song.folder) }
        var project = Project(name: "Demo song", tempo: TempoMap(bpm: 92))
        project.tempo.setSignature(TimeSignature(7, 8), atBar: 4)
        guard let folder = try? store.create(project) else { return }
        let parts = [
            Part(name: "Acoustic L", pitch: 110, notesPerSecond: 3.07, decay: 3, grit: 0.25, pan: -0.7, volume: 0.9, clips: [(0, 20.9), (23.5, 14)]),
            Part(name: "Acoustic R", pitch: 111, notesPerSecond: 3.07, decay: 3.4, grit: 0.25, pan: 0.7, volume: 0.9, clips: [(0, 20.9)]),
            Part(name: "Vocal", pitch: 220, notesPerSecond: 0.9, decay: 1.6, grit: 0.12, pan: 0, volume: 1, clips: [(5.2, 7.4), (14.1, 11)]),
            Part(name: "Vocal double", pitch: 221, notesPerSecond: 0.9, decay: 1.7, grit: 0.12, pan: 0.35, volume: 0.6, clips: [(5.2, 7.4)]),
            Part(name: "Fuzz bass", pitch: 55, notesPerSecond: 1.53, decay: 0.5, grit: 0.5, pan: 0, volume: 0.8, clips: [(10.4, 20)]),
            Part(name: "Tape loop", pitch: 82, notesPerSecond: 6.1, decay: 6, grit: 0.7, pan: -0.3, volume: 0.5, clips: [(2.6, 5.2), (13, 9)]),
        ]
        for (i, part) in parts.enumerated() {
            guard let id = project.addTrack(name: part.name), let t = project.trackIndex(id) else { continue }
            project.tracks[t].pan = part.pan; project.tracks[t].volume = part.volume
            project.tracks[t].isMuted = part.name == "Tape loop"
            if part.name.hasPrefix("Acoustic") { project.tracks[t].effects = EffectPreset.all[0].make() }
            for (start, length) in part.clips {
                let file = folder.newAudioName(part.name)
                guard let writer = try? WavWriter(url: folder.audioURL(file), channels: 1) else { continue }
                try? writer.write(wave(part, seconds: length, seed: UInt64(i * 31 + Int(start) + 7)))
                try? writer.close()
                project.tracks[t].clips.append(Clip(name: part.name, file: file, start: frames(seconds: start), length: writer.frameCount, isTake: true))
            }
        }
        try? store.save(project, in: folder)
    }

    private static func wave(_ part: Part, seconds: Double, seed: UInt64) -> [Float] {
        var state = seed
        func random() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 40) / Double(1 << 24) }
        let note = Int(studioSampleRate / part.notesPerSecond)
        var loudness = 0.0
        return (0..<Int(seconds * studioSampleRate)).map { n in
            if n % note == 0 { loudness = 0.35 + random() * 0.55 }
            let t = Double(n) / studioSampleRate, since = Double(n % note) / studioSampleRate
            let tone = sin(2 * .pi * part.pitch * t) * 0.6 + sin(2 * .pi * part.pitch * 3.01 * t) * 0.25
            // One take is recorded too loud for a moment, to show the warning.
            if part.name == "Acoustic L", (307_000..<309_000).contains(n) { return n % 2 == 0 ? 1 : -1 }
            return Float((tone * (1 - part.grit) + (random() * 2 - 1) * part.grit) * loudness * exp(-since * part.decay) * min(1, since * 200))
        }
    }
}
#endif
