import StudioCore

/// The picture on a track. Guessed from its name until you pick one.
enum TrackIcon: String, CaseIterable {
    case audio, voice, guitar, amp, drums, keys, tape, disc

    init(_ track: Track) {
        if let chosen = track.icon.flatMap(TrackIcon.init(rawValue:)) { self = chosen; return }
        let name = track.name.lowercased()
        func has(_ words: String...) -> Bool { words.contains { name.contains($0) } }
        self = if has("vocal", "vox", "voice", "sing", "choir", "harmon", "scream", "whisper") { .voice }
            else if has("drum", "beat", "kick", "snare", "hat", "perc", "clap", "tamb", "shaker") { .drums }
            else if has("amp", "fuzz", "distort", "noise") { .amp }
            else if has("guitar", "gtr", "acoustic", "electric", "bass", "riff", "strum", "banjo", "uke") { .guitar }
            else if has("piano", "key", "synth", "organ", "rhodes", "pad", "string") { .keys }
            else if has("tape", "loop") { .tape }
            else if has("sample", "vinyl", "record") { .disc }
            else { .audio }
    }

    var title: String {
        switch self {
        case .audio: "Audio"
        case .voice: "Voice"
        case .guitar: "Guitar"
        case .amp: "Amp"
        case .drums: "Drums"
        case .keys: "Keys"
        case .tape: "Tape"
        case .disc: "Disc"
        }
    }

    var symbol: String {
        switch self {
        case .audio: "waveform"
        case .voice: "music.mic"
        case .guitar: "guitars.fill"
        case .amp: "amplifier"
        case .drums: "square.grid.2x2.fill"
        case .keys: "pianokeys"
        case .tape: "recordingtape"
        case .disc: "opticaldisc"
        }
    }
}
