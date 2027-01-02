import Foundation
import Testing
@testable import StudioCore

/// A song with one steady sound on it, and its audio.
private func song(_ effects: [Effect], seconds length: Double = 2, tail: Double = 0, master: [Effect] = [], sound: (Int) -> Float) -> (Project, [String: AudioSource]) {
    let n = Int(length * studioSampleRate)
    var p = Project(name: "Test", tracks: [Track(name: "T", clips: [Clip(name: "s", file: "s", start: 0, length: Int64(n))])])
    p.tracks[0].effects = effects; p.masterEffects = master
    return (p, ["s": AudioSource(samples: (0..<n).map(sound))])
}

private func play(_ p: Project, _ sources: [String: AudioSource], from: Int64 = 0, frames count: Int, block: Int = 512,
                  renderer: Renderer = Renderer(), useLoop: Bool = false) -> (l: [Float], r: [Float]) {
    renderer.load(p, sources: sources, metronome: false, useLoop: useLoop)
    renderer.play(from: from)
    return run(renderer, count, block: block)
}

private func run(_ renderer: Renderer, _ count: Int, block: Int = 512) -> (l: [Float], r: [Float]) {
    var l = [Float](repeating: 0, count: count), r = l
    l.withUnsafeMutableBufferPointer { l in
        r.withUnsafeMutableBufferPointer { r in
            var at = 0
            while at < count {
                let n = min(block, count - at)
                renderer.render(frames: n, hostSeconds: 0, left: l.baseAddress! + at, right: r.baseAddress! + at)
                at += n
            }
        }
    }
    return (l, r)
}

private func rms(_ x: ArraySlice<Float>) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(max(x.count, 1))).squareRoot() }
private func db(_ x: Float) -> Float { 20 * log10(max(x, 1e-9)) }
/// How much of one pitch there is.
private func strength(_ x: ArraySlice<Float>, _ hertz: Double) -> Float {
    var c = 0.0, s = 0.0
    for (i, v) in x.enumerated() { let w = 2 * .pi * hertz * Double(i) / studioSampleRate; c += Double(v) * cos(w); s += Double(v) * sin(w) }
    return Float(2 * (c * c + s * s).squareRoot() / Double(x.count))
}
private func tone(_ hertz: Double, _ level: Float = 0.1) -> (Int) -> Float { { level * Float(sin(2 * .pi * hertz * Double($0) / studioSampleRate)) } }
/// Something like a strummed guitar: a few notes that ring and die away.
private func strum(_ i: Int) -> Float {
    let t = Double(i % 24_000) / studioSampleRate
    var sum = 0.0
    for hertz in [110.0, 164.8, 220, 277.2, 329.6, 659.3] { sum += sin(2 * Double.pi * hertz * t) }
    let level = 0.075 * exp(-t * 5)
    return Float(sum * level)
}

@Suite struct EffectTests {
    @Test func everyKnobReadsBackWhatItWasSetTo() throws {
        for kind in EffectKind.allCases {
            #expect(Set(kind.parameters.map(\.key)).count == kind.parameters.count)
            for p in kind.parameters {
                #expect(p.range.contains(p.normal) && !p.label(p.normal).isEmpty)
                for x in [0, 0.3, 0.5, 0.85, 1.0] {
                    let value = p.value(at: x)
                    #expect(p.range.contains(value))
                    if !p.isStepped { #expect(abs(p.position(of: value) - x) < 0.001, "\(kind) \(p.key)") }
                }
            }
        }
        var echo = Effect(.echo, ["repeats": 7, "nonsense": 3])
        #expect(echo["repeats"] == 1.1 && echo["age"] == 0.4 && echo["nonsense"] == 0)
        echo["repeats"] = .nan
        #expect(echo["repeats"] == 0.4)
        let back = try JSONDecoder().decode(Effect.self, from: JSONEncoder().encode(echo))
        #expect(back == echo)
        #expect(echo.copy().id != echo.id)
    }

    @Test func echoFollowsTheTempo() {
        let tempo = TempoMap(bpm: 120)
        #expect(abs(Effect(.echo, ["sync": 3]).resolved(tempo)[1] - 0.5) < 0.001)
        #expect(abs(Effect(.echo, ["sync": 4]).resolved(tempo)[1] - 0.375) < 0.001)
        #expect(abs(Effect(.echo, ["sync": 0, "time": 0.2]).resolved(tempo)[1] - 0.2) < 0.001)
        #expect(Effect(.echo, ["sync": 1]).resolved(TempoMap(bpm: 20))[1] <= 2.6)
    }

    /// Nothing may blow up, go silent, or produce nonsense, wherever the knobs are and however hard it's hit.
    @Test(arguments: EffectKind.allCases) func staysSaneAtEverySetting(_ kind: EffectKind) {
        var dice = SystemRandomNumberGenerator()
        let count = 24_000
        for round in 0..<14 {
            var e = Effect(kind)
            for p in kind.parameters { e[p.key] = p.value(at: round == 0 ? 0 : round == 1 ? 1 : Double.random(in: 0...1, using: &dice)) }
            let loud: Float = round % 3 == 0 ? 1 : 0.1
            let (p, s) = song([e], seconds: 0.5) { _ in Float.random(in: -loud...loud) }
            let out = play(p, s, frames: count, block: 441)
            #expect(out.l.allSatisfy { $0.isFinite && abs($0) <= 1 } && out.r.allSatisfy { $0.isFinite && abs($0) <= 1 }, "\(e)")
        }
    }

    /// The exported file and every kind of phone must hear the same thing.
    @Test(arguments: EffectKind.allCases) func soundsTheSameHoweverItIsSliced(_ kind: EffectKind) {
        let (p, s) = song([Effect(kind)], seconds: 1, sound: strum)
        let a = play(p, s, frames: 48_000, block: 4096), b = play(p, s, frames: 48_000, block: 137)
        #expect(zip(a.l, b.l).allSatisfy { abs($0 - $1) < 0.0002 } && zip(a.r, b.r).allSatisfy { abs($0 - $1) < 0.0002 })
    }

    /// Adding an effect shouldn't make a track jump out of the mix or disappear from it.
    @Test(arguments: EffectKind.allCases) func keepsRoughlyTheSameLoudness(_ kind: EffectKind) {
        let (dry, s) = song([], sound: strum), (wet, _) = song([Effect(kind)], sound: strum)
        let before = db(rms(play(dry, s, frames: 96_000).l[...])), after = db(rms(play(wet, s, frames: 96_000).l[...]))
        #expect(abs(after - before) < 6, "\(kind) changed it by \(after - before) dB")
    }

    @Test func presetsKeepASensibleLevel() {
        let (dry, s) = song([], sound: strum)
        let before = db(rms(play(dry, s, frames: 96_000).l[...]))
        #expect(Set(EffectPreset.all.map(\.name)).count == EffectPreset.all.count)
        for preset in EffectPreset.all {
            let (wet, _) = song(preset.make(), sound: strum)
            let after = db(rms(play(wet, s, frames: 96_000).l[...]))
            print("LEVEL \(preset.name) \(after - before)")
            #expect(abs(after - before) < 7, "\(preset.name) changed it by \(after - before) dB")
            #expect(preset.effects.count <= Project.maxEffects)
            #expect(preset.make()[0].id != preset.make()[0].id)
        }
    }

    @Test func eqTurnsUpWhatItSays() {
        func level(_ hertz: Double, _ values: [String: Float]) -> Float {
            let (p, s) = song([Effect(.eq, values)], seconds: 1, sound: tone(hertz))
            return db(strength(play(p, s, frames: 48_000).l[9600...], hertz) / 0.1)
        }
        #expect(abs(level(1000, [:])) < 0.1)
        #expect(abs(level(900, ["mid": 12]) - 12) < 0.3)
        #expect(level(50, ["low": 12]) > 10 && abs(level(4000, ["low": 12])) < 0.5)
        #expect(level(12000, ["high": -12]) < -10 && abs(level(200, ["high": -12])) < 0.5)
        #expect(level(100, ["lowCut": 400]) < -20 && level(8000, ["highCut": 2000]) < -20)
    }

    @Test func compressorEvensThingsOut() {
        func level(_ amplitude: Float) -> Float {
            let (p, s) = song([Effect(.compressor, ["threshold": -20, "ratio": 4, "gain": 0])], sound: tone(440, amplitude))
            return db(play(p, s, frames: 96_000).l[48_000...].map(abs).max()!)
        }
        // Quiet passes through. Each 4 dB over the threshold comes out as 1.
        #expect(abs(level(0.01) - -40) < 0.3)
        #expect(abs(level(1) - -15) < 1.2, "\(level(1))")
    }

    @Test func distortionAddsOvertonesWithoutFoldingBack() {
        let hertz = 1100.0
        for e in [Effect(.fuzz, ["fuzz": 1]), Effect(.amp, ["gain": 1, "speaker": 3])] {
            let (p, s) = song([e], sound: tone(hertz, 0.3))
            let out = play(p, s, frames: 96_000).l[48_000...]
            let main = strength(out, hertz), third = strength(out, 3300)
            #expect(db(third / main) > -40, "It should add overtones")
            // The 43rd overtone is 47.3 kHz. Handled carelessly it would fold back to 700 Hz at about -33 dB.
            #expect(db(strength(out, 700) / main) < -48, "\(e.kind): \(db(strength(out, 700) / main)) dB")
        }
    }

    @Test func echoRepeatsOnTheBeat() {
        let click = { (i: Int) -> Float in i < 200 ? 0.5 * Float(sin(Double(i) * 0.15)) : 0 }
        var (p, s) = song([Effect(.echo, ["sync": 3, "repeats": 0.6, "age": 0, "wobble": 0, "mix": 0.5])], seconds: 0.1, sound: click)
        p.tempo = TempoMap(bpm: 120)
        let out = play(p, s, frames: 96_000).l
        func loudest(_ range: Range<Int>) -> (at: Int, level: Float) { range.map { ($0, abs(out[$0])) }.max { $0.1 < $1.1 }! }
        let first = loudest(0..<2000), second = loudest(20_000..<28_000), third = loudest(44_000..<52_000)
        #expect(abs(second.at - first.at - 24_000) < 100 && abs(third.at - second.at - 24_000) < 100)
        #expect(second.level > 0.2 && third.level < second.level && third.level > second.level * 0.35)
        // Past 100% it builds up, but the tape keeps it in check.
        (p, s) = song([Effect(.echo, ["sync": 0, "time": 0.1, "repeats": 1.1, "mix": 0.5])], seconds: 0.5, sound: strum)
        let wild = play(p, s, frames: 480_000).l
        #expect(rms(wild[432_000...]) > 0.05 && wild.allSatisfy { abs($0) <= 1 })
    }

    @Test func reverbRingsForAsLongAsItSays() {
        for (type, decay) in [(0, 0.6), (1, 2.0), (2, 4.0)] as [(Float, Float)] {
            let (p, s) = song([Effect(.reverb, ["type": type, "decay": decay, "tone": 1, "mix": 1])], seconds: 0.05) { _ in Float.random(in: -0.5...0.5) }
            let out = play(p, s, frames: 48_000 * 5).l
            func level(_ t: Double) -> Float { let i = Int(t * 48_000); return db(rms(out[i..<i + 4800])) }
            let early = 0.25, late = early + Double(decay) / 3
            // A third of the decay time should lose a third of 60 dB. Highs fade sooner, so it may be a bit more.
            let lost = level(early) - level(late)
            #expect(lost > 15 && lost < 31, "type \(type): \(lost) dB")
        }
    }

    @Test func reverseReverbSwellsUpToTheNote() {
        let (p, s) = song([Effect(.reverb, ["type": 3, "decay": 1, "mix": 1])], seconds: 0.02) { _ in Float.random(in: -0.5...0.5) }
        let out = play(p, s, frames: 192_000).l
        let start = rms(out[0..<4800]), peak = stride(from: 0, to: 180_000, by: 4800).map { rms(out[$0..<$0 + 4800]) }.max()!
        #expect(peak > start * 4, "It should build instead of starting loud")
    }

    @Test func tapeWobblesAndHisses() {
        func wander(_ values: [String: Float]) -> Double {
            let (p, s) = song([Effect(.tape, values)], seconds: 4, sound: tone(1000, 0.3))
            let out = play(p, s, frames: 192_000).l
            // Pitch, measured from the time between upward crossings.
            var crossings: [Double] = []
            for i in 9601..<192_000 where out[i - 1] < 0 && out[i] >= 0 {
                let past: Float = out[i] / (out[i] - out[i - 1])
                crossings.append(Double(i) - Double(past))
            }
            var low = Double.infinity, high = 0.0
            for i in stride(from: 0, to: crossings.count - 51, by: 50) {
                let span = crossings[i + 50] - crossings[i]
                low = min(low, span); high = max(high, span)
            }
            return 1200 * log2(high / low)
        }
        let steady = wander(["wow": 0, "flutter": 0, "hiss": 0]), wobbly = wander(["wow": 1, "flutter": 0, "hiss": 0])
        #expect(steady < 1 && wobbly > 15 && wobbly < 120, "\(steady) and \(wobbly) cents")
        let (p, s) = song([Effect(.tape, ["hiss": 1])], seconds: 0.5) { _ in 0 }
        let hiss = db(rms(play(p, s, frames: 96_000).l[48_000...]))
        #expect(hiss > -60 && hiss < -30, "\(hiss) dB, and it carries on after the clip")
    }

    @Test func discRotIsTheSameEveryTime() {
        let e = Effect(.disc, ["ruin": 0.8, "skips": 1, "pattern": 3])
        let (p, s) = song([e], seconds: 8, sound: strum)
        let whole = play(p, s, frames: 384_000).l
        let again = play(p, s, frames: 384_000).l
        #expect(whole == again)
        // Damage should show, and another pattern should put it elsewhere.
        let clean = play(song([], seconds: 8, sound: strum).0, s, frames: 384_000).l
        let harmed = zip(whole, clean).filter { abs($0 - $1) > 0.01 }.count
        #expect(harmed > 20_000 && harmed < 330_000, "\(harmed) of 384000")
        var other = p
        other.tracks[0].effects[0]["pattern"] = 4
        #expect(play(other, s, frames: 384_000).l != whole)
        // With nothing ruined it does nothing at all.
        other.tracks[0].effects[0]["ruin"] = 0
        #expect(zip(play(other, s, frames: 384_000).l, clean).allSatisfy { abs($0 - $1) < 0.0001 })
    }

    @Test func crusherDropsBits() {
        let (p, s) = song([Effect(.crusher, ["bits": 3, "rate": 48000])], seconds: 0.5, sound: tone(200, 0.9))
        let out = play(p, s, frames: 24_000).l
        #expect(Set(out[2400..<20_000].map { ($0 * 1000).rounded() }).count <= 9)
        let (q, _) = song([Effect(.crusher, ["bits": 16, "rate": 48000])], seconds: 0.5, sound: tone(200, 0.9))
        let (d, t) = song([], seconds: 0.5, sound: tone(200, 0.9))
        #expect(zip(play(q, s, frames: 24_000).l, play(d, t, frames: 24_000).l).allSatisfy { abs($0 - $1) < 0.0001 })
    }

    @Test func switchingEffectsDoesNotClick() {
        var (p, s) = song([Effect(.eq, ["low": 6]), Effect(.chorus)], seconds: 2, sound: tone(220, 0.3))
        let renderer = Renderer()
        func biggestStep(_ x: [Float]) -> Float { zip(x, x.dropFirst()).map { abs($1 - $0) }.max()! }
        let normal = biggestStep(play(p, s, frames: 24_000, renderer: renderer).l)
        for change in 0..<4 {
            if change == 3 { p.tracks[0].effects[0]["low"] = -6 } else { p.tracks[0].effects[1].isOn.toggle() }
            renderer.load(p, sources: s, metronome: false, useLoop: false)
            #expect(biggestStep(run(renderer, 4800).l) < normal * 1.6)
        }
    }

    @Test func reverbCarriesAcrossTheLoopAndAnEdit() {
        var (p, s) = song([Effect(.reverb, ["decay": 6, "mix": 1])], seconds: 0.2) { _ in Float.random(in: -0.5...0.5) }
        p.loop = LoopRegion(isOn: true, start: 0, end: 48_000)
        let renderer = Renderer()
        let out = play(p, s, frames: 48_000 * 3, renderer: renderer, useLoop: true).l
        #expect(rms(out[48_000 - 200..<48_000 + 200]) > 0.5 * rms(out[47_000..<47_400]), "No gap where the loop comes round")
        let before = rms(run(renderer, 2400).l[...])
        p.tracks[0].effects[0]["tone"] = 0.6
        renderer.load(p, sources: s, metronome: false)
        #expect(rms(run(renderer, 2400).l[...]) > before * 0.5, "Turning a knob keeps what's ringing")
    }

    @Test func effectsOnTheWholeSongAndMutedTracks() {
        var (p, s) = song([], master: [Effect(.crusher, ["bits": 2, "rate": 48000])], sound: tone(200, 0.9))
        #expect(Set(play(p, s, frames: 24_000).l[2400...].map { ($0 * 100).rounded() }).count <= 5)
        p.tracks[0].effects = [Effect(.disc, ["ruin": 1]), Effect(.tape, ["hiss": 1])]; p.masterEffects = []
        p.tracks[0].isMuted = true
        #expect(play(p, s, frames: 24_000).l.allSatisfy { $0 == 0 })
    }

    @Test func exportLetsTheEchoesFinish() throws {
        let dir = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: dir) }
        func length(_ effects: [Effect]) throws -> Double {
            let (p, s) = song(effects, seconds: 1, sound: strum), url = dir.appendingPathComponent(UUID().uuidString + ".wav")
            try Exporter.writeWav(p, sources: s, to: url)
            // 24-bit stereo after a 44-byte header.
            let data = [UInt8](try Data(contentsOf: url)), last = data.count - 6
            let end = Int32(bitPattern: UInt32(data[last]) << 8 | UInt32(data[last + 1]) << 16 | UInt32(data[last + 2]) << 24) >> 8
            #expect(abs(end) < 8400, "It should end in silence")
            return Double((data.count - 44) / 6) / studioSampleRate
        }
        #expect(try length([]) == 1.5)
        let hall = try length([Effect(.reverb, ["decay": 2, "mix": 0.5])])
        #expect(hall > 2.5 && hall < 4.5, "\(hall)")
        #expect(try length([Effect(.echo, ["repeats": 1.1, "mix": 0.5])]) < 15)
    }

    @Test func songStartsAtItsOwnVolume() {
        var (p, s) = song([], seconds: 1) { _ in 0.5 }
        p.masterVolume = 0.5
        #expect(play(p, s, frames: 4096).l[100...].allSatisfy { abs($0 - 0.25) < 0.0001 })
    }

    @Test func doublesShareTheirSound() throws {
        var (p, _) = song([Effect(.fuzz, ["fuzz": 0.9])], sound: strum)
        let id = p.tracks[0].clips[0].id
        _ = p.prepareDouble(of: id)
        #expect(p.tracks[1].effects[0]["fuzz"] == 0.9 && p.tracks[1].effects[0].id != p.tracks[0].effects[0].id)
        p[effectsOn: nil] = [Effect(.tape)]
        #expect(p.masterEffects.count == 1 && p[effectsOn: p.tracks[0].id].count == 1)
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(back.tracks == p.tracks && back.masterEffects == p.masterEffects)
    }

    /// Turning knobs, switching, adding, reordering and removing effects while the song plays on another thread.
    @Test func survivesEditsWhilePlaying() {
        var (p, s) = song(EffectPreset.all[1].make(), seconds: 1, master: EffectPreset.all[2].make(), sound: strum)
        p.loop = LoopRegion(isOn: true, start: 0, end: 40_000)
        let r = Renderer(), done = DispatchSemaphore(value: 0)
        r.load(p, sources: s, metronome: false)
        r.play(from: 0)
        Thread { for _ in 0..<12 { let out = run(r, 48_000); #expect(out.l.allSatisfy { $0.isFinite }) }; done.signal() }.start()
        var dice = SystemRandomNumberGenerator(), edits = 0
        while done.wait(timeout: .now() + .milliseconds(1)) == .timedOut {
            switch Int.random(in: 0..<6, using: &dice) {
            case 0: p.tracks[0].effects.shuffle()
            case 1: p.tracks[0].effects[0].isOn.toggle()
            case 2: if p.tracks[0].effects.count < 8 { p.tracks[0].effects.append(Effect(.reverb, ["type": Float(edits % 4)])) }
            case 3: if p.tracks[0].effects.count > 1 { p.tracks[0].effects.removeLast() }
            case 4: swap(&p.tracks[0].effects, &p.masterEffects)
            default: for k in p.masterEffects[0].kind.parameters { p.masterEffects[0][k.key] = k.value(at: Double.random(in: 0...1)) }
            }
            r.load(p, sources: s, metronome: false)
            edits += 1
        }
        #expect(edits > 20)
    }

    @Test func frozenTracksSoundTheSame() throws {
        let dir = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: dir) }
        let chain = [Effect(.fuzz, ["level": 12]), Effect(.chorus), Effect(.disc), Effect(.reverb), Effect(.tape)]
        var (p, s) = song(chain, seconds: 2, sound: strum)
        p.tracks[0].pan = -0.6; p.tracks[0].volume = 0.5; p.masterVolume = 0.3
        let live = play(p, s, frames: 144_000)
        let url = dir.appendingPathComponent("frozen.wav")
        try Exporter.freeze(p.tracks[0].id, of: p, sources: s, to: url)
        s["frozen"] = try AudioSource(wav: url)
        p.tracks[0].frozen = "frozen"
        // Up to half a second past the end. Hiss stops there.
        let frozen = play(p, s, frames: 144_000)
        #expect(zip(live.l, frozen.l).prefix(118_000).allSatisfy { abs($0 - $1) < 0.0005 })
        #expect(zip(live.r, frozen.r).prefix(118_000).allSatisfy { abs($0 - $1) < 0.0005 })
        #expect(p.files == ["s", "frozen"])
        let back = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p))
        #expect(back.tracks[0].frozen == "frozen")
        // If the file goes missing, the clips and effects play as before.
        s["frozen"] = nil
        #expect(play(p, s, frames: 48_000).l == Array(live.l.prefix(48_000)))
    }

    @Test func changingAFrozenTrackThawsIt() {
        var (p, _) = song([Effect(.echo, ["sync": 3])], sound: strum)
        p.tracks.append(Track(name: "Other"))
        p.tracks[0].frozen = "f"
        func stays(_ change: (inout Project) -> Void) -> Bool { var new = p; change(&new); new.thaw(since: p); return new.tracks[0].frozen != nil }
        #expect(stays { $0.tracks[0].volume = 0.2; $0.tracks[0].isMuted = true; $0.tracks[1].effects = [Effect(.tape)]; $0.semitones = 2 })
        #expect(!stays { $0.tracks[0].effects[0]["mix"] = 0.9 })
        #expect(!stays { $0.tracks[0].clips[0].start = 10 })
        #expect(!stays { $0.tempo.setBPM(70) }, "The echo follows the tempo")
        p.tracks[0].effects[0]["sync"] = 0
        #expect(stays { $0.tempo.setBPM(70) })
        // Freezing again after a change isn't undone by the change.
        #expect(stays { $0.tracks[0].effects = []; $0.tracks[0].frozen = "g" })
    }

    @Test func playingLiveSoundsLikeTheTrackWill() {
        let chain = [Effect(.fuzz), Effect(.chorus), Effect(.echo), Effect(.reverb)]
        let (p, s) = song(chain, seconds: 1, sound: strum)
        let track = play(p, s, frames: 48_000), live = LiveEffects()
        live.load(chain, tempo: p.tempo)
        var l = (0..<48_000).map(strum), r = l
        let edited = chain.map { var e = $0; e["mix"] = e["mix"]; return e }
        for at in stride(from: 0, to: 48_000, by: 128) {
            l.withUnsafeMutableBufferPointer { l in r.withUnsafeMutableBufferPointer { r in live.process(l.baseAddress! + at, r.baseAddress! + at, frames: 128) } }
            // Changing something on the way keeps what's ringing.
            if at % 12_800 == 0 { live.load(edited, tempo: p.tempo) }
        }
        // The track's effects start fully on, and live ones fade in over a few milliseconds.
        #expect(abs(db(rms(l[24_000...])) - db(rms(track.l[24_000...]))) < 1)
        // Starting over leaves no echo behind.
        var quiet = [Float](repeating: 0, count: 512), quiet2 = quiet
        live.process(&quiet, &quiet2, frames: 512)
        #expect(rms(quiet[...]) > 0.001)
        live.startOver()
        quiet = [Float](repeating: 0, count: 512); quiet2 = quiet
        live.process(&quiet, &quiet2, frames: 512)
        #expect(rms(quiet[...]) < 0.0001)
        live.load([], tempo: p.tempo)
        var a: [Float] = [0.5, -0.5], b = a
        live.process(&a, &b, frames: 2)
        #expect(a == [0.5, -0.5])
    }

    /// Prints how hard each effect works. One second of sound should take a small fraction of a second.
    @Test func howMuchWorkEachEffectIs() {
        for kind in EffectKind.allCases {
            let (p, s) = song([Effect(kind)], seconds: 4, sound: strum)
            let renderer = Renderer()
            _ = play(p, s, frames: 4800, renderer: renderer)
            let clock = ContinuousClock(), time = clock.measure { _ = run(renderer, 144_000) }
            print("WORK \(kind) \((time / .milliseconds(1) / 30 * 100).rounded() / 100)%")
            #expect(time < .seconds(1))
        }
    }
}
