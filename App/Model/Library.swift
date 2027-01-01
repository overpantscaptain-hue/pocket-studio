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
    static func install(in store: ProjectStore) {
        for song in store.list() where song.name.hasPrefix("Demo") { try? store.delete(song.folder) }
        var project = Project(name: "Demo song", tempo: TempoMap(bpm: 92))
        project.tempo.setSignature(TimeSignature(7, 8), atBar: 4)
        guard let folder = try? store.create(project) else { return }
        let parts: [(String, Double, Double, Float)] = [("Acoustic guitar", 110, 2, -0.7), ("Vocals", 220, 3.1, 0), ("Tape loop", 55, 0.9, 0.5)]
        for (i, part) in parts.enumerated() {
            let count = Int(studioSampleRate) * (10 + i * 3)
            let wave = (0..<count).map { n -> Float in
                let t = Double(n) / studioSampleRate
                return Float(sin(2 * .pi * part.1 * t) * exp(-(t * part.2).truncatingRemainder(dividingBy: 1) * 4) * 0.5)
            }
            let file = folder.newAudioName(part.0)
            guard let writer = try? WavWriter(url: folder.audioURL(file), channels: 1) else { continue }
            try? writer.write(wave)
            try? writer.close()
            let clip = Clip(name: part.0, file: file, start: Int64(i) * 96_000, length: Int64(count))
            project.addTrack(name: part.0)
            project.tracks[i].clips = [clip]
            project.tracks[i].pan = part.3
        }
        try? store.save(project, in: folder)
    }
}
#endif
