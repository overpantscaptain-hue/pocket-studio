import Foundation

/// What the sound is coming out of. This decides whether live monitoring makes sense.
public enum OutputKind: String, Codable, Sendable {
    case wired, bluetooth, usb, speaker, other

    public var allowsMonitoring: Bool { self == .wired || self == .usb }

    public var monitoringNote: String? {
        switch self {
        case .wired, .usb: nil
        case .bluetooth: "Your voice would reach Bluetooth headphones too late to sing along to, so live monitoring is off. Takes are lined up automatically."
        case .speaker: "Plug in headphones to hear yourself. Through the speaker it would feed back, and the mic would pick up your tracks."
        case .other: "Live monitoring needs wired headphones."
        }
    }
}

public struct RecordingTiming: Equatable, Sendable {
    /// When the first recorded sample was captured, on the same clock as the anchor.
    public var firstSampleHost: Double
    public var anchor: ClockAnchor
    /// Delay between the app and your ears, plus between the mic and the app.
    public var latency: Double
    /// Song frames that pass for each real one, when the whole song is sped up or slowed down.
    public var rate: Double

    public init(firstSampleHost: Double, anchor: ClockAnchor, latency: Double, rate: Double = 1) {
        self.firstSampleHost = firstSampleHost; self.anchor = anchor; self.latency = latency; self.rate = rate
    }

    /// Where the file's first sample belongs in the song. This can be before the start of the song.
    public var fileStart: Int64 {
        anchor.frame + Int64(((firstSampleHost - anchor.hostSeconds - latency) * studioSampleRate * rate).rounded())
    }

    /// Turns the raw recording into a clip covering `start` onward (up to `end`, when given).
    public func clip(name: String, file: String, recorded: Int64, start: Int64, end: Int64? = nil) -> Clip? {
        let begin = max(start, fileStart)
        let finish = min(fileStart + recorded, end ?? .max)
        // Under 50 ms is an accidental tap, not a take.
        guard finish - begin >= frames(seconds: 0.05) else { return nil }
        return Clip(name: name, file: file, start: begin, sourceOffset: begin - fileStart, length: finish - begin, isTake: true)
    }

    /// Turns one long recording made over a loop into a clip with a take for every pass.
    /// The last pass counts if at least a quarter of it was played. The newest complete take is the one chosen.
    public func takes(name: String, file: String, recorded: Int64, loop: Range<Int64>) -> Clip? {
        let length = Int64(loop.count), first = loop.lowerBound - fileStart
        let available = recorded - first
        let full = available / length, rest = available % length
        guard available > 0, full > 0 else { return clip(name: name, file: file, recorded: recorded, start: loop.lowerBound, end: loop.upperBound) }
        let count = full + (rest >= length / 4 ? 1 : 0)
        // If the mic woke up a moment late, every take starts that much later.
        let late = max(0, -first)
        var clip = Clip(name: name, file: file, start: loop.lowerBound + late, length: length - late, isTake: true)
        if count > 1 { clip.takes = (0..<count).map { first + $0 * length }; clip.take = Int(full) - 1 }
        clip.sourceOffset = first + (full - 1) * length + late
        return clip
    }
}

/// Measures leftover delay by playing chirps through the headphones and finding them in the mic signal.
public enum Calibration {
    public struct Result: Equatable, Sendable {
        /// Extra delay in seconds beyond what iOS reports. Add it to the latency for this device.
        public var offset: Double
        public var matched: Int
    }

    /// Uneven spacing, so a chirp can't be mistaken for its neighbor.
    public static let chirpStarts: [Int64] = [0.5, 1.4, 2.4, 3.2, 4.25, 5.1, 6.15].map { frames(seconds: $0) }
    public static let duration: Int64 = frames(seconds: 7.5)

    static let chirp: [Float] = {
        let n = 480
        return (0..<n).map { i in
            let t = Double(i) / Double(n)
            let phase = 2 * Double.pi * (1000 * t + 2000 * t * t) * Double(n) / studioSampleRate
            return Float(sin(phase) * sin(.pi * t))
        }
    }()

    public static func testSignal() -> [Float] {
        var out = [Float](repeating: 0, count: Int(duration))
        for start in chirpStarts { for (i, v) in chirp.enumerated() { out[Int(start) + i] = v * 0.8 } }
        return out
    }

    /// `recordingStart` is where the recording's first sample sits on the test signal's timeline.
    public static func measure(_ recording: UnsafeBufferPointer<Float>, recordingStart: Int64) -> Result? {
        let early = frames(seconds: -0.1), late = frames(seconds: 0.45)
        var lags: [Int64] = []
        let chirp = Self.chirp
        for start in chirpStarts {
            var best: (score: Float, lag: Int64) = (0, 0)
            var sum: Float = 0, tested = 0
            for lag in early...late {
                let at = Int(start + lag - recordingStart)
                guard at >= 0, at + chirp.count <= recording.count else { continue }
                var dot: Float = 0
                chirp.withUnsafeBufferPointer { c in for i in 0..<c.count { dot += c[i] * recording[at + i] } }
                dot = abs(dot)
                sum += dot; tested += 1
                if dot > best.score { best = (dot, lag) }
            }
            // The chirp has to stand well clear of the room noise around it.
            if tested > 1000, best.score > 8 * sum / Float(tested), best.score > 0.02 { lags.append(best.lag) }
        }
        guard lags.count >= 4 else { return nil }
        let median = lags.sorted()[lags.count / 2]
        let close = lags.filter { abs($0 - median) <= frames(seconds: 0.004) }
        guard close.count >= 4 else { return nil }
        return Result(offset: Double(close.reduce(0, +)) / Double(close.count) / studioSampleRate, matched: close.count)
    }
}
