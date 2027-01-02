import Foundation

public struct Clip: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// File name inside the project's Audio folder.
    public var file: String
    public var start: Int64
    /// Frames skipped at the head of the file. Recordings keep their count-in here, out of earshot.
    /// Negative when the clip begins before its audio does, as a reversed unfinished take can.
    public var sourceOffset: Int64
    public var length: Int64
    public var gain: Float
    /// Made with the mic here, so peaks at full scale mean it was recorded too loud.
    public var isTake: Bool
    /// Fade lengths in frames.
    public var fadeIn: Int64 = 0
    public var fadeOut: Int64 = 0
    /// The untouched recording, when `file` is a reversed or varispeed copy of it.
    public var original: String?
    public var semitones: Double = 0
    public var isReversed = false
    /// Loop recording keeps every pass in one file. This is where each pass has the same beat, and `take` is the one playing.
    public var takes: [Int64] = []
    public var take = 0

    public init(id: UUID = UUID(), name: String, file: String, start: Int64,
                sourceOffset: Int64 = 0, length: Int64, gain: Float = 1, isTake: Bool = false) {
        self.id = id; self.name = name; self.file = file; self.start = start
        self.sourceOffset = sourceOffset; self.length = length; self.gain = gain; self.isTake = isTake
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Clip"
        file = try c.decode(String.self, forKey: .file)
        start = try c.decode(Int64.self, forKey: .start)
        sourceOffset = try c.decodeIfPresent(Int64.self, forKey: .sourceOffset) ?? 0
        length = max(0, try c.decode(Int64.self, forKey: .length))
        gain = try c.decodeIfPresent(Float.self, forKey: .gain) ?? 1
        isTake = try c.decodeIfPresent(Bool.self, forKey: .isTake) ?? false
        fadeIn = try c.decodeIfPresent(Int64.self, forKey: .fadeIn) ?? 0
        fadeOut = try c.decodeIfPresent(Int64.self, forKey: .fadeOut) ?? 0
        original = try c.decodeIfPresent(String.self, forKey: .original)
        semitones = try c.decodeIfPresent(Double.self, forKey: .semitones) ?? 0
        isReversed = try c.decodeIfPresent(Bool.self, forKey: .isReversed) ?? false
        takes = try c.decodeIfPresent([Int64].self, forKey: .takes) ?? []
        take = try c.decodeIfPresent(Int.self, forKey: .take) ?? 0
        fitFades()
    }

    public var end: Int64 { start + length }

    /// The part of this clip inside `range`, still lined up with the same audio.
    func cropped(to range: Range<Int64>) -> Clip? {
        let s = max(start, range.lowerBound), e = min(end, range.upperBound)
        guard e > s else { return nil }
        var c = self
        c.start = s; c.length = e - s; c.sourceOffset += s - start
        // A freshly cut edge has no fade.
        if s != start { c.fadeIn = 0 }
        if e != end { c.fadeOut = 0 }
        c.fitFades()
        return c
    }

    /// What's left on each side once `range` is taken out.
    func cut(around range: Range<Int64>) -> [Clip] {
        guard start < range.upperBound, end > range.lowerBound else { return [self] }
        let left = cropped(to: start..<max(start, range.lowerBound))
        var right = cropped(to: min(end, range.upperBound)..<end)
        if left != nil { right?.id = UUID() }
        return [left, right].compactMap { $0 }
    }
}

public struct Track: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var color: Int
    /// Linear gain, 1 = unchanged.
    public var volume: Float
    /// -1 hard left, 0 center, 1 hard right.
    public var pan: Float
    public var isMuted: Bool
    public var isSoloed: Bool
    public var clips: [Clip]
    /// The picture you chose for it, or nil to go by its name.
    public var icon: String?
    /// In the order the sound goes through them.
    public var effects: [Effect] = []
    /// A file of this track's clips with its effects already on them, played in their place to save work.
    public var frozen: String?

    public init(id: UUID = UUID(), name: String, color: Int = 0, volume: Float = 1, pan: Float = 0,
                isMuted: Bool = false, isSoloed: Bool = false, clips: [Clip] = [], icon: String? = nil) {
        self.id = id; self.name = name; self.color = color; self.volume = volume; self.pan = pan
        self.isMuted = isMuted; self.isSoloed = isSoloed; self.clips = clips; self.icon = icon
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Track"
        color = try c.decodeIfPresent(Int.self, forKey: .color) ?? 0
        volume = try c.decodeIfPresent(Float.self, forKey: .volume) ?? 1
        pan = try c.decodeIfPresent(Float.self, forKey: .pan) ?? 0
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        isSoloed = try c.decodeIfPresent(Bool.self, forKey: .isSoloed) ?? false
        clips = (try c.decodeIfPresent([Clip].self, forKey: .clips) ?? []).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        icon = try c.decodeIfPresent(String.self, forKey: .icon)
        effects = try c.decodeIfPresent([Effect].self, forKey: .effects) ?? []
        frozen = try c.decodeIfPresent(String.self, forKey: .frozen)
    }

    /// Adds a clip, cutting away whatever it lands on. The audio files themselves are untouched.
    public mutating func punchIn(_ clip: Clip) {
        clips = clips.flatMap { $0.cut(around: clip.start..<clip.end) }
        clips.append(clip)
        clips.sort { $0.start < $1.start }
    }
}

public struct LoopRegion: Codable, Hashable, Sendable {
    public var isOn: Bool
    public var start: Int64
    public var end: Int64
    public init(isOn: Bool = false, start: Int64, end: Int64) { self.isOn = isOn; self.start = start; self.end = end }
}

public struct Project: Codable, Hashable, Sendable {
    public static let currentFormat = 1
    public static let maxTracks = 32
    public static let trackColors = 8
    public static let maxEffects = 8

    public var format: Int
    public var name: String
    public var created: Date
    public var modified: Date
    public var tempo: TempoMap
    public var tracks: [Track]
    public var loop: LoopRegion?
    public var masterVolume: Float
    public var metronome: Bool
    public var countIn: Bool
    /// Plays the whole song faster and higher, or slower and lower.
    public var semitones: Double = 0
    public var rate: Double { Varispeed.rate(semitones) }
    /// Effects on the whole song.
    public var masterEffects: [Effect] = []

    public init(name: String, tempo: TempoMap = TempoMap(), tracks: [Track] = [], now: Date = Date()) {
        format = Self.currentFormat
        self.name = name; created = now; modified = now
        self.tempo = tempo; self.tracks = tracks
        masterVolume = 1; metronome = true; countIn = true
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(Int.self, forKey: .format) ?? 1
        guard format <= Self.currentFormat else { throw ProjectError.madeByNewerVersion }
        name = try c.decode(String.self, forKey: .name)
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        modified = try c.decodeIfPresent(Date.self, forKey: .modified) ?? created
        tempo = try c.decodeIfPresent(TempoMap.self, forKey: .tempo) ?? TempoMap()
        tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        loop = try c.decodeIfPresent(LoopRegion.self, forKey: .loop)
        masterVolume = try c.decodeIfPresent(Float.self, forKey: .masterVolume) ?? 1
        metronome = try c.decodeIfPresent(Bool.self, forKey: .metronome) ?? true
        countIn = try c.decodeIfPresent(Bool.self, forKey: .countIn) ?? true
        semitones = Varispeed.clamp(try c.decodeIfPresent(Double.self, forKey: .semitones) ?? 0)
        masterEffects = try c.decodeIfPresent([Effect].self, forKey: .masterEffects) ?? []
    }

    public var end: Int64 { tracks.flatMap(\.clips).map(\.end).max() ?? 0 }
    public var canAddTrack: Bool { tracks.count < Self.maxTracks }

    public func trackIndex(_ id: UUID?) -> Int? { tracks.firstIndex { $0.id == id } }

    public func clip(_ id: UUID?) -> (track: Int, clip: Int)? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == id }) { return (t, c) }
        }
        return nil
    }

    @discardableResult
    public mutating func addTrack(name: String? = nil, at index: Int? = nil) -> UUID? {
        guard canAddTrack else { return nil }
        let used = Dictionary(grouping: tracks, by: \.color).mapValues(\.count)
        let color = (0..<Self.trackColors).min { (used[$0] ?? 0, $0) < (used[$1] ?? 0, $1) } ?? 0
        let track = Track(name: name ?? nextTrackName(), color: color)
        tracks.insert(track, at: min(max(index ?? tracks.count, 0), tracks.count))
        return track.id
    }

    private func nextTrackName() -> String {
        let names = Set(tracks.map(\.name))
        var n = 1
        while names.contains("Track \(n)") { n += 1 }
        return "Track \(n)"
    }

    /// Sets up a second performance of a clip: a new track beside it, with the pair panned apart.
    /// Returns where to record. Nothing changes if the clip is gone or the project is full.
    public mutating func prepareDouble(of clipID: UUID) -> DoubleTarget? {
        guard let at = clip(clipID), canAddTrack else { return nil }
        let clip = tracks[at.track].clips[at.clip]
        guard let id = addTrack(name: "\(tracks[at.track].name) double", at: at.track + 1) else { return nil }
        if abs(tracks[at.track].pan) < 0.2 { tracks[at.track].pan = -0.7 }
        tracks[at.track + 1].pan = -tracks[at.track].pan
        tracks[at.track + 1].volume = tracks[at.track].volume
        // Both halves of a double should sound alike.
        tracks[at.track + 1].effects = tracks[at.track].effects.map { $0.copy() }
        return DoubleTarget(track: id, start: clip.start, end: clip.end)
    }

    /// What actually plays once mute and solo are taken into account.
    public func isAudible(_ track: Track) -> Bool {
        if track.isMuted { return false }
        return track.isSoloed || !tracks.contains { $0.isSoloed && !$0.isMuted }
    }
}

public struct DoubleTarget: Equatable, Sendable {
    public var track: UUID
    public var start: Int64
    public var end: Int64
}

public enum ProjectError: LocalizedError {
    case madeByNewerVersion, unreadable

    public var errorDescription: String? {
        switch self {
        case .madeByNewerVersion: "This song was made with a newer version of the app. Update the app to open it."
        case .unreadable: "This song's project file is damaged and couldn't be opened."
        }
    }
}

public struct UndoStack: Sendable {
    private var past: [Project] = []
    private var future: [Project] = []
    private let limit = 100
    public init() {}

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    public mutating func record(_ before: Project) {
        past.append(before)
        if past.count > limit { past.removeFirst() }
        future = []
    }

    public mutating func undo(_ current: Project) -> Project? {
        guard let p = past.popLast() else { return nil }
        future.append(current)
        return p
    }

    public mutating func redo(_ current: Project) -> Project? {
        guard let p = future.popLast() else { return nil }
        past.append(current)
        return p
    }
}

/// Fader travel (0...1) to gain. Unity sits at about 71% of the way up, and the top is +6 dB.
public enum FaderLaw {
    public static func gain(_ position: Float) -> Float { let p = min(max(position, 0), 1); return 2 * p * p }
    public static func position(_ gain: Float) -> Float { min(1, (max(gain, 0) / 2).squareRoot()) }
    public static func label(_ gain: Float) -> String {
        guard gain > 0.001 else { return "-∞" }
        let db = 20 * log10(gain)
        return abs(db) < 0.05 ? "0.0" : String(format: "%+.1f", db)
    }
}
