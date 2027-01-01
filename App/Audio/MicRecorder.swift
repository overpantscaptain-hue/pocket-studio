import AVFoundation
import StudioCore
import Synchronization

/// Mach ticks to seconds. Playback and recording both use this, so their times can be compared.
enum HostClock {
    private static let scale: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()
    static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * scale }
    static var now: Double { seconds(mach_absolute_time()) }
}

enum InputChannels: String, CaseIterable, Identifiable, Sendable {
    case first = "Input 1", second = "Input 2", both = "Stereo"
    var id: String { rawValue }
}

struct RecordedFile: Sendable {
    var url: URL
    var frames: Int64
    var sampleRate: Double
    /// When the first sample was captured.
    var firstSampleHost: Double
}

/// Receives the microphone signal: writes takes to disk and feeds the level meter and tuner.
/// iOS delivers this on a background thread, never the audio thread, so locks and file writes are fine.
final class MicRecorder: Sendable {
    private struct State {
        var writer: WavWriter?
        var channels = InputChannels.first
        var firstHost: Double?
        var nextSample: AVAudioFramePosition = 0
        var failure: (any Error)?
        var pendingPeaks: [Peak] = []
        var bin = Peak.silence
        var binCount = 0
        var binPower: Float = 0
        var level: Float = 0
        var recent: [Float] = []
        var sampleRate = studioSampleRate
    }

    private let state = Mutex(State())

    func begin(url: URL, sampleRate: Double, channels: InputChannels) throws {
        let writer = try WavWriter(url: url, channels: channels == .both ? 2 : 1, sampleRate: sampleRate)
        state.withLock { s in
            s.writer = writer
            s.channels = channels
            s.firstHost = nil; s.failure = nil
            s.pendingPeaks = []; s.bin = .silence; s.binCount = 0; s.binPower = 0
        }
    }

    /// Nil when nothing was captured.
    func finish() throws -> RecordedFile? {
        try state.withLock { s in
            guard let writer = s.writer else { return nil }
            s.writer = nil
            try writer.close()
            if let failure = s.failure, writer.frameCount == 0 { throw failure }
            guard let host = s.firstHost, writer.frameCount > 0 else { return nil }
            return RecordedFile(url: writer.url, frames: writer.frameCount, sampleRate: writer.sampleRate, firstSampleHost: host)
        }
    }

    var firstSampleHost: Double? { state.withLock { $0.firstHost } }
    var failure: (any Error)? { state.withLock { $0.failure } }

    func takePeaks() -> [Peak] { state.withLock { s in defer { s.pendingPeaks = [] }; return s.pendingPeaks } }
    func takeLevel() -> Float { state.withLock { s in defer { s.level = 0 }; return s.level } }
    func recentSamples() -> (samples: [Float], sampleRate: Double) { state.withLock { ($0.recent, $0.sampleRate) } }
    func clearRecent() { state.withLock { $0.recent = []; $0.level = 0 } }

    func receive(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime, choosing channels: InputChannels) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let n = Int(buffer.frameLength)
        let available = Int(buffer.format.channelCount)
        let first = channels == .second && available > 1 ? 1 : 0
        let a = UnsafePointer(data[first])
        let b = UnsafePointer(data[available > 1 ? 1 : 0])

        state.withLock { s in
            s.sampleRate = buffer.format.sampleRate
            s.recent.append(contentsOf: UnsafeBufferPointer(start: a, count: n))
            let extra = s.recent.count - PitchDetector.windowSize
            if extra > 0 { s.recent.removeFirst(extra) }
            for i in 0..<n { s.level = max(s.level, abs(a[i])) }

            guard let writer = s.writer, s.failure == nil else { return }
            do {
                if s.firstHost == nil {
                    s.firstHost = time.isHostTimeValid
                        ? HostClock.seconds(time.hostTime)
                        : HostClock.now - Double(n) / buffer.format.sampleRate
                } else if time.isSampleTimeValid, time.sampleTime > s.nextSample {
                    // If iOS dropped audio, leave a gap so everything after it stays in time.
                    let missing = time.sampleTime - s.nextSample
                    if missing < AVAudioFramePosition(buffer.format.sampleRate * 10) { try writer.writeSilence(frames: Int(missing)) }
                }
                if time.isSampleTimeValid { s.nextSample = time.sampleTime + AVAudioFramePosition(n) }
                try writer.write(writer.channels == 2 ? [a, b] : [a], frames: n)
            } catch {
                s.failure = error
            }
            // Drawn at the file's own rate, scaled to the timeline by whoever shows it.
            for i in 0..<n {
                s.bin.low = min(s.bin.low, a[i]); s.bin.high = max(s.bin.high, a[i])
                s.binPower += a[i] * a[i]
                s.binCount += 1
                if s.binCount == Waveform.baseBin {
                    s.bin.rms = (s.binPower / Float(Waveform.baseBin)).squareRoot()
                    s.pendingPeaks.append(s.bin)
                    s.bin = .silence; s.binCount = 0; s.binPower = 0
                }
            }
        }
    }
}
