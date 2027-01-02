import Foundation

// Building blocks for the effects. All of them run on the audio thread, so nothing here allocates once it's set up.

typealias Samples = UnsafeMutablePointer<Float>

/// Rounds off loud peaks like a driven circuit. Reaches full scale at 3.
@inline(__always) func saturate(_ x: Float) -> Float {
    let c = min(max(x, -3), 3), s = c * c
    return c * (27 + s) / (27 + 9 * s)
}

@inline(__always) func decibels(_ db: Float) -> Float { exp2(db * 0.166_096_4) }

/// Wet and dry levels. Up to halfway the dry sound stays as it was.
@inline(__always) func blend(_ mix: Float) -> (dry: Float, wet: Float) { (min(1, 2 * (1 - mix)), min(1, 2 * mix)) }

/// Scrambles a number, always the same way, so that "random" damage falls in the same places every time.
@inline(__always) func scramble(_ x: UInt64) -> UInt32 {
    var z = x &+ 0x9E37_79B9_7F4A_7C15
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return UInt32(truncatingIfNeeded: (z ^ (z >> 31)) >> 16)
}

/// From 0 up to 1.
@inline(__always) func fraction(_ x: UInt32) -> Float { Float(x >> 8) / 16_777_216 }

struct Noise {
    var state: UInt32 = 1
    init(_ seed: UInt64 = 0) { state = scramble(seed) | 1 }
    /// From -1 to 1.
    @inline(__always) mutating func next() -> Float {
        state ^= state << 13; state ^= state >> 17; state ^= state << 5
        return Float(Int32(bitPattern: state)) / 2_147_483_648
    }
}

/// A two-pole filter, for both channels.
struct Biquad {
    private var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0
    private var l1: Float = 0, l2: Float = 0, r1: Float = 0, r2: Float = 0

    mutating func clear() { l1 = 0; l2 = 0; r1 = 0; r2 = 0 }
    mutating func setFlat() { b0 = 1; b1 = 0; b2 = 0; a1 = 0; a2 = 0 }

    private mutating func set(_ b0: Double, _ b1: Double, _ b2: Double, _ a0: Double, _ a1: Double, _ a2: Double) {
        self.b0 = Float(b0 / a0); self.b1 = Float(b1 / a0); self.b2 = Float(b2 / a0); self.a1 = Float(a1 / a0); self.a2 = Float(a2 / a0)
    }

    private static func angle(_ hertz: Float) -> Double { 2 * .pi * min(Double(hertz), studioSampleRate * 0.49) / studioSampleRate }

    mutating func setLowPass(_ hertz: Float, q: Double = 0.7071) {
        let w = Self.angle(hertz), c = cos(w), a = sin(w) / (2 * q)
        set((1 - c) / 2, 1 - c, (1 - c) / 2, 1 + a, -2 * c, 1 - a)
    }

    mutating func setHighPass(_ hertz: Float, q: Double = 0.7071) {
        let w = Self.angle(hertz), c = cos(w), a = sin(w) / (2 * q)
        set((1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + a, -2 * c, 1 - a)
    }

    mutating func setPeak(_ hertz: Float, _ db: Float, q: Double) {
        let w = Self.angle(hertz), c = cos(w), a = sin(w) / (2 * q), g = pow(10, Double(db) / 40)
        set(1 + a * g, -2 * c, 1 - a * g, 1 + a / g, -2 * c, 1 - a / g)
    }

    mutating func setLowShelf(_ hertz: Float, _ db: Float) {
        let w = Self.angle(hertz), c = cos(w), g = pow(10, Double(db) / 40), a = sin(w) * 0.7071, s = 2 * g.squareRoot() * a
        set(g * ((g + 1) - (g - 1) * c + s), 2 * g * ((g - 1) - (g + 1) * c), g * ((g + 1) - (g - 1) * c - s),
            (g + 1) + (g - 1) * c + s, -2 * ((g - 1) + (g + 1) * c), (g + 1) + (g - 1) * c - s)
    }

    mutating func setHighShelf(_ hertz: Float, _ db: Float) {
        let w = Self.angle(hertz), c = cos(w), g = pow(10, Double(db) / 40), a = sin(w) * 0.7071, s = 2 * g.squareRoot() * a
        set(g * ((g + 1) + (g - 1) * c + s), -2 * g * ((g - 1) + (g + 1) * c), g * ((g + 1) + (g - 1) * c - s),
            (g + 1) - (g - 1) * c + s, 2 * ((g - 1) - (g + 1) * c), (g + 1) - (g - 1) * c - s)
    }

    mutating func process(_ left: Samples, _ right: Samples, _ n: Int) {
        var f = self
        for i in 0..<n {
            let x = left[i], y = f.b0 * x + f.l1
            f.l1 = f.b1 * x - f.a1 * y + f.l2
            f.l2 = f.b2 * x - f.a2 * y + 1e-20
            left[i] = y
            let u = right[i], v = f.b0 * u + f.r1
            f.r1 = f.b1 * u - f.a1 * v + f.r2
            f.r2 = f.b2 * u - f.a2 * v + 1e-20
            right[i] = v
        }
        self = f
    }
}

/// How far a simple one-pole filter moves toward its input on each sample.
@inline(__always) func onePole(_ hertz: Float) -> Float { 1 - exp(-2 * .pi * min(hertz, 22000) / Float(studioSampleRate)) }

/// Remembers the recent past. Its size is a power of two.
final class DelayLine {
    let samples: Samples
    let mask: Int
    private(set) var head = 0

    init(atLeast frames: Int) {
        var size = 64
        while size < frames + 8 { size *= 2 }
        mask = size - 1
        samples = .allocate(capacity: size)
        samples.initialize(repeating: 0, count: size)
    }
    deinit { samples.deallocate() }

    func clear() { samples.update(repeating: 0, count: mask + 1); head = 0 }
    func advance(_ n: Int) { head = (head + n) & mask }

    /// The sample written `back` frames before place `at`, with the gaps between samples filled in smoothly.
    @inline(__always) static func read(_ samples: Samples, _ mask: Int, at: Int, back: Float) -> Float {
        let whole = Int(back), t = back - Float(whole), i = at - whole
        let a = samples[(i + 1) & mask], b = samples[i & mask], c = samples[(i - 1) & mask], d = samples[(i - 2) & mask]
        let c1 = 0.5 * (c - a), c2 = a - 2.5 * b + 2 * c - 0.5 * d, c3 = 0.5 * (d - a) + 1.5 * (b - c)
        return ((c3 * t + c2) * t + c1) * t + b
    }
}

/// Runs a distortion at four times the sample rate, so the overtones it makes don't fold back as harsh, out-of-tune noise.
final class Oversampler {
    /// Frames it holds the sound back.
    static let latency = 15
    private static let taps = 64
    nonisolated(unsafe) private static let up: Samples = {
        // Ends in three zeros, which makes the delay come out as a whole number of frames.
        let length = 61, h = Samples.allocate(capacity: taps)
        h.initialize(repeating: 0, count: taps)
        var sum = 0.0
        var raw = [Double](repeating: 0, count: length)
        for i in 0..<length {
            let x = Double(i - length / 2), cut = 0.222
            let sinc = x == 0 ? cut : sin(.pi * cut * x) / (.pi * x)
            let w = 0.42 + 0.5 * cos(2 * .pi * x / Double(length + 1)) + 0.08 * cos(4 * .pi * x / Double(length + 1))
            raw[i] = sinc * w; sum += raw[i]
        }
        for i in 0..<length { h[i] = Float(raw[i] / sum) }
        return h
    }()
    /// The same filter, backward and split four ways, so that each output is one straight multiply-and-add.
    nonisolated(unsafe) private static let phases: Samples = {
        let p = Samples.allocate(capacity: taps)
        for k in 0..<4 { for j in 0..<16 { (p + k * 16 + (15 - j)).initialize(to: up[k + 4 * j] * 4) } }
        return p
    }()
    nonisolated(unsafe) private static let down: Samples = {
        let p = Samples.allocate(capacity: taps)
        for i in 0..<taps { (p + taps - 1 - i).initialize(to: up[i]) }
        return p
    }()

    private let slow: Samples, fast: Samples
    private let phases = Oversampler.phases, down = Oversampler.down

    init() {
        slow = .allocate(capacity: 16 + Processor.grid); slow.initialize(repeating: 0, count: 16 + Processor.grid)
        fast = .allocate(capacity: 64 + Processor.grid * 4); fast.initialize(repeating: 0, count: 64 + Processor.grid * 4)
    }
    deinit { slow.deallocate(); fast.deallocate() }

    func clear() {
        slow.update(repeating: 0, count: 16 + Processor.grid)
        fast.update(repeating: 0, count: 64 + Processor.grid * 4)
    }

    @inline(__always) private static func dot16(_ a: Samples, _ b: Samples) -> SIMD16<Float> {
        UnsafeRawPointer(a).loadUnaligned(as: SIMD16<Float>.self) * UnsafeRawPointer(b).loadUnaligned(as: SIMD16<Float>.self)
    }

    /// At most one grid's worth of samples at a time.
    @inline(__always) func run(_ x: Samples, _ n: Int, _ shape: (Float) -> Float) {
        // 15 old samples sit in front of the new ones, and 63 in front of the sped-up ones.
        (slow + 15).update(from: x, count: n)
        for i in 0..<n {
            for k in 0..<4 { fast[63 + i * 4 + k] = shape(Self.dot16(slow + i, phases + k * 16).sum()) }
        }
        for i in 0..<n {
            let at = fast + i * 4
            x[i] = (Self.dot16(at, down) + Self.dot16(at + 16, down + 16) + Self.dot16(at + 32, down + 32) + Self.dot16(at + 48, down + 48)).sum()
        }
        memmove(slow, slow + n, 15 * MemoryLayout<Float>.stride)
        memmove(fast, fast + n * 4, 63 * MemoryLayout<Float>.stride)
    }
}
