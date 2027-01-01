import Foundation

public struct Note: Hashable, Sendable {
    public var midi: Int
    public init(midi: Int) { self.midi = midi }
    public var name: String { ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"][((midi % 12) + 12) % 12] }
    public var octave: Int { Int((Double(midi) / 12).rounded(.down)) - 1 }
    public func frequency(a4: Double = 440) -> Double { a4 * pow(2, Double(midi - 69) / 12) }
}

public struct Tuning: Hashable, Identifiable, Sendable {
    public var name: String
    /// Lowest string first.
    public var strings: [Note]
    public var id: String { name }

    init(_ name: String, _ midi: [Int]) { self.name = name; strings = midi.map(Note.init) }

    public static let chromatic = Tuning("Any note", [])
    public static let all: [Tuning] = [
        chromatic,
        Tuning("Standard", [40, 45, 50, 55, 59, 64]),
        Tuning("Half step down", [39, 44, 49, 54, 58, 63]),
        Tuning("Whole step down", [38, 43, 48, 53, 57, 62]),
        Tuning("Drop D", [38, 45, 50, 55, 59, 64]),
        Tuning("Double drop D", [38, 45, 50, 55, 59, 62]),
        Tuning("DADGAD", [38, 45, 50, 55, 57, 62]),
        Tuning("Open D", [38, 45, 50, 54, 57, 62]),
        Tuning("Open G", [38, 43, 50, 55, 59, 62]),
        Tuning("Open C", [36, 43, 48, 55, 60, 64]),
        Tuning("Open E", [40, 47, 52, 56, 59, 64]),
        Tuning("Bass", [28, 33, 38, 43]),
    ]
}

public struct TunerReading: Equatable, Sendable {
    public var frequency: Double
    public var target: Note
    /// Position in the tuning, lowest string first. Nil for "Any note".
    public var string: Int?
    /// Negative is flat, positive is sharp.
    public var cents: Double

    public init(frequency: Double, tuning: Tuning, a4: Double = 440) {
        self.frequency = frequency
        func cents(_ n: Note) -> Double { 1200 * log2(frequency / n.frequency(a4: a4)) }
        if let i = tuning.strings.indices.min(by: { abs(cents(tuning.strings[$0])) < abs(cents(tuning.strings[$1])) }) {
            string = i; target = tuning.strings[i]
        } else {
            string = nil; target = Note(midi: Int((69 + 12 * log2(frequency / a4)).rounded()))
        }
        self.cents = cents(target)
    }
}

/// Finds the pitch of a single note (the YIN method).
public struct PitchDetector: Sendable {
    public static let windowSize = 8192
    private static let decimation = 4

    public init() {}

    /// `samples` should hold at least `windowSize` values, newest last. Returns nil for noise or silence.
    public func frequency(in samples: [Float], sampleRate: Double) -> Double? {
        guard samples.count >= Self.windowSize else { return nil }
        let d = Self.decimation
        let recent = samples.suffix(Self.windowSize)
        // Averaging before dropping samples keeps high harmonics from folding back as false pitches.
        var x: [Float] = []
        x.reserveCapacity(recent.count / d)
        var i = recent.startIndex
        while i + 2 * d <= recent.endIndex {
            var sum: Float = 0
            for k in 0..<2 * d { sum += recent[i + k] }
            x.append(sum / Float(2 * d))
            i += d
        }
        let mean = x.reduce(0, +) / Float(x.count)
        for j in x.indices { x[j] -= mean }
        let rms = (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot()
        guard rms > 0.0015 else { return nil }

        let rate = sampleRate / Double(d)
        let maxLag = min(Int(rate / 27), x.count / 2), minLag = max(2, Int(rate / 1100))
        let window = x.count - maxLag - 1
        var diff = [Float](repeating: 0, count: maxLag + 2)
        x.withUnsafeBufferPointer { p in
            for lag in 1...maxLag + 1 {
                var sum: Float = 0
                for j in 0..<window { let v = p[j] - p[j + lag]; sum += v * v }
                diff[lag] = sum
            }
        }
        var running: Float = 0
        var norm = [Float](repeating: 1, count: diff.count)
        for lag in 1..<diff.count {
            running += diff[lag]
            norm[lag] = running > 0 ? diff[lag] * Float(lag) / running : 1
        }
        var lag = minLag
        while lag <= maxLag {
            if norm[lag] < 0.15 {
                while lag < maxLag, norm[lag + 1] < norm[lag] { lag += 1 }
                let a = Double(diff[lag - 1]), b = Double(diff[lag]), c = Double(diff[lag + 1])
                let bend = a - 2 * b + c
                let shift = bend > 0 ? min(max((a - c) / (2 * bend), -1), 1) : 0
                return rate / (Double(lag) + shift)
            }
            lag += 1
        }
        return nil
    }
}
