import Foundation

public enum ExportError: LocalizedError {
    case emptySong
    public var errorDescription: String? { "There's nothing to export yet. Record or import something first." }
}

public enum Exporter {
    /// Renders the whole song to a 24-bit WAV, without the metronome. It ends once echoes and reverb have died away,
    /// or after half a second.
    public static func writeWav(_ project: Project, sources: [String: AudioSource], to url: URL,
                                progress: (Double) -> Void = { _ in }) throws {
        guard project.end > 0 else { throw ExportError.emptySong }
        let renderer = Renderer()
        renderer.load(project, sources: sources, metronome: false, useLoop: false)
        renderer.play(from: 0)
        let end = Int64((Double(project.end) / project.rate).rounded(.up)), least = end + frames(seconds: 0.5)
        let total = max(least, Int64((Double(project.end + project.tail) / project.rate).rounded(.up)))
        // If something is still sounding at the very end, such as hiss, it fades instead of stopping dead.
        let fade = min(frames(seconds: 1), total - end)
        var quiet: Int64 = 0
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
                        var peak: Float = 0
                        for i in 0..<n {
                            let before = total - done - Int64(i)
                            if before < fade { let g = Float(before) / Float(fade); l[i] *= g; r[i] *= g }
                            peak = max(peak, abs(l[i]), abs(r[i]))
                        }
                        quiet = peak < 0.0003 ? quiet + Int64(n) : 0
                        try writer.write([UnsafePointer(l.baseAddress!), UnsafePointer(r.baseAddress!)], frames: n)
                    }
                }
                done += Int64(n)
                progress(Double(done) / Double(total))
                // A slow echo can be silent for a couple of seconds between repeats.
                if done >= least, quiet > frames(seconds: 2.7 / project.rate) { break }
            }
            try writer.close()
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// Renders one track with its effects, before its volume and pan, to stand in for it.
    public static func freeze(_ id: UUID, of project: Project, sources: [String: AudioSource], to url: URL) throws {
        guard let t = project.trackIndex(id), !project.tracks[t].clips.isEmpty else { throw ExportError.emptySong }
        var alone = project
        alone.tracks = [project.tracks[t]]
        alone.tracks[0].volume = 1; alone.tracks[0].pan = 0; alone.tracks[0].isMuted = false; alone.tracks[0].frozen = nil
        alone.masterEffects = []; alone.semitones = 0
        // Turned far down on the way out and back up in the file, so that loud effects never reach the song's limiter.
        let headroom: Float = 64
        alone.masterVolume = 1 / headroom
        let renderer = Renderer()
        renderer.load(alone, sources: sources, metronome: false, useLoop: false)
        renderer.play(from: 0)
        // Hiss goes on for as long as the song does.
        let total = project.end + max(alone.tail, frames(seconds: 0.5)), block = 4096
        var left = [Float](repeating: 0, count: block), right = left
        let writer = try WavWriter(url: url, channels: 2)
        do {
            var done: Int64 = 0
            while done < total {
                try Task.checkCancellation()
                let n = Int(min(Int64(block), total - done))
                try left.withUnsafeMutableBufferPointer { l in
                    try right.withUnsafeMutableBufferPointer { r in
                        renderer.render(frames: n, hostSeconds: 0, left: l.baseAddress!, right: r.baseAddress!)
                        for i in 0..<n { l[i] *= headroom; r[i] *= headroom }
                        try writer.write([UnsafePointer(l.baseAddress!), UnsafePointer(r.baseAddress!)], frames: n)
                    }
                }
                done += Int64(n)
            }
            try writer.close()
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
