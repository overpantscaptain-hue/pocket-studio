import Foundation

// Effects that remember the past: chorus, echo, reverb, tape and the rotten disc.

/// Slow, smooth movement that can be read at any moment in the song.
@inline(__always) private func wave(_ clock: Int64, _ hertz: Double, _ phase: Double = 0) -> Float {
    Float(sin(2 * .pi * ((Double(clock) * hertz / studioSampleRate + phase).truncatingRemainder(dividingBy: 1))))
}

final class Chorus: Processor, @unchecked Sendable {
    private let left = DelayLine(atLeast: 2400), right = DelayLine(atLeast: 2400)
    /// How far back each of the four voices reads, and how fast that's changing.
    private var back = SIMD4<Float>(repeating: 0), step = SIMD4<Float>(repeating: 0)
    /// Turned on by the sample instead of read from the clock, so changing the rate doesn't make it jump.
    private var turn = 0.0

    init() { super.init(.chorus) }
    override func clear() { left.clear(); right.clear(); turn = 0 }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        let each = Double(p[0]) * Double(Self.grid) / studioSampleRate
        if isStarting { turn = Double(clock) * Double(p[0]) / studioSampleRate }
        // Fast rates move less, so the pitch never bends further than is musical.
        let reach = p[1] * min(240, 150 / max(p[0], 0.01).squareRoot())
        func target(_ turn: Double) -> SIMD4<Float> {
            func voice(_ phase: Double, _ base: Float) -> Float { base + reach * Float(1 + sin(2 * .pi * (turn + phase))) }
            let apart = Double(p[2]) * 0.25
            return SIMD4(voice(0, 360), voice(0.5, 610), voice(apart, 360), voice(0.5 + apart, 610))
        }
        if isStarting { back = target(turn) }
        turn += each
        if turn > 1_000_000 { turn -= 1_000_000 }
        step = (target(turn) - back) / Float(Self.grid)
    }

    override func process(_ l: Samples, _ r: Samples, _ n: Int) {
        let (dry, wet) = blend(p[3]), level = wet * 0.72
        let a = left.samples, b = right.samples, mask = left.mask, head = left.head
        var back = back
        for i in 0..<n {
            let at = (head + i) & mask
            a[at] = l[i]; b[at] = r[i]
            l[i] = l[i] * dry + (DelayLine.read(a, mask, at: at, back: back[0]) + DelayLine.read(a, mask, at: at, back: back[1])) * level
            r[i] = r[i] * dry + (DelayLine.read(b, mask, at: at, back: back[2]) + DelayLine.read(b, mask, at: at, back: back[3])) * level
            back += step
        }
        self.back = back
        left.advance(n); right.advance(n)
    }
}

final class Echo: Processor, @unchecked Sendable {
    static let longest = 2.6
    static let syncs: [(name: String, quarters: Double?)] = [
        ("Off", nil), ("1/2", 2), ("1/4.", 1.5), ("1/4", 1), ("1/8.", 0.75), ("1/8", 0.5), ("1/8T", 1.0 / 3), ("1/16", 0.25)]

    private let left = DelayLine(atLeast: Int(longest * studioSampleRate) + 1200), right = DelayLine(atLeast: Int(longest * studioSampleRate) + 1200)
    private var time: Float = 0, back: Float = 0, step: Float = 0
    private var thin = Biquad(), dull = Biquad()
    private let wetL: Samples, wetR: Samples

    init() {
        wetL = .allocate(capacity: Self.grid); wetL.initialize(repeating: 0, count: Self.grid)
        wetR = .allocate(capacity: Self.grid); wetR.initialize(repeating: 0, count: Self.grid)
        super.init(.echo)
    }
    deinit { wetL.deallocate(); wetR.deallocate() }

    override func clear() { left.clear(); right.clear(); thin.clear(); dull.clear() }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        let want = p[1] * Float(studioSampleRate)
        // The motor takes a moment to change speed, which bends the pitch of what's already on the tape.
        time = isStarting ? want : time + (want - time) * 0.012
        let drift = p[4] * (wave(clock, 0.7) * 50 + wave(clock, 5.3) * 7 + wave(clock, 0.23, 0.4) * 40)
        let target = max(time + drift, Float(Self.grid + 4))
        if isStarting { back = target }
        step = (target - back) / Float(Self.grid)
        thin.setHighPass(40 + p[3] * 180)
        dull.setLowPass(11000 * exp2(-p[3] * 2.9))
    }

    override func process(_ l: Samples, _ r: Samples, _ n: Int) {
        let a = left.samples, b = right.samples, mask = left.mask, head = left.head
        // Never reads closer than one grid, so everything it needs has already been written.
        for i in 0..<n {
            let at = (head + i) & mask
            wetL[i] = DelayLine.read(a, mask, at: at, back: back); wetR[i] = DelayLine.read(b, mask, at: at, back: back)
            back += step
        }
        thin.process(wetL, wetR, n); dull.process(wetL, wetR, n)
        let (dry, wet) = blend(p[5]), repeats = p[2], drive = 1 + p[3] * 1.2
        for i in 0..<n {
            let at = (head + i) & mask
            // The tape rounds off what it records, which is what keeps runaway repeats from exploding.
            a[at] = saturate((l[i] + wetL[i] * repeats) * drive) / drive; b[at] = saturate((r[i] + wetR[i] * repeats) * drive) / drive
            l[i] = l[i] * dry + wetL[i] * wet; r[i] = r[i] * dry + wetR[i] * wet
        }
        left.advance(n); right.advance(n)
    }
}

final class Reverb: Processor, @unchecked Sendable {
    private static let lengths: [Float] = [1447, 1693, 1949, 2207, 2473, 2741, 3049, 3329]
    private static let diffusers: [Float] = [142, 107, 379, 277, 167, 131, 421, 311]
    private static let sizes: [Float] = [0.42, 1, 2.1, 1.25]
    private static let biggest: Float = 2.1

    private let lines: [DelayLine], input: [DelayLine]
    private let before: (DelayLine, DelayLine)
    /// Long enough to play a stretch of sound backward while the next one is being recorded.
    private let reverse: (DelayLine, DelayLine)?
    private var reversePhase: (Int, Int) = (0, 0), reverseLength = 48000
    private var back = SIMD8<Float>(repeating: 0), step = SIMD8<Float>(repeating: 0)
    private var keep = SIMD8<Float>(repeating: 0), damped = SIMD8<Float>(repeating: 0), rumble = SIMD8<Float>(repeating: 0)
    private var damping: Float = 0.5, type = -1, ahead: Float = 0
    private var diffuse = SIMD8<Int32>(repeating: 0)
    private let wetL: Samples, wetR: Samples

    init(isReverse: Bool) {
        lines = Self.lengths.map { DelayLine(atLeast: Int($0 * Self.biggest) + 64) }
        input = Self.diffusers.map { DelayLine(atLeast: Int($0 * 1.6) + Self.grid) }
        before = (DelayLine(atLeast: 12_200), DelayLine(atLeast: 12_200))
        reverse = isReverse ? (DelayLine(atLeast: 130_000), DelayLine(atLeast: 130_000)) : nil
        wetL = .allocate(capacity: Self.grid); wetL.initialize(repeating: 0, count: Self.grid)
        wetR = .allocate(capacity: Self.grid); wetR.initialize(repeating: 0, count: Self.grid)
        super.init(.reverb)
    }
    deinit { wetL.deallocate(); wetR.deallocate() }

    override func clear() {
        for line in lines { line.clear() }
        for line in input { line.clear() }
        before.0.clear(); before.1.clear(); reverse?.0.clear(); reverse?.1.clear()
        damped = .zero; rumble = .zero; reversePhase = (0, reverseLength / 2)
    }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        let now = reverse == nil ? min(Int(p[0]), 2) : 3, size = Self.sizes[now]
        let isNew = now != type
        if isNew, type >= 0, !isStarting { clear() }
        type = now
        if reverse != nil {
            let length = Int(min(max(p[1], 0.3), 1.3) * Float(studioSampleRate)) & ~1
            if isNew || isStarting { reverseLength = length; reversePhase = (0, length / 2) }
            // A new length waits for the stretch that's playing to finish.
            if reversePhase.0 < Self.grid { reverseLength = length; reversePhase.1 = reversePhase.0 + length / 2 }
        }
        let decay = reverse == nil ? p[1] : 1.1
        var target = SIMD8<Float>.zero
        // Each line drifts a little at its own pace, which keeps long tails from ringing like metal.
        let sway: Float = now == 0 ? 3 : now == 2 ? 14 : 8
        for i in 0..<8 {
            let length = Self.lengths[i] * size
            target[i] = length + sway * (1 + wave(clock, 0.31 + 0.083 * Double(i), Double(i) * 0.37))
            keep[i] = pow(10, -3 * length / (decay * Float(studioSampleRate))) * 0.353_553_4
            diffuse[i] = Int32(Self.diffusers[i] * (now == 0 ? 0.6 : now == 2 ? 1.6 : 1))
        }
        if isNew || isStarting { back = target }
        step = (target - back) / Float(Self.grid)
        damping = onePole(1100 * exp2(p[3] * 3.9))
        let want = p[2] * Float(studioSampleRate)
        ahead = isNew || isStarting ? want : ahead + (want - ahead) * 0.1
    }

    /// Two stretches of the past, each played backward, fading across each other.
    private func playBackward(_ n: Int) {
        guard let reverse else { return }
        let length = reverseLength
        for i in 0..<n {
            let at = (reverse.0.head + i) & reverse.0.mask
            reverse.0.samples[at] = wetL[i]; reverse.1.samples[at] = wetR[i]
            var l: Float = 0, r: Float = 0
            for k in 0..<2 {
                let phase = k == 0 ? reversePhase.0 : reversePhase.1
                let s = sin(.pi * Float(phase) / Float(length)), from = (at - 2 * phase) & reverse.0.mask
                l += reverse.0.samples[from] * s * s; r += reverse.1.samples[from] * s * s
            }
            reversePhase.0 += 1; reversePhase.1 += 1
            if reversePhase.0 >= length { reversePhase.0 = 0 }
            if reversePhase.1 >= length { reversePhase.1 = 0 }
            wetL[i] = l; wetR[i] = r
        }
        reverse.0.advance(n); reverse.1.advance(n)
    }

    @inline(__always) private func smear(_ x: Float, _ line: DelayLine, _ i: Int, _ length: Int, _ g: Float) -> Float {
        let at = (line.head + i) & line.mask, old = line.samples[(at - length) & line.mask], v = x - old * g
        line.samples[at] = v
        return old + v * g
    }

    override func process(_ l: Samples, _ r: Samples, _ n: Int) {
        for i in 0..<n {
            let at = (before.0.head + i) & before.0.mask
            before.0.samples[at] = l[i]; before.1.samples[at] = r[i]
            wetL[i] = DelayLine.read(before.0.samples, before.0.mask, at: at, back: max(ahead, 2))
            wetR[i] = DelayLine.read(before.1.samples, before.1.mask, at: at, back: max(ahead, 2))
        }
        before.0.advance(n); before.1.advance(n)
        playBackward(n)
        let (dry, wet) = blend(p[4]), level = wet * (type == 2 ? 0.62 : type == 0 ? 0.85 : 0.72)
        for i in 0..<n {
            var a = wetL[i], b = wetR[i]
            for k in 0..<4 {
                let g: Float = k < 2 ? 0.7 : 0.6
                a = smear(a, input[k], i, Int(diffuse[k]), g); b = smear(b, input[k + 4], i, Int(diffuse[k + 4]), g)
            }
            wetL[i] = a; wetR[i] = b
        }
        for line in input { line.advance(n) }
        var back = back, damped = damped, rumble = rumble
        let keep = keep, damping = damping, step = step
        // Pointers first: reaching through the array on every sample would be slow.
        withUnsafeTemporaryAllocation(of: (Samples, Int, Int).self, capacity: 8) { line in
            for k in 0..<8 { line.initializeElement(at: k, to: (lines[k].samples, lines[k].mask, lines[k].head)) }
            for i in 0..<n {
                var out = SIMD8<Float>.zero
                for k in 0..<8 { out[k] = DelayLine.read(line[k].0, line[k].1, at: line[k].2 + i, back: back[k]) }
                back += step
                damped += (out - damped) * damping + 1e-20
                rumble += (damped - rumble) * 0.006
                let x = (damped - rumble) * keep
                // Every line feeds every other one, with nothing gained or lost in the crossing.
                let a = x.evenHalf + x.oddHalf, b = x.evenHalf - x.oddHalf
                let c = SIMD4(a[0] + a[1], a[0] - a[1], a[2] + a[3], a[2] - a[3]), d = SIMD4(b[0] + b[1], b[0] - b[1], b[2] + b[3], b[2] - b[3])
                let e = SIMD8(c[0] + c[2], c[1] + c[3], c[0] - c[2], c[1] - c[3], d[0] + d[2], d[1] + d[3], d[0] - d[2], d[1] - d[3])
                let u = wetL[i] * 0.5, v = wetR[i] * 0.5
                let feed = e + SIMD8(u, v, -u, v, u, -v, u, v)
                for k in 0..<8 { line[k].0[(line[k].2 + i) & line[k].1] = feed[k] }
                let left = out[0] - out[2] + out[4] - out[7], right = out[1] - out[3] + out[5] + out[6]
                l[i] = l[i] * dry + left * level; r[i] = r[i] * dry + right * level
            }
        }
        self.back = back; self.damped = damped; self.rumble = rumble
        for line in lines { line.advance(n) }
    }
}

final class Tape: Processor, @unchecked Sendable {
    private let left = DelayLine(atLeast: 1024), right = DelayLine(atLeast: 1024)
    private let driveL = Oversampler(), driveR = Oversampler()
    private var back: Float = 0, step: Float = 0, drive: Float = 1, level: Float = 1
    private var thump = Biquad(), thin = Biquad(), dull = Biquad(), dull2 = Biquad(), air = Biquad()
    private let hissL: Samples, hissR: Samples
    private var noise = Noise()

    init() {
        hissL = .allocate(capacity: Self.grid); hissL.initialize(repeating: 0, count: Self.grid)
        hissR = .allocate(capacity: Self.grid); hissR.initialize(repeating: 0, count: Self.grid)
        super.init(.tape)
    }
    deinit { hissL.deallocate(); hissR.deallocate() }

    override func clear() {
        left.clear(); right.clear(); driveL.clear(); driveR.clear()
        thump.clear(); thin.clear(); dull.clear(); dull2.clear(); air.clear()
    }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        // Several slow drifts that never line up, so the wobble doesn't sound like a machine doing it on purpose.
        let wow = wave(clock, 0.53) * 0.5 + wave(clock, 0.31, 0.3) * 0.35 + wave(clock, 1.27, 0.7) * 0.15
        let flutter = wave(clock, 6.7) * 0.6 + wave(clock, 9.1, 0.2) * 0.4
        let reach = p[1] * p[1] * 190, shake = p[2] * p[2] * 14
        let target = 4 + reach * (1 + wow) + shake * (1 + flutter)
        if isStarting { back = target }
        step = (target - back) / Float(Self.grid)
        drive = decibels(p[0] * 26)
        level = decibels(-p[0] * 15.5)
        let age = p[3]
        thump.setPeak(75, 1 + age * 2.5, q: 0.8)
        thin.setHighPass(25 + age * age * 130)
        dull.setLowPass(17000 * exp2(-age * 2.5)); dull2.setLowPass(19000 * exp2(-age * 1.9))
        air.setHighPass(700, q: 0.5)
        noise = Noise(UInt64(bitPattern: clock) ^ 0x7A7E)
    }

    override func process(_ l: Samples, _ r: Samples, _ n: Int) {
        let a = left.samples, b = right.samples, mask = left.mask, head = left.head
        for i in 0..<n {
            let at = (head + i) & mask
            a[at] = l[i]; b[at] = r[i]
            l[i] = DelayLine.read(a, mask, at: at, back: back); r[i] = DelayLine.read(b, mask, at: at, back: back)
            back += step
        }
        left.advance(n); right.advance(n)
        let drive = drive
        let shape = { (x: Float) -> Float in saturate(x * drive) }
        driveL.run(l, n, shape); driveR.run(r, n, shape)
        thump.process(l, r, n); thin.process(l, r, n)
        for i in 0..<n { hissL[i] = noise.next(); hissR[i] = noise.next() }
        air.process(hissL, hissR, n)
        let hiss = p[4] * p[4] * 0.03, level = level
        for i in 0..<n { l[i] = l[i] * level + hissL[i] * hiss; r[i] = r[i] * level + hissR[i] * hiss }
        dull.process(l, r, n); dull2.process(l, r, n)
    }
}

/// A disc whose silver layer is rotting away. The damage sits at fixed spots on the disc, so it comes round again
/// with every turn, slowly getting better and worse as the laser moves outward.
final class DiscRot: Processor, @unchecked Sendable {
    /// One turn of the disc: 170 ms.
    private static let turn: Int64 = 8192
    private static let spots: Int64 = 16

    private let left = DelayLine(atLeast: 16_000), right = DelayLine(atLeast: 16_000)
    private var gain: Float = 1, wantedGain: Float = 1
    private var crunch: Int32 = 0, held: (Float, Float) = (0, 0), heldFor: Int32 = 0
    private var click: Float = 0, dust: Float = 0
    private var skipLeft = 0, skipAt = 0, skipLength = 1
    private var noise = Noise()

    init() { super.init(.disc) }
    override func clear() {
        left.clear(); right.clear()
        gain = 1; wantedGain = 1; crunch = 0; held = (0, 0); heldFor = 0; click = 0; skipLeft = 0
    }

    private func dice(_ a: Int64, _ b: Int64, _ c: UInt64) -> Float {
        fraction(scramble(UInt64(bitPattern: a &* 1_000_003 &+ b) ^ (c << 32) ^ (UInt64(p[5]) << 48)))
    }

    /// Moves smoothly from one throw of the dice to the next.
    private func drift(_ at: Int64, every: Int64, _ which: Int64, _ c: UInt64) -> Float {
        let n = at / every, t = Float(at % every) / Float(every), s = t * t * (3 - 2 * t)
        let from = dice(n, which, c)
        return from + (dice(n + 1, which, c) - from) * s
    }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        noise = Noise(UInt64(bitPattern: position) ^ (UInt64(p[5]) << 50))
        let ruin = p[0], position = max(position, 0)
        let size = Self.turn / Self.spots, spot = (position % Self.turn) / size
        dust = ruin * p[3]
        wantedGain = 1; crunch = 0
        if ruin > 0.001 {
            // How bad this spot is now, and how bad this whole stretch of the disc is.
            let spotDamage = drift(position, every: Self.turn * 9, spot, 1), stretch = drift(position, every: Self.turn * 31, 0, 2)
            if spotDamage * 0.75 + stretch * 0.4 > 1.06 - ruin * 0.75 {
                let kind = dice(position / (Self.turn * 9), spot, 3) * max(p[2] + p[4], 0.001)
                if kind < p[2] { wantedGain = p[2] > 0 ? max(0, 1 - ruin * 1.6) * 0.5 : 1 } else if p[4] > 0 { crunch = Int32(6 + ruin * 26) }
                let isFirst = (position % Self.turn) % size < Int64(Self.grid)
                if isFirst { click += p[3] * (0.1 + 0.25 * ruin) * (dice(position, spot, 4) > 0.5 ? 1 : -1) }
            }
            // Now and then the laser loses its way and repeats itself.
            let window: Int64 = 36_864, n = position / window
            if skipLeft == 0, dice(n, 0, 5) < ruin * p[1] * 0.9 {
                let start = Int64(dice(n, 1, 6) * 0.5 * Float(window)) & ~Int64(Self.grid - 1), into = position % window
                if into >= start, into < start + Int64(Self.grid), position >= 12_000 {
                    skipLength = [1344, 2048, 2880, 4096, 6144, 8192][Int(dice(n, 2, 7) * 5.99)]
                    skipLeft = skipLength * (1 + Int(dice(n, 3, 8) * (2 + ruin * 5)))
                    skipAt = 0
                }
            }
        }
    }

    override func process(_ l: Samples, _ r: Samples, _ n: Int) {
        let a = left.samples, b = right.samples, mask = left.mask, head = left.head
        for i in 0..<n {
            let at = (head + i) & mask
            a[at] = l[i]; b[at] = r[i]
            if skipLeft > 0 {
                // Always the stretch just before the skip began.
                let into = skipAt % skipLength, from = (at - skipAt - skipLength + into) & mask
                let edge = min(1, Float(min(into, skipLength - into)) / 24)
                l[i] = a[from] * edge; r[i] = b[from] * edge
                skipAt += 1; skipLeft -= 1
            }
            if crunch > 0 {
                if heldFor <= 0 { held = ((l[i] * 12).rounded() / 12, (r[i] * 12).rounded() / 12); heldFor = crunch }
                heldFor -= 1
                l[i] = held.0; r[i] = held.1
            } else { heldFor = 0 }
            gain += (wantedGain - gain) * 0.03
            if dust > 0 {
                let x = noise.next()
                // Specks of dust: a few a second, each a different size.
                if abs(x) > 1 - dust * 0.0005 { click += noise.next() * 0.3 * dust }
            }
            let tick = click * noise.next()
            click *= 0.93
            l[i] = l[i] * gain + tick; r[i] = r[i] * gain + tick
        }
        left.advance(n); right.advance(n)
    }
}
