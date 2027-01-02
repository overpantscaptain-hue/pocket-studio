import Foundation

/// The working parts of one effect. The main thread makes it, and after that only the audio thread touches it,
/// until the last mix that uses it is gone.
class Processor: @unchecked Sendable {
    /// Settings are followed once per this many frames, counted from the start of the song,
    /// so the sound doesn't depend on how the phone slices up its work.
    static let grid = 64

    private let count: Int
    private let values: Samples
    private let jumps: UnsafeMutablePointer<Bool>
    private let dryL: Samples, dryR: Samples
    /// 0 is bypassed and 1 is fully on. Switching glides between them.
    private var presence: Float = 0
    private var isStarting = true
    private var isClean = true

    /// The settings as they are right now, in the order they're listed.
    final var p: UnsafePointer<Float> { UnsafePointer(values) }

    init(_ kind: EffectKind) {
        let parameters = kind.parameters
        count = parameters.count
        values = .allocate(capacity: count); values.initialize(repeating: 0, count: count)
        jumps = .allocate(capacity: count)
        for (i, parameter) in parameters.enumerated() { (jumps + i).initialize(to: parameter.isStepped) }
        dryL = .allocate(capacity: Self.grid); dryL.initialize(repeating: 0, count: Self.grid)
        dryR = .allocate(capacity: Self.grid); dryR.initialize(repeating: 0, count: Self.grid)
    }
    deinit { values.deallocate(); jumps.deallocate(); dryL.deallocate(); dryR.deallocate() }

    /// Called once per grid. `clock` only ever counts up; `position` is the place in the song, which jumps back when a loop repeats.
    func update(clock: Int64, position: Int64, isStarting: Bool) {}
    /// Changes the sound in place. Never more than one grid at a time.
    func process(_ left: Samples, _ right: Samples, _ n: Int) {}
    /// Forgets everything heard so far.
    func clear() {}

    /// For when the song starts from somewhere new.
    final func restart(isOn: Bool) {
        if !isClean { clear(); isClean = true }
        isStarting = true
        presence = isOn ? 1 : 0
    }

    final func run(_ target: UnsafePointer<Float>, isOn: Bool, _ left: Samples, _ right: Samples, _ frames: Int, clock: Int64, position: Int64) {
        if !isOn, presence == 0 { return }
        isClean = false
        var at = 0
        while at < frames {
            let into = Int((clock + Int64(at)) & Int64(Self.grid - 1)), n = min(frames - at, Self.grid - into)
            if into == 0 || isStarting {
                for i in 0..<count { values[i] = isStarting || jumps[i] ? target[i] : values[i] + (target[i] - values[i]) * 0.25 }
                update(clock: clock + Int64(at), position: position + Int64(at), isStarting: isStarting)
                isStarting = false
            }
            let l = left + at, r = right + at
            if isOn, presence == 1 { process(l, r, n) } else {
                dryL.update(from: l, count: n); dryR.update(from: r, count: n)
                if isOn {
                    // Let the sound in gently too, or an echo would repeat the abrupt start as a click.
                    for i in 0..<n { let g = min(1, presence + Float(i) / 720); l[i] *= g; r[i] *= g }
                }
                process(l, r, n)
                let step: Float = (isOn ? 1 : -1) / 720
                for i in 0..<n {
                    presence = min(max(presence + step, 0), 1)
                    l[i] = dryL[i] + (l[i] - dryL[i]) * presence
                    r[i] = dryR[i] + (r[i] - dryR[i]) * presence
                }
                if !isOn, presence == 0 {
                    restart(isOn: false)
                    // The rest of this stretch is already dry.
                    return
                }
            }
            at += n
        }
    }

    /// Different working parts for settings that need very different amounts of memory.
    static func variant(_ effect: Effect) -> Int { effect.kind == .reverb && effect["type"] == 3 ? 1 : 0 }

    static func make(_ effect: Effect) -> Processor {
        switch effect.kind {
        case .eq: Equalizer(.eq)
        case .compressor: Compressor(.compressor)
        case .fuzz: Fuzz()
        case .amp: Amp()
        case .chorus: Chorus()
        case .echo: Echo()
        case .reverb: Reverb(isReverse: variant(effect) == 1)
        case .tape: Tape()
        case .disc: DiscRot()
        case .crusher: Crusher(.crusher)
        }
    }
}

// MARK: Tone and level

final class Equalizer: Processor, @unchecked Sendable {
    private var lowCut = Biquad(), low = Biquad(), mid = Biquad(), high = Biquad(), highCut = Biquad()

    override func clear() { lowCut.clear(); low.clear(); mid.clear(); high.clear(); highCut.clear() }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        if p[0] > 21 { lowCut.setHighPass(p[0]) } else { lowCut.setFlat() }
        low.setLowShelf(140, p[1])
        mid.setPeak(p[3], p[2], q: 0.8)
        high.setHighShelf(5000, p[4])
        if p[5] < 19500 { highCut.setLowPass(p[5]) } else { highCut.setFlat() }
    }

    override func process(_ left: Samples, _ right: Samples, _ n: Int) {
        lowCut.process(left, right, n); low.process(left, right, n); mid.process(left, right, n)
        high.process(left, right, n); highCut.process(left, right, n)
    }
}

final class Compressor: Processor, @unchecked Sendable {
    /// How much it's turning down, in decibels.
    private var reduction: Float = 0
    private var attack: Float = 0, release: Float = 0

    override func clear() { reduction = 0 }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        attack = 1 - exp(-1 / (p[2] * Float(studioSampleRate)))
        release = 1 - exp(-1 / (p[3] * Float(studioSampleRate)))
    }

    override func process(_ left: Samples, _ right: Samples, _ n: Int) {
        let threshold = p[0], slope = 1 - 1 / p[1], gain = p[4], wet = p[5], dry = 1 - wet, knee: Float = 6
        let attack = attack, release = release
        var now = reduction
        for i in 0..<n {
            let level = 6.0206 * log2(max(abs(left[i]), abs(right[i])) + 1e-6)
            let over = level - threshold
            // Eases in over a few decibels around the threshold.
            let want = over <= -knee / 2 ? 0 : over >= knee / 2 ? over * slope : slope * (over + knee / 2) * (over + knee / 2) / (2 * knee)
            now += (want - now) * (want > now ? attack : release)
            let g = decibels(gain - now) * wet + dry
            left[i] *= g; right[i] *= g
        }
        reduction = now
    }
}

// MARK: Distortion

/// Runs something through the oversampler with a matching delay on the clean sound, so the two can be mixed.
private final class CleanDelay {
    private let left: Samples, right: Samples
    private static let size = Oversampler.latency + Processor.grid
    init() {
        left = .allocate(capacity: Self.size); right = .allocate(capacity: Self.size)
        clear(isFirst: true)
    }
    deinit { left.deallocate(); right.deallocate() }
    func clear(isFirst: Bool = false) {
        if isFirst { left.initialize(repeating: 0, count: Self.size); right.initialize(repeating: 0, count: Self.size) } else {
            left.update(repeating: 0, count: Self.size); right.update(repeating: 0, count: Self.size)
        }
    }
    func store(_ l: Samples, _ r: Samples, _ n: Int) {
        (left + Oversampler.latency).update(from: l, count: n); (right + Oversampler.latency).update(from: r, count: n)
    }
    func mix(into l: Samples, _ r: Samples, _ n: Int, wet: Float) {
        for i in 0..<n { l[i] = left[i] + (l[i] - left[i]) * wet; r[i] = right[i] + (r[i] - right[i]) * wet }
        memmove(left, left + n, Oversampler.latency * MemoryLayout<Float>.stride)
        memmove(right, right + n, Oversampler.latency * MemoryLayout<Float>.stride)
    }
}

final class Fuzz: Processor, @unchecked Sendable {
    private let left = Oversampler(), right = Oversampler(), clean = CleanDelay()
    private var tight = Biquad(), dark = Biquad(), bright = Biquad(), block = Biquad()
    private let darkL: Samples, darkR: Samples
    private var drive: Float = 1, starve: Float = 0

    init() {
        darkL = .allocate(capacity: Self.grid); darkL.initialize(repeating: 0, count: Self.grid)
        darkR = .allocate(capacity: Self.grid); darkR.initialize(repeating: 0, count: Self.grid)
        super.init(.fuzz)
    }
    deinit { darkL.deallocate(); darkR.deallocate() }

    override func clear() { left.clear(); right.clear(); clean.clear(); tight.clear(); dark.clear(); bright.clear(); block.clear() }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        drive = decibels(8 + p[0] * 50)
        starve = p[1]
        tight.setHighPass(45 + 50 * p[0])
        block.setHighPass(25)
        // The classic fuzz tone knob: a dark sound and a bright one, with a dip where they cross.
        dark.setLowPass(650); bright.setHighPass(1100)
    }

    override func process(_ l: Samples, _ r: Samples, _ n: Int) {
        clean.store(l, r, n)
        tight.process(l, r, n)
        let drive = drive, bias = starve * 0.9, gate = starve * starve * 1.6
        // A starved pedal leans to one side and cuts out as notes die away.
        let shape = { (x: Float) -> Float in
            let a = saturate(x * drive)
            let held = a > gate * 0.5 ? a - gate * 0.5 : a < -gate * 0.5 ? a + gate * 0.5 : 0
            return saturate((held + (held == 0 ? 0 : bias * 0.5)) * 4)
        }
        left.run(l, n, shape); right.run(r, n, shape)
        darkL.update(from: l, count: n); darkR.update(from: r, count: n)
        dark.process(darkL, darkR, n); bright.process(l, r, n)
        let t = p[2], low = min(1, 2 * (1 - t)) * 0.75, high = min(1, 2 * t) * 0.95, level = decibels(p[3] - 17)
        for i in 0..<n {
            l[i] = (darkL[i] * low + l[i] * high) * level
            r[i] = (darkR[i] * low + r[i] * high) * level
        }
        block.process(l, r, n)
        clean.mix(into: l, r, n, wet: p[4])
    }
}

final class Amp: Processor, @unchecked Sendable {
    private let left = Oversampler(), right = Oversampler()
    private var tight = Biquad(), bass = Biquad(), middle = Biquad(), treble = Biquad(), block = Biquad()
    private var cab1 = Biquad(), cab2 = Biquad(), cab3 = Biquad(), cab4 = Biquad()
    private var drive: Float = 1, level: Float = 1

    init() { super.init(.amp) }

    override func clear() {
        left.clear(); right.clear()
        tight.clear(); bass.clear(); middle.clear(); treble.clear(); block.clear(); cab1.clear(); cab2.clear(); cab3.clear(); cab4.clear()
    }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        let gain = p[0]
        drive = decibels(2 + gain * 42)
        // Cranked amps get louder more slowly than their gain knob suggests.
        level = decibels(p[5] - 6 - gain * 13)
        tight.setHighPass(40 + gain * 90)
        bass.setLowShelf(160, (p[1] - 0.5) * 24)
        middle.setPeak(600, (p[2] - 0.5) * 20 - 2, q: 0.6)
        treble.setHighShelf(2200, (p[3] - 0.5) * 24)
        block.setHighPass(30)
        switch Int(p[4]) {
        case 0: cab1.setHighPass(85); cab2.setPeak(2600, 4.5, q: 0.9); cab3.setLowPass(5200, q: 0.9); cab4.setLowPass(6500)
        case 1: cab1.setPeak(115, 5, q: 1); cab2.setPeak(3200, 4, q: 1.1); cab3.setLowPass(4300, q: 1); cab4.setPeak(480, -4, q: 0.8)
        case 2: cab1.setHighPass(480, q: 0.9); cab2.setPeak(1500, 7, q: 1); cab3.setLowPass(3200, q: 0.9); cab4.setHighPass(320)
        default: cab1.setFlat(); cab2.setFlat(); cab3.setFlat(); cab4.setFlat()
        }
    }

    override func process(_ l: Samples, _ r: Samples, _ n: Int) {
        tight.process(l, r, n)
        let drive = drive, level = level
        // Leaning slightly to one side adds the warmer, even overtones of a valve. The offset it leaves is filtered out below.
        let shape = { (x: Float) -> Float in saturate(saturate(x * drive + 0.18) * 1.7 - 0.1) }
        left.run(l, n, shape); right.run(r, n, shape)
        block.process(l, r, n)
        bass.process(l, r, n); middle.process(l, r, n); treble.process(l, r, n)
        cab1.process(l, r, n); cab2.process(l, r, n); cab3.process(l, r, n); cab4.process(l, r, n)
        for i in 0..<n { l[i] *= level; r[i] *= level }
    }
}

final class Crusher: Processor, @unchecked Sendable {
    private var heldL: Float = 0, heldR: Float = 0, phase: Float = 1
    private var noise = Noise()
    private var tone = Biquad()

    override func clear() { heldL = 0; heldR = 0; phase = 1; tone.clear() }

    override func update(clock: Int64, position: Int64, isStarting: Bool) {
        noise = Noise(UInt64(bitPattern: clock))
        if p[3] < 19500 { tone.setLowPass(p[3]) } else { tone.setFlat() }
    }

    override func process(_ l: Samples, _ r: Samples, _ n: Int) {
        let steps = exp2(p[0] - 1), rate = p[1] / Float(studioSampleRate), jitter = p[2], wet = p[4]
        let isFullRate = rate >= 0.999 && jitter < 0.005, isFullDepth = p[0] > 15.95
        // Filtered on its own, so the clean part of the mix stays clean.
        var clean: (SIMD64<Float>, SIMD64<Float>) = (.zero, .zero)
        for i in 0..<n {
            clean.0[i] = l[i]; clean.1[i] = r[i]
            phase += rate * (1 + jitter * 0.9 * noise.next())
            if phase >= 1 || isFullRate {
                phase = phase >= 1 ? phase - phase.rounded(.down) : phase
                heldL = isFullDepth ? l[i] : (l[i] * steps).rounded() / steps
                heldR = isFullDepth ? r[i] : (r[i] * steps).rounded() / steps
            }
            l[i] = heldL; r[i] = heldR
        }
        tone.process(l, r, n)
        for i in 0..<n {
            l[i] = clean.0[i] + (l[i] - clean.0[i]) * wet
            r[i] = clean.1[i] + (r[i] - clean.1[i]) * wet
        }
    }
}
