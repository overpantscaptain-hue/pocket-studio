import AVFoundation
import StudioCore

enum AudioFileError: LocalizedError {
    case unreadable(String)
    var errorDescription: String? {
        switch self {
        case .unreadable(let name): "“\(name)” couldn't be read as audio. Try a WAV, MP3, M4A or AIFF file."
        }
    }
}

enum AudioFiles {
    /// Converts any audio file iOS understands to the project's format.
    static func convert(_ source: URL, to destination: URL) throws {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: source) } catch { throw AudioFileError.unreadable(source.lastPathComponent) }
        let from = file.processingFormat
        let channels = min(from.channelCount, 2)
        guard channels > 0, file.length > 0,
              let narrow = AVAudioFormat(standardFormatWithSampleRate: from.sampleRate, channels: channels),
              let target = AVAudioFormat(standardFormatWithSampleRate: studioSampleRate, channels: channels)
        else { throw AudioFileError.unreadable(source.lastPathComponent) }

        let writer = try WavWriter(url: destination, channels: Int(channels))
        do {
            if from.sampleRate == studioSampleRate {
                while let buffer = try read(file, as: narrow) { try write(buffer, to: writer) }
            } else {
                try resample(file, narrow: narrow, target: target, writer: writer)
            }
            try writer.close()
            guard writer.frameCount > 0 else { throw AudioFileError.unreadable(source.lastPathComponent) }
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func resample(_ file: AVAudioFile, narrow: AVAudioFormat, target: AVAudioFormat, writer: WavWriter) throws {
        guard let converter = AVAudioConverter(from: narrow, to: target) else { throw AudioFileError.unreadable(file.url.lastPathComponent) }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        var readError: (any Error)?
        while true {
            try Task.checkCancellation()
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 16_384) else { throw WavError.writeFailed }
            var failure: NSError?
            let status = converter.convert(to: out, error: &failure) { _, outStatus in
                do {
                    if let buffer = try read(file, as: narrow) { outStatus.pointee = .haveData; return buffer }
                } catch { readError = error }
                outStatus.pointee = .endOfStream
                return nil
            }
            if let error = readError ?? failure { throw error }
            try write(out, to: writer)
            if status == .endOfStream || status == .error || (status == .inputRanDry && out.frameLength == 0) { return }
        }
    }

    /// Reads the next block, keeping only the first two channels. Nil at the end of the file.
    private static func read(_ file: AVAudioFile, as format: AVAudioFormat) throws -> AVAudioPCMBuffer? {
        guard file.framePosition < file.length,
              let full = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384) else { return nil }
        try file.read(into: full)
        guard full.frameLength > 0 else { return nil }
        if file.processingFormat.channelCount == format.channelCount { return full }
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: full.frameLength),
              let a = full.floatChannelData, let b = out.floatChannelData else { return nil }
        out.frameLength = full.frameLength
        for c in 0..<Int(format.channelCount) { b[c].update(from: a[c], count: Int(full.frameLength)) }
        return out
    }

    private static func write(_ buffer: AVAudioPCMBuffer, to writer: WavWriter) throws {
        guard let data = buffer.floatChannelData else { return }
        try writer.write((0..<writer.channels).map { UnsafePointer(data[$0]) }, frames: Int(buffer.frameLength))
    }
}
