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
