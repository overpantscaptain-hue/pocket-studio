import Foundation
import Testing
@testable import StudioCore

/// How strongly a pure tone is present, 0 to its level.
private func tone(_ hz: Double, in x: ArraySlice<Float>) -> Double {
    var a = 0.0, b = 0.0
    for (i, v) in x.enumerated() { let p = 2 * .pi * hz * Double(i) / studioSampleRate; a += Double(v) * cos(p); b += Double(v) * sin(p) }
    return 2 * (a * a + b * b).squareRoot() / Double(x.count)
}

private func samples(_ s: AudioSource) -> [Float] { Array(UnsafeBufferPointer(start: s.samples, count: Int(s.frameCount) * s.channels)) }

private func processed(_ x: [Float], channels: Int = 1, _ semitones: Double, reversed: Bool = false) throws -> AudioSource {
    let url = try temporaryFolder().appendingPathComponent("x.wav")
    try Varispeed.render(AudioSource(samples: x, channels: channels), rate: Varispeed.rate(semitones), isReversed: reversed, to: url)
    #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["x.wav"])
    return try AudioSource(wav: url)
}

@Suite struct TapeTests {
    @Test func speedAndPitchMoveTogether() throws {
        let x = sine(440, 48_000)
        let slow = try processed(x, -12), fast = try processed(x, 12)
        #expect(slow.frameCount == 96_000 && fast.frameCount == 24_000)
        #expect(abs(tone(220, in: samples(slow)[4800..<91_200]) - 0.5) < 0.01)
        #expect(abs(tone(880, in: samples(fast)[2400..<21_600]) - 0.5) < 0.01)
        #expect(tone(440, in: samples(slow)[4800..<91_200]) < 0.001)
        // A note too high to survive being sped up disappears instead of coming back as a wrong one.
        let high = samples(try processed(sine(20_000, 48_000), 12))
        #expect(high[2400..<21_600].map(abs).max()! < 0.02)
    }

    @Test func reverseIsExactAndUndoesItself() throws {
        let stereo = (0..<2000).map { Float($0) / 2000 }
        let back = samples(try processed(stereo, channels: 2, 0, reversed: true))
        #expect(back[0] == stereo[1998] && back[1] == stereo[1999] && back[1999] == stereo[1])
        #expect(samples(try processed(back, channels: 2, 0, reversed: true)) == stereo)
    }

    @Test func processingAClipKeepsTheSamePieceOfSound() {
        var c = Clip(name: "a", file: "a.wav", start: 5000, sourceOffset: 1000, length: 4000)
        c.process(file: "r", original: "a.wav", originalLength: 20_000, semitones: 0, isReversed: true)
        #expect(c.start == 5000 && c.sourceOffset == 15_000 && c.length == 4000 && c.original == "a.wav")
        c.process(file: "rs", original: "a.wav", originalLength: 20_000, semitones: -12, isReversed: true)
        #expect(c.sourceOffset == 30_000 && c.length == 8000)
        c.process(file: "a.wav", original: "a.wav", originalLength: 20_000, semitones: 0, isReversed: false)
        #expect(c.sourceOffset == 1000 && c.length == 4000 && c.original == nil)
        #expect(Varispeed.fileName("Vox 1.wav", semitones: -3, isReversed: true) == "Vox 1 (-3.0 st, reversed).wav")
        #expect(Varispeed.fileName("Vox 1.wav", semitones: 0, isReversed: false) == "Vox 1.wav")
    }

    @Test(arguments: [-12.0, -3.5, 2.0, 12.0]) func wholeSongSpeed(semitones: Double) throws {
        var p = song([Clip(name: "a", file: "a", start: 4800, length: 96_000)])
        p.semitones = semitones
        let sources = ["a": AudioSource(samples: sine(1000, 96_000))]
        func render(_ blocks: [Int]) -> [Float] {
            let r = Renderer()
            r.load(p, sources: sources, metronome: false)
            r.play(from: 0)
            let out = run(r, frames: 40_000, blocks: blocks).l
            // The position counts song time.
            #expect(abs(Double(r.currentFrame) - 40_000 * p.rate) < 4)
            return out
        }
        let out = render([256, 128, 511, 1024])
        #expect(out == render([40_000]), "the same whatever the block size")
        let start = Int(4800 / p.rate)
        #expect(out[0..<start - 20].allSatisfy { abs($0) < 1e-4 })
        #expect(abs(tone(1000 * p.rate, in: out[start + 400..<36_000]) - 0.5) < 0.01)

        let url = try temporaryFolder().appendingPathComponent("x.wav")
        try Exporter.writeWav(p, sources: sources, to: url)
        let size = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        #expect(abs((size - 44) / 6 - Int(100_800 / p.rate) - 24_000) < 3)
    }

    @Test func changingSpeedWhilePlayingIsSmooth() {
        var p = song([Clip(name: "a", file: "a", start: 0, length: 200_000)])
        let sources = ["a": AudioSource(samples: sine(300, 200_000))]
        p.semitones = -2
        let r = Renderer()
        r.load(p, sources: sources, metronome: false)
        r.play(from: 0)
        var out = run(r, frames: 5000).l
        for s in [-4.0, 3, 0, 5] {
            p.semitones = s
            r.load(p, sources: sources, metronome: false)
            out += run(r, frames: 5000).l
        }
        #expect(zip(out, out.dropFirst()).allSatisfy { abs($0 - $1) < 0.04 })
    }

    /// Records a loop as the phone would: with a delay, at any song speed, and checks every pass lines up.
    @Test(arguments: [0.0, -5.0]) func loopRecordingKeepsEveryPass(semitones: Double) throws {
        let loop: Range<Int64> = 48_000..<96_000
        let rate = Varispeed.rate(semitones)
        // The mic opened 0.7 s before the loop, and sound takes 30 ms to come back.
        let timing = RecordingTiming(firstSampleHost: 99.33, anchor: ClockAnchor(hostSeconds: 100, frame: 48_000), latency: 0.03, rate: rate)
        #expect(abs(timing.fileStart - (48_000 - Int64(0.7 * 48_000 * rate))) <= 1)
        let lead = 48_000 - timing.fileStart
        var clip = try #require(timing.takes(name: "V", file: "v", recorded: lead + 48_000 * 3 + 20_000, loop: loop))
        #expect(clip.start == 48_000 && clip.length == 48_000 && clip.takes.count == 4 && clip.take == 2)
        #expect(clip.sourceOffset == lead + 96_000)
        clip.choose(take: 0)
        #expect(clip.sourceOffset == lead)
        // Stopped just after the loop came round: that scrap isn't a take.
        #expect(timing.takes(name: "V", file: "v", recorded: lead + 48_000 * 2 + 5000, loop: loop)?.takes.count == 2)
        // Stopped before the first pass finished.
        let short = try #require(timing.takes(name: "V", file: "v", recorded: lead + 30_000, loop: loop))
        #expect(short.takes.isEmpty && short.length == 30_000)
    }

    @Test func buildingOnePerformanceFromSeveralTakes() throws {
        // Three takes in one file, each a steady level: 0.1, 0.2, 0.3.
        let file = (0..<3).flatMap { [Float](repeating: Float($0 + 1) / 10, count: 20_000) }
        var c = Clip(name: "V", file: "v", start: 0, sourceOffset: 40_000, length: 20_000)
        c.takes = [0, 20_000, 40_000]; c.take = 2
        var p = Project(name: "S", tracks: [Track(name: "T", clips: [c])])
        let right = try #require({ p.split(c.id, at: 10_000) }())
        p.choose(take: 0, for: right)
        #expect(p.tracks[0].clips[1].sourceOffset == 10_000)
        let r = Renderer()
        r.load(p, sources: ["v": AudioSource(samples: file)], metronome: false)
        r.play(from: 0)
        let out = run(r, frames: 20_000).l
        #expect(abs(out[5000] - 0.3) < 1e-5 && abs(out[15_000] - 0.1) < 1e-5)
        #expect(out[9900..<10_600].allSatisfy { $0 > 0.099 }, "no dip at the join")
        #expect((200..<19_800).allSatisfy { i in abs(out[i] - out[i + 1]) < 0.01 })

        // Reversed, the takes still swap in place, and a take with no audio there is silent instead of crashing.
        p.process(right, file: "r", original: "v", originalLength: 60_000, semitones: 0, isReversed: true)
        for take in 0..<3 {
            p.choose(take: take, for: right)
            r.load(p, sources: ["v": AudioSource(samples: file), "r": AudioSource(samples: file.reversed())], metronome: false)
            r.play(from: 0)
            #expect(abs(run(r, frames: 20_000).l[15_000] - Float(take + 1) / 10) < 1e-5)
        }
        let i = try #require(p.clip(right))
        p.tracks[0].clips[i.clip].sourceOffset = -3000
        r.load(p, sources: ["r": AudioSource(samples: file.reversed())], metronome: false)
        r.play(from: 0)
        let late = run(r, frames: 20_000).l
        #expect(late[12_900] == 0 && late[14_000] > 0.05)
    }

    @Test func trimmingNeverReachesPastTheFirstTake() {
        var c = Clip(name: "V", file: "v", start: 50_000, sourceOffset: 41_000, length: 20_000)
        c.takes = [1000, 21_000, 41_000]; c.take = 2
        c.trimStart(to: 0)
        #expect(c.start == 49_000)
        c.choose(take: 0)
        #expect(c.sourceOffset == 0)
    }
}
