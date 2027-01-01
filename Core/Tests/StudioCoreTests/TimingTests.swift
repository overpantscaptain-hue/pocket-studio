import Foundation
import Testing
@testable import StudioCore

@Suite struct TimingTests {
    @Test func beatsLandWhereTheyShould() {
        let map = TempoMap(bpm: 120)
        #expect(map.frame(bar: 1) == 96_000)
        #expect(map.frame(bar: 2, beat: 3) == 264_000)
        #expect(map.barBeat(at: 264_000) == BarBeat(bar: 2, beat: 3, fraction: map.barBeat(at: 264_000).fraction))
    }

    @Test func oddMetersAndMidSongChanges() {
        var map = TempoMap(bpm: 120, signature: TimeSignature(5, 4))
        map.setSignature(TimeSignature(7, 8), atBar: 2)
        #expect(map.frame(bar: 2) == 240_000)
        #expect(map.frame(bar: 3) == 240_000 + 84_000)
        #expect(map.barBeat(at: 240_000 + 12_000 * 6).beat == 6)
        #expect(map.beats(in: 240_000..<324_000).map(\.accent) == [.bar, .beat, .group, .beat, .group, .beat, .beat])
    }

    @Test(arguments: [61.3, 97, 128.7, 174]) func positionsRoundTrip(bpm: Double) {
        var map = TempoMap(bpm: bpm, signature: TimeSignature(4, 4))
        map.setSignature(TimeSignature(7, 8), atBar: 3)
        map.setSignature(TimeSignature(6, 8), atBar: 5)
        map.setSignature(TimeSignature(3, 4), atBar: 9)
        for beat in map.beats(in: 0..<5_000_000) {
            let back = map.barBeat(at: beat.frame)
            #expect(back.bar == beat.bar && back.beat == beat.beat)
            #expect(map.nearestBeat(to: beat.frame + 900) == beat.frame)
            #expect(map.nearestBeat(to: max(0, beat.frame - 900)) == beat.frame)
        }
    }

    @Test func splitRangesFindEveryBeatOnce() {
        let map = TempoMap(bpm: 133.7, signature: TimeSignature(7, 8))
        let whole = map.beats(in: 0..<1_000_000)
        var pieces: [GridBeat] = []
        for s in stride(from: Int64(0), to: 1_000_000, by: 511) { pieces += map.beats(in: s..<min(s + 511, 1_000_000)) }
        #expect(whole == pieces)
    }

    @Test func redundantChangesDisappear() {
        var map = TempoMap()
        map.setSignature(TimeSignature(3, 4), atBar: 4)
        map.setSignature(.common, atBar: 4)
        #expect(map.changes.count == 1)
        map.setSignature(TimeSignature(3, 4), atBar: 4)
        map.setSignature(TimeSignature(5, 4), atBar: 8)
        map.removeChange(atBar: 4)
        #expect(map.changes.map(\.bar) == [0, 8])
        map.removeChange(atBar: 0)
        #expect(map.changes.count == 2)
    }

    @Test func countInIsOneBar() {
        let map = TempoMap(bpm: 120, signature: TimeSignature(7, 8))
        let c = map.countIn(before: 0)
        #expect(c.length == 84_000 && c.beats.count == 7 && c.beats[0].frame == -84_000)
    }

    @Test func tapTempo() {
        var tap = TapTempo()
        var bpm: Double?
        for i in 0..<5 { bpm = tap.tap(at: 10 + Double(i) * 0.5) }
        #expect(bpm == 120)
        let afterPause = tap.tap(at: 30)
        #expect(afterPause == nil)
    }
}
