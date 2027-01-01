import Foundation

public struct Peak: Equatable, Sendable {
    public var low: Float
    public var high: Float
    public static let silence = Peak(low: 0, high: 0)
}

/// Waveform overview at several zoom levels, so drawing cost doesn't depend on clip length.
public struct Waveform: Sendable {
    public static let baseBin = 256
    private static let ratio = 4

    private var levels: [[Peak]] = [[]]

    public init() {}

    public init(source: AudioSource) {
        let bins = Int((source.frameCount + Int64(Self.baseBin) - 1) / Int64(Self.baseBin))
        var base: [Peak] = []
        base.reserveCapacity(bins)
        let perBin = Self.baseBin * source.channels
        let total = Int(source.frameCount) * source.channels
        for b in 0..<bins {
            var low: Float = 0, high: Float = 0
            for i in b * perBin..<min((b + 1) * perBin, total) {
                let v = source.samples[i]
                if v < low { low = v }
                if v > high { high = v }
            }
            base.append(Peak(low: low, high: high))
        }
        levels = [base]
        while let last = levels.last, last.count > 64 {
            levels.append(stride(from: 0, to: last.count, by: Self.ratio).map { i in
                Self.merge(last[i..<min(i + Self.ratio, last.count)])
            })
        }
    }

    private static func merge(_ peaks: ArraySlice<Peak>) -> Peak {
        peaks.reduce(.silence) { Peak(low: min($0.low, $1.low), high: max($0.high, $1.high)) }
    }

    /// The loudest low and high between two frames, read from the coarsest level that is still accurate.
    public func peak(from start: Double, to end: Double) -> Peak {
        var level = 0, bin = Double(Self.baseBin)
        while level + 1 < levels.count, bin * Double(Self.ratio) <= end - start { level += 1; bin *= Double(Self.ratio) }
        let peaks = levels[level]
        let low = max(0, Int(start / bin))
        let high = min(peaks.count, max(low + 1, Int((end / bin).rounded(.up))))
        return low < high ? Self.merge(peaks[low..<high]) : .silence
    }
}

extension Waveform {
    /// A waveform that is still being recorded. It has one zoom level, which is enough for one growing take.
    public mutating func append(_ peaks: [Peak]) { levels[0].append(contentsOf: peaks) }
}
