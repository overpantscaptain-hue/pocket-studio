import Foundation
import Testing
@testable import StudioCore

private func clip(_ name: String, _ start: Int64, _ length: Int64, offset: Int64 = 0) -> Clip {
    Clip(name: name, file: name, start: start, sourceOffset: offset, length: length)
}

private func track(_ clips: [Clip]) -> Project { Project(name: "S", tracks: [Track(name: "T", clips: clips)]) }

private func play(_ p: Project, _ sources: [String: AudioSource], _ n: Int) -> [Float] {
    let r = Renderer()
    r.load(p, sources: sources, metronome: false)
    r.play(from: 0)
    return run(r, frames: n).l
}

@Suite struct EditingTests {
    @Test func splittingChangesNothingYouHear() throws {
        let sources = ["a": AudioSource(samples: sine(220, 30_000))]
        var p = track([clip("a", 1000, 20_000, offset: 300)])
        p.tracks[0].clips[0].fadeIn = 4000; p.tracks[0].clips[0].fadeOut = 3000
        let before = play(p, sources, 24_000)
        let right = try #require({ p.split(p.tracks[0].clips[0].id, at: 11_117) }())
        #expect(p.tracks[0].clips.map(\.length) == [10_117, 9883])
        #expect(p.tracks[0].clips[1].id == right && p.tracks[0].clips[1].sourceOffset == 10_417)
        #expect(play(p, sources, 24_000) == before)
        // Too close to an edge.
        let tooClose = p.split(right, at: 11_200)
        #expect(tooClose == nil && p.tracks[0].clips.count == 2)
        #expect(!p.canSplit(right, at: 50_000))
    }

    @Test func trimmingOnlyHidesAudio() {
        var p = track([clip("a", 10_000, 20_000, offset: 2000)])
        let id = p.tracks[0].clips[0].id
        p.trimStart(id, to: 14_000, snap: .off)
        #expect(p.tracks[0].clips[0].start == 14_000 && p.tracks[0].clips[0].sourceOffset == 6000 && p.tracks[0].clips[0].end == 30_000)
        // Back out again, as far as the recording goes.
        p.trimStart(id, to: 0, snap: .off)
        #expect(p.tracks[0].clips[0].start == 8000 && p.tracks[0].clips[0].sourceOffset == 0 && p.tracks[0].clips[0].end == 30_000)
        p.trimEnd(id, to: 999_999, snap: .off, sourceLength: 25_000)
        #expect(p.tracks[0].clips[0].end == 33_000)
        p.trimEnd(id, to: 0, snap: .off, sourceLength: 25_000)
        #expect(p.tracks[0].clips[0].length == Clip.minimumLength)
    }

    @Test func overlapsCrossfadeAndKeepTheLevelSteady() {
        var p = track([clip("a", 0, 20_000), clip("b", 30_000, 20_000)])
        p.move(p.tracks[0].clips[1].id, to: 12_000, snap: .off)
        #expect(p.tracks[0].clips.map(\.start) == [0, 12_000] && p.tracks[0].clips.map(\.length) == [20_000, 20_000])
        #expect(p.tracks[0].fades(at: 0).fadeOut == 8000 && p.tracks[0].fades(at: 1).fadeIn == 8000)
        // Two different notes: their combined power should stay level through the join.
        let out = play(p, ["a": AudioSource(samples: sine(1000, 20_000)), "b": AudioSource(samples: sine(1700, 20_000))], 32_000)
        func power(_ r: Range<Int>) -> Float { r.reduce(0) { $0 + out[$1] * out[$1] } / Float(r.count) }
        for at in stride(from: 4000, to: 28_000, by: 2400) { #expect(abs(power(at..<at + 2400) / 0.125 - 1) < 0.08, "at \(at)") }
        #expect(zip(out, out.dropFirst()).allSatisfy { abs($0 - $1) < 0.2 })
    }

    @Test func placingReplacesWhatItCoversAndNeverStacksThree() {
        var t = Track(name: "T", clips: [clip("a", 0, 1000), clip("b", 1000, 1000), clip("c", 2000, 1000)])
        t.place(clip("x", 900, 1200))
        #expect(t.clips.map(\.name) == ["a", "x", "c"])
        #expect(t.clips.map(\.end) == [1000, 2100, 3000])
        // Inside one clip: it's cut around.
        t = Track(name: "T", clips: [clip("a", 0, 5000)])
        t.place(clip("x", 2000, 1000))
        #expect(t.clips.map(\.name) == ["a", "x", "a"] && t.clips.map(\.start) == [0, 2000, 3000] && t.clips[2].sourceOffset == 3000)
        #expect(Set(t.clips.map(\.id)).count == 3)
        // Landing across an existing crossfade.
        t = Track(name: "T", clips: [clip("a", 0, 3000), clip("b", 2000, 3000)])
        t.place(clip("x", 2500, 4000))
        #expect(t.clips.map(\.name) == ["a", "x"] || t.clips[0].end <= t.clips[2].start)
    }

    @Test func randomEditsNeverBreakATrack() {
        var g = SystemRandomNumberGenerator()
        var p = track([clip("a", 0, 9000), clip("b", 9000, 9000), clip("c", 24_000, 9000, offset: 500)])
        p.tracks.append(Track(name: "U"))
        for _ in 0..<4000 {
            guard let id = p.tracks.flatMap(\.clips).randomElement(using: &g)?.id else { break }
            let at = Int64.random(in: -2000...60_000, using: &g)
            switch Int.random(in: 0..<6, using: &g) {
            case 0: p.move(id, to: at, track: Int.random(in: -1...2, using: &g), snap: Snap.allCases.randomElement(using: &g)!)
            case 1: p.trimStart(id, to: at, snap: .off)
            case 2: p.trimEnd(id, to: at, snap: .quarter, sourceLength: 12_000)
            case 3: _ = p.split(id, at: at)
            case 4 where p.tracks.flatMap(\.clips).count < 40: _ = p.duplicate(id)
            default: p.setFade(id, fadeIn: at)
            }
            for t in p.tracks {
                for (i, c) in t.clips.enumerated() {
                    let f = t.fades(at: i)
                    #expect(c.start >= 0 && c.length > 0 && c.sourceOffset >= 0 && c.sourceOffset + c.length <= 12_000)
                    #expect(c.fadeIn >= 0 && c.fadeOut >= 0 && f.fadeIn + f.fadeOut <= c.length)
                    if i > 0 { #expect(t.clips[i - 1].start <= c.start && t.clips[i - 1].end <= c.end) }
                    if i > 1 { #expect(t.clips[i - 2].end <= c.start) }
                }
            }
            #expect(Set(p.tracks.flatMap(\.clips).map(\.id)).count == p.tracks.flatMap(\.clips).count)
        }
    }

    @Test func snapping() {
        var tempo = TempoMap(bpm: 120)
        tempo.setSignature(TimeSignature(7, 8), atBar: 1)
        #expect(tempo.snapped(40_000, to: .bar) == 0 && tempo.snapped(50_000, to: .bar) == 96_000)
        #expect(tempo.snapped(13_000, to: .half) == 12_000 && tempo.snapped(5000, to: .quarter) == 6000)
        #expect(tempo.snapped(5001, to: .off) == 5001 && tempo.snapped(-50, to: .off) == 0)
        #expect(tempo.snapped(96_000 + 80_000, to: .bar) == 96_000 + 84_000, "7/8 bars are shorter")
        // A take nudged 5 ms early stays 5 ms early after a move by beats.
        var p = Project(name: "S", tempo: TempoMap(bpm: 120), tracks: [Track(name: "T", clips: [clip("a", 23_760, 9000)])])
        p.move(p.tracks[0].clips[0].id, to: 49_000, snap: .beat)
        #expect(p.tracks[0].clips[0].start == 47_760)
    }

    @Test func duplicatesStayInTime() throws {
        // Two bars at 120, recorded 20 ms short.
        var p = track([clip("a", 0, 192_000 - 960)])
        var id = p.tracks[0].clips[0].id
        for n in 1...3 {
            id = try #require({ p.duplicate(id) }())
            #expect(p.tracks[0].clips.last?.start == Int64(n) * 192_000)
        }
        // A length that's nowhere near the beat simply follows on.
        var q = track([clip("a", 0, 10_000)])
        _ = q.duplicate(q.tracks[0].clips[0].id)
        #expect(q.tracks[0].clips.map(\.start) == [0, 10_000])
    }

    @Test func fades() {
        var p = track([clip("a", 0, 10_000)])
        let id = p.tracks[0].clips[0].id
        p.setFade(id, fadeIn: 8000); p.setFade(id, fadeOut: 8000)
        #expect(p.tracks[0].clips[0].fadeIn == 8000 && p.tracks[0].clips[0].fadeOut == 2000)
        let out = play(p, ["a": AudioSource(samples: [Float](repeating: 0.5, count: 10_000))], 10_000)
        #expect(out[0] < 0.001 && abs(out[4000] - 0.5 * 0.7071) < 0.001 && out[7999] > 0.499 && out[9999] < 0.001)
    }
}
