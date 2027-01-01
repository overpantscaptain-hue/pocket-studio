import Foundation
import Testing
@testable import StudioCore

/// Runs the renderer in uneven blocks, like a phone would after route changes.
func run(_ r: Renderer, frames total: Int, blocks: [Int] = [256, 128, 511, 1024], hostStart: Double = 0) -> (l: [Float], r: [Float]) {
    var l = [Float](repeating: 0, count: total), rr = l
    var at = 0, b = 0
    while at < total {
        let n = min(blocks[b % blocks.count], total - at)
        l.withUnsafeMutableBufferPointer { lp in
            rr.withUnsafeMutableBufferPointer { rp in
                r.render(frames: n, hostSeconds: hostStart + Double(at) / studioSampleRate,
                         left: lp.baseAddress! + at, right: rp.baseAddress! + at)
            }
        }
        at += n; b += 1
    }
    return (l, rr)
}

func sine(_ hz: Double, _ n: Int, _ level: Double = 0.5) -> [Float] {
    (0..<n).map { Float(sin(2 * .pi * hz * Double($0) / studioSampleRate) * level) }
}

func song(_ clips: [Clip]) -> Project {
    Project(name: "S", tracks: clips.enumerated().map { Track(name: "\($0.offset)", clips: [$0.element]) })
}

@Suite struct RendererTests {
    @Test func clipsPlaySampleExactWhateverTheBlockSize() {
        let wave = sine(220, 20_000)
        let p = song([Clip(name: "a", file: "a", start: 1000, sourceOffset: 500, length: 15_000)])
        let r = Renderer()
        r.load(p, sources: ["a": AudioSource(samples: wave)], metronome: false)
        r.play(from: 0)
        let out = run(r, frames: 20_000)
        #expect(out.l[0..<1000].allSatisfy { $0 == 0 })
        #expect(out.l[16_000...].allSatisfy { $0 == 0 })
        for i in 1100..<15_900 { #expect(abs(out.l[i] - wave[i - 1000 + 500]) < 1e-5) }
        #expect(out.l == out.r)
    }

    @Test func panMuteAndClipGain() {
        var p = song([Clip(name: "a", file: "a", start: 0, length: 10_000, gain: 0.5)])
        p.tracks[0].pan = -1
        let sources = ["a": AudioSource(samples: [Float](repeating: 0.5, count: 10_000))]
        let r = Renderer()
        r.load(p, sources: sources, metronome: false)
        r.play(from: 0)
        let out = run(r, frames: 5000)
        #expect(abs(out.l[2000] - 0.25 * 1.41421) < 1e-4 && abs(out.r[2000]) < 1e-5)
        p.tracks[0].isMuted = true
        r.load(p, sources: sources, metronome: false)
        let after = run(r, frames: 3000)
        #expect(after.l[2000] == 0)
        #expect(after.l[10] > 0.3, "muting glides instead of snapping")
    }

    @Test func stoppingAndSeekingNeverClick() {
        let p = song([Clip(name: "a", file: "a", start: 0, length: 90_000)])
        let r = Renderer()
        r.load(p, sources: ["a": AudioSource(samples: [Float](repeating: 0.5, count: 90_000))], metronome: false)
        r.play(from: 0)
        _ = run(r, frames: 4096)
        r.play(from: 50_000)
        let seek = run(r, frames: 4096)
        r.stop(at: 777)
        let stop = run(r, frames: 4096)
        for out in [seek.l, stop.l] {
            #expect(abs(out[0] - 0.5) < 0.02)
            for i in 1..<out.count { #expect(abs(out[i] - out[i - 1]) < 0.02) }
        }
        #expect(stop.l.last == 0 && r.currentFrame == 777 && !r.isPlaying)
    }

    @Test func loopRepeatsWithoutDrifting() {
        var wave = [Float](repeating: 0, count: 30_000)
        wave[12_000] = 0.7
        var p = song([Clip(name: "a", file: "a", start: 0, length: 30_000)])
        p.loop = LoopRegion(isOn: true, start: 10_000, end: 20_000)
        let r = Renderer()
        r.load(p, sources: ["a": AudioSource(samples: wave)], metronome: false)
        r.play(from: 10_000)
        let out = run(r, frames: 55_000)
        #expect(out.l.indices.filter { out.l[$0] > 0.5 } == [2000, 12_000, 22_000, 32_000, 42_000, 52_000])
        #expect(r.currentFrame == 15_000)
    }

    @Test func countInClicksThenSongStartsOnTime() {
        var wave = [Float](repeating: 0, count: 5000); wave[200] = 0.7
        let p = song([Clip(name: "a", file: "a", start: 96_000, length: 5000)])
        let r = Renderer()
        r.load(p, sources: ["a": AudioSource(samples: wave)], metronome: false)
        let countIn = p.tempo.countIn(before: 96_000)
        r.play(from: 96_000, countIn: countIn)
        let early = run(r, frames: 24_000)
        #expect(r.currentFrame == 96_000)
        #expect(early.l[1..<200].contains { abs($0) > 0.1 })
        let out = run(r, frames: 80_000)
        #expect(out.l[72_000 + 200] > 0.65)
    }

    @Test func metronomeClicksOnEveryBeat() {
        let p = Project(name: "S", tempo: TempoMap(bpm: 137, signature: TimeSignature(7, 8)))
        let r = Renderer()
        r.load(p, sources: [:], metronome: true)
        r.play(from: 0)
        let out = run(r, frames: 300_000).l
        for beat in p.tempo.beats(in: 0..<299_000) {
            let f = Int(beat.frame)
            #expect(out[f..<f + 200].contains { abs($0) > 0.2 })
            if f > 200 { #expect(out[f - 100..<f].allSatisfy { abs($0) < 0.01 }) }
        }
    }

    @Test func outputNeverPassesFullScale() {
        var p = song((0..<8).map { _ in Clip(name: "a", file: "a", start: 0, length: 20_000) })
        p.masterVolume = 2
        let r = Renderer()
        r.load(p, sources: ["a": AudioSource(samples: sine(100, 20_000, 1))], metronome: true)
        r.play(from: 0)
        #expect(run(r, frames: 20_000).l.allSatisfy { abs($0) <= 1 })
        #expect(r.takeMasterLevel().left > 1)
        #expect(r.takeMasterLevel() == .zero)
    }

    @Test func clockAnchorMatchesPosition() throws {
        let r = Renderer()
        #expect(r.clockAnchor == nil)
        r.load(Project(name: "S"), sources: [:], metronome: false)
        r.play(from: 48_000, countIn: TempoMap().countIn(before: 48_000))
        _ = run(r, frames: 100_000, hostStart: 50)
        let a = try #require(r.clockAnchor)
        // The song reaches 48 000 exactly one bar (2 s) after starting at host time 50.
        #expect(abs((a.hostSeconds - 52) * studioSampleRate - Double(a.frame - 48_000)) < 0.01)
    }

    @Test func editingWhileStoppedDoesNotPileUpMemory() {
        let r = Renderer()
        for _ in 0..<500 { r.load(Project(name: "S"), sources: [:], metronome: false) }
        #expect(r.heldPlans <= 2)
    }

    @Test func survivesEditsFromAnotherThreadWhilePlaying() {
        let source = AudioSource(samples: sine(300, 96_000))
        let r = Renderer()
        var p = song((0..<6).map { _ in Clip(name: "a", file: "a", start: 0, length: 96_000) })
        p.loop = LoopRegion(isOn: true, start: 0, end: 96_000)
        r.load(p, sources: ["a": source], metronome: true)
        r.play(from: 0)
        let done = DispatchSemaphore(value: 0)
        Thread { for _ in 0..<40 { _ = run(r, frames: 48_000) }; done.signal() }.start()
        var edits = 0
        while done.wait(timeout: .now()) == .timedOut {
            p.tracks[edits % 6].volume = Float(edits % 10) / 10
            if edits % 7 == 0 { p.tracks.swapAt(0, 3) }
            r.load(p, sources: ["a": source], metronome: edits % 2 == 0)
            if edits % 50 == 0 { r.play(from: Int64(edits % 90_000)) }
            _ = r.clockAnchor; _ = r.takeMasterLevel()
            edits += 1
        }
        #expect(edits > 100 && r.heldPlans <= 2)
    }

    @Test func fullProjectRendersFarFasterThanRealTime() {
        let stereo = AudioSource(samples: sine(300, 480_000), channels: 2)
        let r = Renderer()
        r.load(song((0..<32).map { _ in Clip(name: "a", file: "a", start: 0, length: 240_000) }), sources: ["a": stereo], metronome: true)
        r.play(from: 0)
        let start = Date()
        _ = run(r, frames: 240_000, blocks: [128])
        let took = Date().timeIntervalSince(start)
        print("32 stereo tracks: \(Int(5 / took))x real time")
        #expect(took < 1)
    }
}

@Suite struct FileTests {
    @Test func wavRoundTripAndInterruptedRecording() throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.wav")
        let wave = sine(440, 100_000)
        let w = try WavWriter(url: url, channels: 1)
        try w.write(Array(wave[0..<60_000]))
        try w.write(Array(wave[60_000...]))
        // Still open, as if the app had been killed here: the header is behind, the audio is not lost.
        let crashed = try AudioSource(wav: url)
        #expect(crashed.frameCount == 100_000)
        try w.close()
        let s = try AudioSource(wav: url)
        #expect(s.frameCount == 100_000 && s.channels == 1 && s.sampleRate == 48_000)
        #expect((0..<100_000).allSatisfy { s.samples[$0] == wave[$0] })
        s.preload(from: 90_000, count: 50_000)
        s.preload(from: -10, count: 5)
    }

    @Test func refusesFilesItCannotPlay() throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("x.wav")
        try Data(repeating: 7, count: 500).write(to: url)
        #expect(throws: WavError.self) { try AudioSource(wav: url) }
        try WavWriter(url: url, channels: 2, format: .int24).close()
        #expect(throws: WavError.self) { try AudioSource(wav: url) }
        #expect(throws: (any Error).self) { try AudioSource(wav: dir.appendingPathComponent("none.wav")) }
    }

    @Test func exportMatchesPlaybackAndLeavesOutTheClick() throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("mix.wav")
        var p = song([Clip(name: "a", file: "a", start: 24_000, length: 48_000)])
        p.loop = LoopRegion(isOn: true, start: 0, end: 30_000)
        let wave = sine(440, 48_000)
        try Exporter.writeWav(p, sources: ["a": AudioSource(samples: wave)], to: url)
        let d = [UInt8](try Data(contentsOf: url))
        #expect(d.count == 44 + (72_000 + 24_000) * 6)
        func sample(_ i: Int) -> Float {
            let o = 44 + i * 6
            return Float(Int32(bitPattern: UInt32(d[o]) << 8 | UInt32(d[o + 1]) << 16 | UInt32(d[o + 2]) << 24) >> 8) / 8_388_607
        }
        #expect((0..<24_000).allSatisfy { sample($0) == 0 })
        for i in stride(from: 200, to: 47_800, by: 37) { #expect(abs(sample(24_000 + i) - wave[i]) < 1e-5) }
        #expect(throws: ExportError.self) { try Exporter.writeWav(Project(name: "E"), sources: [:], to: url) }
    }

    @Test func waveformShowsPeaksAtEveryZoom() {
        var wave = [Float](repeating: 0, count: 400_000)
        wave[123_456] = 0.9; wave[300_000] = -0.6
        let w = Waveform(source: AudioSource(samples: wave))
        for width in [300.0, 5000, 90_000] {
            #expect(w.peak(from: 123_456 - width / 2, to: 123_456 + width / 2).high == 0.9)
            #expect(w.peak(from: 300_000 - width / 2, to: 300_000 + width / 2).low == -0.6)
        }
        #expect(w.peak(from: 10_000, to: 20_000) == .silence)
        let tone = Waveform(source: AudioSource(samples: sine(440, 400_000, 0.8)))
        for width in [512.0, 8000, 100_000] { #expect(abs(tone.peak(from: 100_096, to: 100_096 + width).rms - 0.5657) < 0.01) }
        #expect(w.peak(from: 500_000, to: 600_000) == .silence)
    }
}

@Suite struct AlignmentTests {
    /// Plays a click through the engine, "hears" it late like real headphones and a real mic would,
    /// and checks that the take lands exactly on the beat.
    @Test(arguments: [0.008, 0.045, 0.21]) func takesLandOnTheBeat(latency: Double) throws {
        let p = Project(name: "S", tempo: TempoMap(bpm: 120))
        let r = Renderer()
        r.load(p, sources: [:], metronome: false)
        r.play(from: 96_000, countIn: p.tempo.countIn(before: 96_000))
        _ = run(r, frames: 300_000, hostStart: 1000)
        // The singer hits beat one: song time 96 000 is heard at 1002 + latency.
        let micStarted = 999.9
        let beatInFile = Int64(((1002 + latency - micStarted) * studioSampleRate).rounded())
        let timing = RecordingTiming(firstSampleHost: micStarted, anchor: try #require(r.clockAnchor), latency: latency)
        let clip = try #require(timing.clip(name: "t", file: "t", recorded: 250_000, start: 96_000))
        #expect(clip.start == 96_000)
        #expect(abs(clip.sourceOffset - beatInFile) <= 1)
        #expect(clip.sourceOffset + clip.length == 250_000)
        #expect(timing.clip(name: "t", file: "t", recorded: 250_000, start: 96_000, end: 100_000)?.end == 100_000)
        #expect(timing.clip(name: "t", file: "t", recorded: 90_000, start: 96_000) == nil)
    }

    @Test(arguments: [-0.02, 0.0, 0.013, 0.18]) func calibrationFindsTheDelay(delay: Double) throws {
        var rng = SystemRandomNumberGenerator()
        let signal = Calibration.testSignal()
        let shift = Int((delay * studioSampleRate).rounded()), lead = 10_000
        var mic = (0..<signal.count + 30_000).map { _ in Float.random(in: -0.01...0.01, using: &rng) }
        for (i, v) in signal.enumerated() where v != 0 { mic[i + lead + shift] += v * 0.15 }
        let result = try #require(mic.withUnsafeBufferPointer { Calibration.measure($0, recordingStart: Int64(-lead)) })
        #expect(abs(result.offset - delay) < 0.0002 && result.matched == 7)
    }

    @Test func calibrationRejectsNoise() {
        let mic = (0..<400_000).map { _ in Float.random(in: -0.2...0.2) }
        #expect(mic.withUnsafeBufferPointer { Calibration.measure($0, recordingStart: 0) } == nil)
    }
}

@Suite struct TunerTests {
    /// A plucked string: harmonics that fade at different speeds, with a weak fundamental.
    private func string(_ hz: Double) -> [Float] {
        (0..<PitchDetector.windowSize).map { i in
            let t = Double(i) / studioSampleRate
            let v = [0.3, 0.5, 0.35, 0.2, 0.1].enumerated().reduce(0.0) { sum, h in
                sum + h.element * sin(2 * .pi * hz * Double(h.offset + 1) * t + Double(h.offset)) * exp(-t * Double(h.offset + 1))
            }
            return Float(v * 0.2)
        }
    }

    @Test func readsEveryStringInEveryTuning() throws {
        for tuning in Tuning.all {
            for (i, note) in tuning.strings.enumerated() {
                for detune in [-20.0, 0, 15] {
                    let hz = note.frequency() * pow(2, detune / 1200)
                    let found = try #require(PitchDetector().frequency(in: string(hz), sampleRate: studioSampleRate))
                    let reading = TunerReading(frequency: found, tuning: tuning)
                    #expect(reading.string == i, "\(tuning.name) \(note.name)")
                    #expect(abs(reading.cents - detune) < 2, "\(tuning.name) \(note.name) \(reading.cents)")
                }
            }
        }
    }

    @Test func ignoresNoiseAndSilence() {
        let noise = (0..<PitchDetector.windowSize).map { _ in Float.random(in: -0.3...0.3) }
        #expect(PitchDetector().frequency(in: noise, sampleRate: 48_000) == nil)
        #expect(PitchDetector().frequency(in: [Float](repeating: 0, count: 8192), sampleRate: 48_000) == nil)
    }

    @Test func noteNames() {
        #expect(Note(midi: 40).name == "E" && Note(midi: 40).octave == 2)
        #expect(TunerReading(frequency: 440, tuning: .chromatic).target.name == "A")
    }
}
