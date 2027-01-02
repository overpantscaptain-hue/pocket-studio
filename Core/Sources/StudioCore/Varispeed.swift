import Foundation

/// Speed and pitch changed together, the way a tape machine does it.
public enum Varispeed {
    public static let range: ClosedRange<Double> = -12...12

    /// Steps of a tenth of a semitone, so a setting can be found again.
    public static func clamp(_ semitones: Double) -> Double {
        semitones.isFinite ? (min(max(semitones, range.lowerBound), range.upperBound) * 10).rounded() / 10 : 0
    }

    public static func rate(_ semitones: Double) -> Double { pow(2, clamp(semitones) / 12) }

    public static func label(_ semitones: Double) -> String {
        semitones == 0 ? "Normal" : String(format: "%+.1f st", semitones)
    }

    /// The name of a processed copy. The same settings always give the same name, so it's only made once.
    public static func fileName(_ original: String, semitones: Double, isReversed: Bool) -> String {
        let base = original.hasSuffix(".wav") ? String(original.dropLast(4)) : original
        let parts = [semitones == 0 ? nil : String(format: "%+.1f st", semitones), isReversed ? "reversed" : nil].compactMap { $0 }
        return parts.isEmpty ? original : "\(base) (\(parts.joined(separator: ", "))).wav"
    }

    static func length(_ frames: Int64, rate: Double) -> Int64 { max(1, Int64((Double(frames) / rate).rounded(.up))) }

    /// Writes a copy of `source` at another speed, backwards if asked.
    public static func render(_ source: AudioSource, rate: Double, isReversed: Bool, to url: URL) throws {
        // Finished files only ever appear under their real name.
        let working = url.appendingPathExtension("part")
        let writer = try WavWriter(url: working, channels: source.channels)
        do {
            let total = length(source.frameCount, rate: rate), last = source.frameCount - 1, channels = source.channels
            let table = SincTable(rate: rate)
            let block = 8192
            var out = [[Float]](repeating: [Float](repeating: 0, count: block), count: channels)
            var window = [Float](repeating: 0, count: SincTable.taps)
            var done: Int64 = 0
            while done < total {
                try Task.checkCancellation()
                let n = Int(min(Int64(block), total - done))
                for i in 0..<n {
                    let at = Double(done + Int64(i)) * rate
                    let whole = Int64(at), fraction = Float(at - Double(whole))
                    for c in 0..<channels {
                        if rate == 1 {
                            out[c][i] = source.samples[Int(isReversed ? last - whole : whole) * channels + c]
                            continue
                        }
                        for t in 0..<SincTable.taps {
                            let f = whole + Int64(t - SincTable.center)
                            window[t] = f < 0 || f > last ? 0 : source.samples[Int(isReversed ? last - f : f) * channels + c]
                        }
                        out[c][i] = window.withUnsafeBufferPointer { table.value($0.baseAddress!, fraction) }
                    }
                }
                if channels == 2 {
                    try out[0].withUnsafeBufferPointer { l in try out[1].withUnsafeBufferPointer { r in try writer.write([l.baseAddress!, r.baseAddress!], frames: n) } }
                } else {
                    try out[0].withUnsafeBufferPointer { try writer.write([$0.baseAddress!], frames: n) }
                }
                done += Int64(n)
            }
            try writer.close()
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.moveItem(at: working, to: url)
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: working)
            throw error
        }
    }
}

/// Reads between samples cleanly. Worked out ahead of time, so the audio thread only looks it up.
final class SincTable: @unchecked Sendable {
    static let taps = 32
    /// The tap that lines up with the sample itself.
    static let center = 15
    private static let phases = 512
    private let values: UnsafeMutablePointer<Float>

    init(rate: Double) {
        let taps = Self.taps, phases = Self.phases
        values = .allocate(capacity: taps * (phases + 1))
        // Speeding up would fold the highest notes back down, so they're filtered out first.
        let cutoff = 0.95 * min(1, 1 / rate)
        for p in 0...phases {
            var sum = 0.0
            var row = [Double](repeating: 0, count: taps)
            for t in 0..<taps {
                let x = Double(t - Self.center) - Double(p) / Double(phases)
                let edge = x / Double(taps / 2)
                let window = abs(edge) >= 1 ? 0 : 0.42 + 0.5 * cos(.pi * edge) + 0.08 * cos(2 * .pi * edge)
                row[t] = (x == 0 ? 1 : sin(.pi * cutoff * x) / (.pi * cutoff * x)) * window
                sum += row[t]
            }
            for t in 0..<taps { (values + p * taps + t).initialize(to: Float(row[t] / sum)) }
        }
    }

    deinit { values.deallocate() }

    @inline(__always) func value(_ input: UnsafePointer<Float>, _ fraction: Float) -> Float {
        let place = fraction * Float(Self.phases), p = Int(place), mix = place - Float(p)
        let a = values + p * Self.taps, b = values + min(p + 1, Self.phases) * Self.taps
        var sum: Float = 0
        for t in 0..<Self.taps { sum += input[t] * (a[t] + (b[t] - a[t]) * mix) }
        return sum
    }
}

extension Clip {
    /// Points the clip at a processed copy of its recording, keeping the same piece of sound in the same place.
    mutating func process(file: String, original: String, originalLength: Int64, semitones: Double, isReversed: Bool) {
        let old = Varispeed.rate(self.semitones), new = Varispeed.rate(semitones), total = Double(originalLength)
        let wasReversed = self.isReversed
        func convert(_ edge: Int64) -> Int64 {
            let source = wasReversed ? total - Double(edge) * old : Double(edge) * old
            return Int64(((isReversed ? total - source : source) / new).rounded())
        }
        let a = convert(sourceOffset), b = convert(sourceOffset + length)
        sourceOffset = min(a, b)
        length = max(1, abs(b - a))
        takes = takes.map(convert)
        fadeIn = Int64(Double(fadeIn) * old / new); fadeOut = Int64(Double(fadeOut) * old / new)
        self.file = file
        self.original = file == original ? nil : original
        self.semitones = semitones; self.isReversed = isReversed
        fitFades()
    }

    /// Switches to another pass of the same loop. Everything else about the clip stays put.
    mutating func choose(take index: Int) {
        guard takes.indices.contains(index), takes.indices.contains(take) else { return }
        sourceOffset += takes[index] - takes[take]
        take = index
    }

    /// Two pieces of different takes, side by side.
    func isComped(with next: Clip) -> Bool {
        takes.count > 1 && !next.takes.isEmpty && file == next.file && end == next.start && take != next.take
    }
}

extension Project {
    public mutating func process(_ id: UUID, file: String, original: String, originalLength: Int64, semitones: Double, isReversed: Bool) {
        guard let at = clip(id) else { return }
        var clip = tracks[at.track].clips.remove(at: at.clip)
        clip.process(file: file, original: original, originalLength: originalLength, semitones: semitones, isReversed: isReversed)
        tracks[at.track].place(clip)
    }

    public mutating func choose(take index: Int, for id: UUID) {
        guard let at = clip(id) else { return }
        tracks[at.track].clips[at.clip].choose(take: index)
    }

    public mutating func keepOnlyCurrentTake(of id: UUID) {
        guard let at = clip(id) else { return }
        tracks[at.track].clips[at.clip].takes = []
        tracks[at.track].clips[at.clip].take = 0
    }
}
