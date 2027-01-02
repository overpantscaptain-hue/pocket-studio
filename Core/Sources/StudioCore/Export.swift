import Foundation

public enum ExportError: LocalizedError {
    case emptySong
    public var errorDescription: String? { "There's nothing to export yet. Record or import something first." }
}

public enum Exporter {
    /// Renders the whole song to a 24-bit WAV, without the metronome. Half a second is added at the end.
    public static func writeWav(_ project: Project, sources: [String: AudioSource], to url: URL,
                                progress: (Double) -> Void = { _ in }) throws {
        guard project.end > 0 else { throw ExportError.emptySong }
        let renderer = Renderer()
        renderer.load(project, sources: sources, metronome: false, useLoop: false)
        renderer.play(from: 0)
        let total = Int64((Double(project.end) / project.rate).rounded(.up)) + frames(seconds: 0.5)
        let block = 4096
        var left = [Float](repeating: 0, count: block), right = left
        let writer = try WavWriter(url: url, channels: 2, format: .int24)
        do {
            var done: Int64 = 0
            while done < total {
                try Task.checkCancellation()
                let n = Int(min(Int64(block), total - done))
                try left.withUnsafeMutableBufferPointer { l in
                    try right.withUnsafeMutableBufferPointer { r in
                        renderer.render(frames: n, hostSeconds: 0, left: l.baseAddress!, right: r.baseAddress!)
                        try writer.write([UnsafePointer(l.baseAddress!), UnsafePointer(r.baseAddress!)], frames: n)
                    }
                }
                done += Int64(n)
                progress(Double(done) / Double(total))
            }
            try writer.close()
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
