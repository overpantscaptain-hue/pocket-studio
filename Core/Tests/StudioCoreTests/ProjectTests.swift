import Foundation
import Testing
@testable import StudioCore

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct ProjectTests {
    @Test func punchInCutsOnlyWhatItCovers() {
        var track = Track(name: "V", clips: [Clip(name: "a", file: "a.wav", start: 0, sourceOffset: 50, length: 1000)])
        track.punchIn(Clip(name: "b", file: "b.wav", start: 300, length: 200))
        #expect(track.clips.map(\.start) == [0, 300, 500])
        #expect(track.clips.map(\.length) == [300, 200, 500])
        #expect(track.clips.map(\.sourceOffset) == [50, 0, 550])
        #expect(Set(track.clips.map(\.id)).count == 3)
        track.punchIn(Clip(name: "c", file: "c.wav", start: 0, length: 5000))
        #expect(track.clips.map(\.name) == ["c"])
    }

    @Test func doublePansTheTwoTakesApart() throws {
        let clip = Clip(name: "v", file: "v.wav", start: 100, length: 900)
        var p = Project(name: "S", tracks: [Track(name: "Vox", clips: [clip]), Track(name: "Gtr")])
        let prepared = p.prepareDouble(of: clip.id)
        let target = try #require(prepared)
        #expect(target.start == 100 && target.end == 1000)
        #expect(p.tracks.map(\.name) == ["Vox", "Vox double", "Gtr"])
        #expect(p.tracks[0].pan == -0.7 && p.tracks[1].pan == 0.7)
        #expect(p.tracks[1].id == target.track)
    }

    @Test func muteAndSolo() {
        var p = Project(name: "S", tracks: [Track(name: "1"), Track(name: "2", isSoloed: true), Track(name: "3", isMuted: true, isSoloed: true)])
        #expect(p.tracks.map(p.isAudible) == [false, true, false])
        p.tracks[1].isSoloed = false
        #expect(p.tracks.map(p.isAudible) == [true, true, false])
    }

    @Test func storeKeepsSongsSafe() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        var song = Project(name: "AC/DC: \"demo\"", tracks: [Track(name: "T", clips: [Clip(name: "c", file: "c.wav", start: 5, length: 9)])])
        song.tempo.setSignature(TimeSignature(7, 8), atBar: 3)
        var folder = try store.create(song)
        #expect(folder.id == "AC DC   demo")
        #expect(try store.load(folder).tracks == song.tracks)
        #expect(try store.load(folder).tempo == song.tempo)
        #expect(try store.create(song).id != folder.id)

        try store.save(song, in: folder)
        try Data("broken".utf8).write(to: folder.file)
        #expect(try store.load(folder).name == song.name)
        // Saving over a broken file must not replace the good backup with the broken one.
        try store.save(song, in: folder)
        #expect(try Data(contentsOf: folder.backup).count > 50)

        folder = try store.rename(folder, to: "New name")
        #expect(folder.id == "New name")
        #expect(try store.load(folder).name == "New name")
        try Data([1]).write(to: folder.audioURL("c.wav"))
        let copy = try store.duplicate(folder)
        #expect(FileManager.default.fileExists(atPath: copy.audioURL("c.wav").path))
        #expect(store.list().count == 3)
        #expect(store.list().first?.overview.first?.clips == [5..<14])
        try store.delete(copy)
        #expect(store.list().count == 2)
        #expect(try store.load(folder).name == "New name")
    }

    /// Written by build 9 itself, before clips had fades, speed or takes.
    @Test func songsFromBuild9StillOpen() throws {
        let saved = #"""
        {"countIn": true, "created": "2027-01-02T12:43:22Z", "format": 1, "masterVolume": 0.9, "metronome": true, "modified": "2027-01-02T12:43:22Z", "name": "Made in build 9", "tempo": {"bpm": 92, "changes": [{"bar": 0, "signature": {"beats": 4, "unit": 4}}]}, "tracks": [{"clips": [{"file": "Vocal 1.wav", "gain": 0.5, "id": "7A60BB93-EC00-4629-BE87-92C676A66465", "isTake": true, "length": 480000, "name": "Vocal", "sourceOffset": 4800, "start": 96000}, {"file": "Vocal 2.wav", "gain": 1, "id": "EF107D8E-4486-4E5A-9CDE-30C53E224292", "isTake": false, "length": 48000, "name": "Vocal", "sourceOffset": 0, "start": 600000}], "color": 0, "id": "C339A697-7493-4A6C-94DA-6C129A04FC78", "isMuted": false, "isSoloed": false, "name": "Vocal", "pan": -0.25, "volume": 0.8}, {"clips": [], "color": 0, "id": "2EB859E0-3BBB-49ED-9554-8934FAE49B3E", "isMuted": true, "isSoloed": false, "name": "Guitar", "pan": 0, "volume": 1}]}
        """#
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let folder = ProjectFolder(url: root.appendingPathComponent("Old song"))
        try FileManager.default.createDirectory(at: folder.audio, withIntermediateDirectories: true)
        try Data(saved.utf8).write(to: folder.file)
        let song = try store.load(folder)
        #expect(song.name == "Made in build 9" && song.tempo.bpm == 92 && song.masterVolume == 0.9)
        #expect(song.semitones == 0 && song.rate == 1)
        #expect(song.tracks.map(\.name) == ["Vocal", "Guitar"] && song.tracks.map(\.isMuted) == [false, true])
        #expect(song.tracks[0].volume == 0.8 && song.tracks[0].pan == -0.25)
        let clips = song.tracks[0].clips
        #expect(clips.map(\.file) == ["Vocal 1.wav", "Vocal 2.wav"])
        #expect(clips.map(\.start) == [96_000, 600_000] && clips.map(\.length) == [480_000, 48_000])
        #expect(clips.map(\.sourceOffset) == [4_800, 0] && clips.map(\.gain) == [0.5, 1] && clips.map(\.isTake) == [true, false])
        #expect(clips.allSatisfy { $0.fadeIn == 0 && $0.fadeOut == 0 && $0.semitones == 0 && !$0.isReversed && $0.original == nil && $0.takes.isEmpty })
        // And it comes back the same after this version saves it.
        try store.save(song, in: folder)
        #expect(try store.load(folder).tracks == song.tracks)
    }

    @Test func unreadableSongsAreListedNotHidden() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let folder = try store.create(Project(name: "A"))
        try Data("{\"format\": 99, \"name\": \"A\"}".utf8).write(to: folder.file)
        #expect(store.list().first?.problem?.contains("newer version") == true)
    }

    @Test func undoAndRedo() {
        var stack = UndoStack()
        let a = Project(name: "a"), b = Project(name: "b")
        stack.record(a)
        let undone = stack.undo(b), redone = stack.redo(a)
        #expect(undone?.name == "a" && redone?.name == "b")
        #expect(stack.canUndo && !stack.canRedo)
    }

    @Test func faderLaw() {
        #expect(abs(FaderLaw.gain(FaderLaw.position(1)) - 1) < 1e-5)
        #expect(FaderLaw.label(1) == "0.0" && FaderLaw.label(0) == "-∞" && FaderLaw.label(2) == "+6.0")
    }
}

@Test func olderSongsOpenWithoutTheNewFields() throws {
    let old = #"{"id":"6F1B1C0E-54F0-4C5B-9E0B-0C4E3B1D2A10","name":"Vocal","clips":[{"id":"6F1B1C0E-54F0-4C5B-9E0B-0C4E3B1D2A11","file":"a.wav","start":0,"length":10}]}"#
    var track = try JSONDecoder().decode(Track.self, from: Data(old.utf8))
    #expect(track.icon == nil && track.clips[0].isTake == false)
    track.icon = "voice"; track.clips[0].isTake = true
    let again = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(track))
    #expect(again == track)
}
