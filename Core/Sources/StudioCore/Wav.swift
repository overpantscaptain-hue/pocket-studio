import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum WavError: LocalizedError {
    case notWav, unsupported, writeFailed
    public var errorDescription: String? {
        switch self {
        case .notWav: "The audio file is damaged or isn't a WAV file."
        case .unsupported: "The audio file uses a format the app can't play directly."
        case .writeFailed: "The audio couldn't be saved. The phone may be out of storage."
        }
    }
}

private extension Data {
    mutating func put<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
    func u16(_ at: Int) -> Int { Int(self[startIndex + at]) | Int(self[startIndex + at + 1]) << 8 }
    func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
    func tag(_ at: Int) -> String { String(decoding: self[startIndex + at..<startIndex + at + 4], as: UTF8.self) }
}

public enum WavFormat: Sendable {
    case float32, int24
    var bytes: Int { self == .float32 ? 4 : 3 }
}

/// Writes a WAV a block at a time. The header is refreshed about once a second, so if the app is
/// killed mid-recording, everything up to the last second still opens.
public final class WavWriter {
    public static let headerSize = 44

    public let url: URL
    public let channels: Int
    public let sampleRate: Double
    public private(set) var frameCount: Int64 = 0

    private let format: WavFormat
    private let handle: FileHandle
    private var framesAtLastHeader: Int64 = 0
    private var isClosed = false

    public init(url: URL, channels: Int, sampleRate: Double = studioSampleRate, format: WavFormat = .float32) throws {
        self.url = url; self.channels = channels; self.sampleRate = sampleRate; self.format = format
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw WavError.writeFailed }
        handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: header())
    }

    deinit { try? close() }

    private func header() -> Data {
        let block = channels * format.bytes
        let bytes = UInt32(clamping: frameCount * Int64(block))
        var d = Data(capacity: Self.headerSize)
        d.append(contentsOf: "RIFF".utf8); d.put(UInt32(clamping: Int64(bytes) + 36))
        d.append(contentsOf: "WAVEfmt ".utf8); d.put(UInt32(16))
        d.put(UInt16(format == .float32 ? 3 : 1)); d.put(UInt16(channels))
        d.put(UInt32(sampleRate)); d.put(UInt32(sampleRate) * UInt32(block))
        d.put(UInt16(block)); d.put(UInt16(format.bytes * 8))
        d.append(contentsOf: "data".utf8); d.put(bytes)
        return d
    }

    public func write(_ channelData: [UnsafePointer<Float>], frames: Int) throws {
        guard frames > 0 else { return }
        var d: Data
        switch format {
        case .float32:
            d = Data(count: frames * channels * 4)
            d.withUnsafeMutableBytes { raw in
                let out = raw.bindMemory(to: Float.self)
                for c in 0..<channels { let p = channelData[c]; for i in 0..<frames { out[i * channels + c] = p[i] } }
            }
        case .int24:
            d = Data(count: frames * channels * 3)
            d.withUnsafeMutableBytes { raw in
                let out = raw.bindMemory(to: UInt8.self)
                for c in 0..<channels {
                    let p = channelData[c]
                    for i in 0..<frames {
                        let v = Int32((min(max(p[i], -1), 1) * 8_388_607).rounded())
                        let o = (i * channels + c) * 3
                        out[o] = UInt8(truncatingIfNeeded: v)
                        out[o + 1] = UInt8(truncatingIfNeeded: v >> 8)
                        out[o + 2] = UInt8(truncatingIfNeeded: v >> 16)
                    }
                }
            }
        }
        try handle.write(contentsOf: d)
        frameCount += Int64(frames)
        if Double(frameCount - framesAtLastHeader) >= sampleRate { try refreshHeader() }
    }

    public func write(_ samples: [Float]) throws {
        try samples.withUnsafeBufferPointer { b in
            guard let p = b.baseAddress else { return }
            try write(Array(repeating: p, count: channels), frames: b.count)
        }
    }

    public func writeSilence(frames: Int) throws {
        var left = frames
        let zeros = [Float](repeating: 0, count: 4096)
        while left > 0 {
            try write(Array(zeros.prefix(min(left, zeros.count))))
            left -= zeros.count
        }
    }

    private func refreshHeader() throws {
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header())
        try handle.seekToEnd()
        framesAtLastHeader = frameCount
    }

    public func close() throws {
        guard !isClosed else { return }
        isClosed = true
        try refreshHeader()
        try handle.close()
    }
}

/// Audio the engine can read at any position. Files are memory-mapped, so a long song does not
/// have to fit in memory and opening one is instant.
public final class AudioSource: @unchecked Sendable {
    public let channels: Int
    public let frameCount: Int64
    public let sampleRate: Double
    /// Interleaved samples.
    public let samples: UnsafePointer<Float>

    private let mapping: (base: UnsafeMutableRawPointer, size: Int)?
    private let owned: UnsafeMutablePointer<Float>?

    public init(wav url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        defer { close(fd) }
        let size = Int(lseek(fd, 0, SEEK_END))
        guard size >= WavWriter.headerSize else { throw WavError.notWav }
        guard let base = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), base != MAP_FAILED else { throw WavError.notWav }
        do {
            let layout = try Self.layout(Data(bytes: base, count: min(size, 65_536)), fileSize: size)
            mapping = (base, size)
            owned = nil
            channels = layout.channels
            sampleRate = layout.rate
            frameCount = Int64(layout.body.count / (4 * layout.channels))
            samples = UnsafeRawPointer(base + layout.body.lowerBound).assumingMemoryBound(to: Float.self)
        } catch {
            munmap(base, size)
            throw error
        }
    }

    private static func layout(_ head: Data, fileSize: Int) throws -> (channels: Int, rate: Double, body: Range<Int>) {
        guard head.tag(0) == "RIFF", head.tag(8) == "WAVE" else { throw WavError.notWav }
        var at = 12, channels = 0, rate = 0.0, isFloat = false
        while at + 8 <= head.count {
            let size = head.u32(at + 4)
            switch head.tag(at) {
            case "fmt " where size >= 16 && at + 24 <= head.count:
                isFloat = head.u16(at + 8) == 3 && head.u16(at + 22) == 32
                channels = head.u16(at + 10)
                rate = Double(head.u32(at + 12))
            case "data":
                guard isFloat, (1...2).contains(channels), at % 4 == 0 else { throw WavError.unsupported }
                // A recording cut short by a crash can hold more audio than its header says.
                // Only the app's own 44-byte layout is trusted that way.
                let toEnd = fileSize - at - 8
                let count = at == 36 ? toEnd : min(size, toEnd)
                return (channels, rate, at + 8 ..< at + 8 + count)
            default: break
            }
            at += 8 + size + size % 2
        }
        throw WavError.unsupported
    }

    public init(samples values: [Float], channels: Int = 1) {
        let p = UnsafeMutablePointer<Float>.allocate(capacity: max(values.count, 1))
        p.initialize(repeating: 0, count: max(values.count, 1))
        values.withUnsafeBufferPointer { if let b = $0.baseAddress { p.update(from: b, count: values.count) } }
        owned = p; mapping = nil; samples = UnsafePointer(p)
        self.channels = channels
        sampleRate = studioSampleRate
        frameCount = Int64(values.count / channels)
    }

    deinit {
        owned?.deallocate()
        if let mapping { munmap(mapping.base, mapping.size) }
    }

    /// Asks the system to read this stretch from storage now, so the audio thread doesn't wait for it.
    public func preload(from frame: Int64, count: Int64) {
        guard let mapping else { return }
        let low = min(max(frame, 0), frameCount), high = min(max(frame + count, 0), frameCount)
        guard high > low else { return }
        let page = Int(sysconf(Int32(_SC_PAGESIZE)))
        let first = UnsafeRawPointer(samples + Int(low) * channels) - UnsafeRawPointer(mapping.base)
        let last = UnsafeRawPointer(samples + Int(high) * channels) - UnsafeRawPointer(mapping.base)
        let start = first / page * page
        madvise(mapping.base + start, last - start, MADV_WILLNEED)
    }
}
