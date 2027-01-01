import Foundation

/// Every project runs at one fixed rate. Positions on the timeline are whole frames at this rate.
public let studioSampleRate: Double = 48_000

public func frames(seconds: Double) -> Int64 { Int64((seconds * studioSampleRate).rounded()) }
public func seconds(frames: Int64) -> Double { Double(frames) / studioSampleRate }

public struct TimeSignature: Codable, Hashable, Sendable {
    public var beats: Int
    public var unit: Int

    public static let common = TimeSignature(4, 4)

    public init(_ beats: Int, _ unit: Int) {
        self.beats = min(max(beats, 1), 32)
        self.unit = [1, 2, 4, 8, 16].contains(unit) ? unit : 4
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(Int.self, forKey: .beats), try c.decode(Int.self, forKey: .unit))
    }

    public var label: String { "\(beats)/\(unit)" }
    public var quartersPerBeat: Double { 4 / Double(unit) }
    public var quartersPerBar: Double { Double(beats) * quartersPerBeat }

    /// Beats inside the bar that get a lighter accent: 6/8 is felt as 3+3, 7/8 as 2+2+3, 5/8 as 2+3.
    public var groupStarts: Set<Int> {
        guard unit >= 8, beats > 3 else { return [] }
        var starts: Set<Int> = []
        if beats % 3 == 0 {
            for b in stride(from: 3, to: beats, by: 3) { starts.insert(b) }
        } else {
            var b = 2
            while beats - b >= 2 { starts.insert(b); b += 2 }
        }
        return starts
    }
}

public struct SignatureChange: Codable, Hashable, Sendable {
    /// Zero-based bar where the signature takes over.
    public var bar: Int
    public var signature: TimeSignature
    public init(bar: Int, signature: TimeSignature) { self.bar = bar; self.signature = signature }
}

public enum BeatAccent: Int, Sendable { case bar = 2, group = 1, beat = 0 }

public struct GridBeat: Equatable, Sendable {
    public var frame: Int64
    public var bar: Int
    public var beat: Int
    public var accent: BeatAccent
}

public struct BarBeat: Equatable, Sendable {
    public var bar: Int
    public var beat: Int
    public var fraction: Double
}

/// Tempo plus time-signature changes. `bpm` always counts quarter notes.
public struct TempoMap: Codable, Hashable, Sendable {
    public static let bpmRange: ClosedRange<Double> = 30...300

    public private(set) var bpm: Double
    public private(set) var changes: [SignatureChange]

    public init(bpm: Double = 120, signature: TimeSignature = .common) {
        self.bpm = Self.clamp(bpm)
        changes = [SignatureChange(bar: 0, signature: signature)]
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(bpm: try c.decodeIfPresent(Double.self, forKey: .bpm) ?? 120)
        for change in try c.decodeIfPresent([SignatureChange].self, forKey: .changes) ?? [] {
            setSignature(change.signature, atBar: change.bar)
        }
    }

    private static func clamp(_ bpm: Double) -> Double {
        bpm.isFinite ? min(max(bpm, bpmRange.lowerBound), bpmRange.upperBound) : 120
    }

    public var framesPerQuarter: Double { studioSampleRate * 60 / bpm }

    public mutating func setBPM(_ value: Double) { bpm = Self.clamp(value) }

    public mutating func setSignature(_ signature: TimeSignature, atBar bar: Int) {
        let bar = max(0, bar)
        changes.removeAll { $0.bar == bar }
        changes.append(SignatureChange(bar: bar, signature: signature))
        changes.sort { $0.bar < $1.bar }
        // A change to the signature already in force does nothing, so drop it.
        var kept: [SignatureChange] = []
        for change in changes where kept.last?.signature != change.signature { kept.append(change) }
        changes = kept
    }

    public mutating func removeChange(atBar bar: Int) {
        guard bar > 0 else { return }
        let remaining = changes.filter { $0.bar != bar }
        changes = [remaining[0]]
        for change in remaining.dropFirst() { setSignature(change.signature, atBar: change.bar) }
    }

    public func signature(atBar bar: Int) -> TimeSignature {
        changes.last { $0.bar <= max(0, bar) }?.signature ?? .common
    }

    private func quarters(atBar bar: Int) -> Double {
        var total = 0.0
        for (i, change) in changes.enumerated() where change.bar < bar {
            let end = i + 1 < changes.count ? min(changes[i + 1].bar, bar) : bar
            total += Double(end - change.bar) * change.signature.quartersPerBar
        }
        return total
    }

    public func frame(bar: Int, beat: Int = 0) -> Int64 {
        let q = quarters(atBar: bar) + Double(beat) * signature(atBar: bar).quartersPerBeat
        return Int64((q * framesPerQuarter).rounded())
    }

    public func barBeat(at frame: Int64) -> BarBeat {
        // Half a frame of slack so a position rounded from a beat still reads as that beat.
        let q = (Double(max(0, frame)) + 0.5) / framesPerQuarter
        var start = 0.0
        for (i, change) in changes.enumerated() {
            let perBar = change.signature.quartersPerBar
            let isLast = i + 1 == changes.count
            let end = isLast ? Double.infinity : start + Double(changes[i + 1].bar - change.bar) * perBar
            if q < end {
                let bars = ((q - start) / perBar).rounded(.down)
                let beats = (q - start - bars * perBar) / change.signature.quartersPerBeat
                let beat = min(Int(beats), change.signature.beats - 1)
                return BarBeat(bar: change.bar + Int(bars), beat: beat, fraction: max(0, beats - Double(beat)))
            }
            start = end
        }
        return BarBeat(bar: 0, beat: 0, fraction: 0)
    }

    /// Every beat with `range.lowerBound <= frame < range.upperBound`.
    public func beats(in range: Range<Int64>) -> [GridBeat] {
        guard range.upperBound > 0, !range.isEmpty else { return [] }
        var result: [GridBeat] = []
        var bar = barBeat(at: range.lowerBound).bar
        while true {
            let signature = signature(atBar: bar)
            let groups = signature.groupStarts
            let barStart = quarters(atBar: bar)
            for beat in 0..<signature.beats {
                let q = barStart + Double(beat) * signature.quartersPerBeat
                let f = Int64((q * framesPerQuarter).rounded())
                if f >= range.upperBound { return result }
                if f >= range.lowerBound {
                    let accent: BeatAccent = beat == 0 ? .bar : groups.contains(beat) ? .group : .beat
                    result.append(GridBeat(frame: f, bar: bar, beat: beat, accent: accent))
                }
            }
            bar += 1
        }
    }

    public func nearestBeat(to frame: Int64) -> Int64 {
        guard frame > 0 else { return 0 }
        let here = barBeat(at: frame)
        let low = self.frame(bar: here.bar, beat: here.beat)
        let wraps = here.beat + 1 >= signature(atBar: here.bar).beats
        let high = wraps ? self.frame(bar: here.bar + 1) : self.frame(bar: here.bar, beat: here.beat + 1)
        return frame - low <= high - frame ? low : high
    }

    /// One bar of beats leading into `frame`, as offsets before it (so all are negative).
    public func countIn(before frame: Int64) -> (length: Int64, beats: [GridBeat]) {
        let signature = signature(atBar: barBeat(at: frame).bar)
        let perBeat = signature.quartersPerBeat * framesPerQuarter
        let length = Int64((Double(signature.beats) * perBeat).rounded())
        let groups = signature.groupStarts
        let beats = (0..<signature.beats).map { b in
            GridBeat(frame: Int64((Double(b) * perBeat).rounded()) - length, bar: -1, beat: b,
                     accent: b == 0 ? .bar : groups.contains(b) ? .group : .beat)
        }
        return (length, beats)
    }
}

/// Works out a tempo from taps, ignoring pauses.
public struct TapTempo: Sendable {
    private var taps: [Double] = []
    public init() {}

    public mutating func tap(at time: Double) -> Double? {
        if let last = taps.last, time - last > 2 || time <= last { taps = [] }
        taps.append(time)
        if taps.count > 8 { taps.removeFirst() }
        guard taps.count >= 3 else { return nil }
        let bpm = 60 * Double(taps.count - 1) / (taps[taps.count - 1] - taps[0])
        return TempoMap.bpmRange.contains(bpm) ? bpm.rounded() : nil
    }
}
