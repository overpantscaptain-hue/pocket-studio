import Foundation

/// One knob or switch on an effect.
public struct EffectParameter: Identifiable, Sendable {
    public enum Unit: Sendable { case percent, decibels, hertz, seconds, ratio, bits, number, choice([String]) }

    public var key: String
    public var title: String
    public var range: ClosedRange<Float>
    public var normal: Float
    public var unit: Unit
    /// Equal turns multiply instead of add, which suits pitches and times.
    public var isLog: Bool
    public var id: String { key }

    public var choices: [String]? { if case .choice(let names) = unit { names } else { nil } }
    public var isStepped: Bool { if case .number = unit { true } else { choices != nil } }

    public func clamp(_ value: Float) -> Float {
        let v = value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : normal
        return isStepped ? v.rounded() : v
    }

    /// Where the knob points, from 0 to 1.
    public func position(of value: Float) -> Double {
        let low = Double(range.lowerBound), high = Double(range.upperBound), v = Double(clamp(value))
        return isLog ? log(v / low) / log(high / low) : (v - low) / (high - low)
    }

    public func value(at position: Double) -> Float {
        let low = Double(range.lowerBound), high = Double(range.upperBound), p = min(max(position, 0), 1)
        return clamp(Float(isLog ? low * pow(high / low, p) : low + (high - low) * p))
    }

    public func label(_ value: Float) -> String {
        func number(_ v: Float, _ digits: Int) -> String { String(format: "%.\(digits)f", v) }
        switch unit {
        case .percent: return "\(Int((value * 100).rounded()))%"
        case .decibels: return abs(value) < 0.05 ? "0 dB" : "\(value > 0 ? "+" : "")\(number(value, 1)) dB"
        case .hertz:
            if value >= 1000 { return "\(number(value / 1000, value >= 9950 ? 0 : 1)) kHz" }
            return "\(value < 10 ? number(value, value < 1 ? 2 : 1) : number(value, 0)) Hz"
        case .seconds: return value >= 1 ? "\(number(value, value >= 9.95 ? 0 : 1)) s" : "\(number(value * 1000, value < 0.01 ? 1 : 0)) ms"
        case .ratio: return "\(number(value, value >= 9.95 ? 0 : 1)):1"
        case .bits: return number(value, 1)
        case .number: return number(value, 0)
        case .choice(let names): return names[min(max(Int(value), 0), names.count - 1)]
        }
    }

    static func percent(_ key: String, _ title: String, _ normal: Float, upTo top: Float = 1) -> Self {
        .init(key: key, title: title, range: 0...top, normal: normal, unit: .percent, isLog: false)
    }
    static func decibels(_ key: String, _ title: String, _ range: ClosedRange<Float>, _ normal: Float = 0) -> Self {
        .init(key: key, title: title, range: range, normal: normal, unit: .decibels, isLog: false)
    }
    static func hertz(_ key: String, _ title: String, _ range: ClosedRange<Float>, _ normal: Float) -> Self {
        .init(key: key, title: title, range: range, normal: normal, unit: .hertz, isLog: true)
    }
    static func seconds(_ key: String, _ title: String, _ range: ClosedRange<Float>, _ normal: Float) -> Self {
        .init(key: key, title: title, range: range, normal: normal, unit: .seconds, isLog: true)
    }
    static func choice(_ key: String, _ title: String, _ names: [String], _ normal: Int = 0) -> Self {
        .init(key: key, title: title, range: 0...Float(names.count - 1), normal: Float(normal), unit: .choice(names), isLog: false)
    }
}

public enum EffectKind: String, Codable, CaseIterable, Sendable {
    case eq, compressor, fuzz, amp, chorus, echo, reverb, tape, disc, crusher

    public var title: String {
        switch self {
        case .eq: "EQ"
        case .compressor: "Compressor"
        case .fuzz: "Fuzz"
        case .amp: "Guitar amp"
        case .chorus: "Chorus"
        case .echo: "Tape echo"
        case .reverb: "Reverb"
        case .tape: "Tape"
        case .disc: "Disc rot"
        case .crusher: "Bitcrusher"
        }
    }

    /// The order matters: the engine reads them by place. Songs store them by key, so new ones can be added.
    public var parameters: [EffectParameter] { Self.table[self]! }

    private static let table: [EffectKind: [EffectParameter]] = [
        .eq: [.hertz("lowCut", "Low cut", 20...1000, 20), .decibels("low", "Low", -18...18), .decibels("mid", "Mid", -18...18),
              .hertz("midFreq", "Mid pitch", 200...6000, 900), .decibels("high", "High", -18...18), .hertz("highCut", "High cut", 1000...20000, 20000)],
        .compressor: [.decibels("threshold", "Threshold", -50...0, -20),
                      .init(key: "ratio", title: "Ratio", range: 1...20, normal: 4, unit: .ratio, isLog: true),
                      .seconds("attack", "Attack", 0.0005...0.1, 0.01), .seconds("release", "Release", 0.02...1, 0.15),
                      .decibels("gain", "Gain", 0...24, 4), .percent("mix", "Mix", 1)],
        .fuzz: [.percent("fuzz", "Fuzz", 0.6), .percent("starve", "Starve", 0), .percent("tone", "Tone", 0.5),
                .decibels("level", "Level", -24...12), .percent("mix", "Mix", 1)],
        .amp: [.percent("gain", "Gain", 0.35), .percent("bass", "Bass", 0.5), .percent("middle", "Middle", 0.5), .percent("treble", "Treble", 0.5),
               .choice("speaker", "Speaker", ["Combo", "Stack", "Radio", "None"]), .decibels("level", "Level", -24...12)],
        .chorus: [.hertz("rate", "Rate", 0.05...8, 0.6), .percent("depth", "Depth", 0.5), .percent("width", "Width", 1), .percent("mix", "Mix", 0.5)],
        .echo: [.choice("sync", "Sync", Echo.syncs.map(\.name), 4), .seconds("time", "Time", 0.02...2, 0.35), .percent("repeats", "Repeats", 0.4, upTo: 1.1),
                .percent("age", "Age", 0.4), .percent("wobble", "Wobble", 0.2), .percent("mix", "Mix", 0.25)],
        .reverb: [.choice("type", "Type", ["Room", "Hall", "Huge", "Reverse"], 1), .seconds("decay", "Decay", 0.2...20, 2.2),
                  .seconds("delay", "Pre-delay", 0.001...0.25, 0.01), .percent("tone", "Tone", 0.5), .percent("mix", "Mix", 0.25)],
        .tape: [.percent("drive", "Drive", 0.35), .percent("wow", "Wow", 0.3), .percent("flutter", "Flutter", 0.2), .percent("age", "Age", 0.35), .percent("hiss", "Hiss", 0.15)],
        .disc: [.percent("ruin", "Ruin", 0.4), .percent("skips", "Skips", 0.5), .percent("dropouts", "Dropouts", 0.5), .percent("crackle", "Crackle", 0.5),
                .percent("grit", "Grit", 0.5), .init(key: "pattern", title: "Pattern", range: 1...32, normal: 1, unit: .number, isLog: false)],
        .crusher: [.init(key: "bits", title: "Bits", range: 1...16, normal: 8, unit: .bits, isLog: false), .hertz("rate", "Sample rate", 400...48000, 11000),
                   .percent("jitter", "Jitter", 0), .hertz("tone", "Tone", 500...20000, 20000), .percent("mix", "Mix", 1)],
    ]
}

/// An effect on a track or on the whole song, with its settings.
public struct Effect: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var kind: EffectKind
    public var isOn: Bool
    private var values: [String: Float]

    public init(_ kind: EffectKind, _ values: [String: Float] = [:], isOn: Bool = true) {
        id = UUID(); self.kind = kind; self.isOn = isOn; self.values = [:]
        for (key, value) in values { self[key] = value }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(EffectKind.self, forKey: .kind)
        isOn = try c.decodeIfPresent(Bool.self, forKey: .isOn) ?? true
        values = try c.decodeIfPresent([String: Float].self, forKey: .values) ?? [:]
    }

    /// A setting by name. Ones never touched, or added in a later version, read as their normal value.
    public subscript(key: String) -> Float {
        get {
            guard let p = kind.parameters.first(where: { $0.key == key }) else { return 0 }
            return p.clamp(values[key] ?? p.normal)
        }
        set {
            guard let p = kind.parameters.first(where: { $0.key == key }) else { return }
            values[key] = p.clamp(newValue)
        }
    }

    /// The same effect for use somewhere else.
    public func copy() -> Effect { var e = self; e.id = UUID(); return e }

    /// A tape echo follows the song's tempo unless it's told not to.
    public var usesOwnTime: Bool { kind != .echo || self["sync"] == 0 }

    /// Settings in the order the engine reads them, with times worked out from the tempo.
    func resolved(_ tempo: TempoMap) -> [Float] {
        var all = kind.parameters.map { self[$0.key] }
        if kind == .echo, let quarters = Echo.syncs[Int(all[0])].quarters {
            all[1] = Float(min(max(seconds(frames: Int64(tempo.framesPerQuarter * quarters)), 0.02), Echo.longest))
        }
        return all
    }

    /// Makes a sound of its own, even while nothing is playing into it.
    var isNoisy: Bool {
        guard isOn else { return false }
        return switch kind {
        case .tape: self["hiss"] > 0
        case .disc: self["ruin"] > 0 && self["crackle"] > 0
        default: false
        }
    }

    /// Roughly how many seconds it rings on after the sound going in stops.
    func tail(_ tempo: TempoMap) -> Double {
        guard isOn else { return 0 }
        switch kind {
        case .reverb: return self["mix"] > 0 ? Double(self["decay"]) + (self["type"] == 3 ? 3 : 0.3) : 0
        case .echo:
            guard self["mix"] > 0 else { return 0 }
            let each = Double(resolved(tempo)[1]), repeats = Double(self["repeats"])
            // Until the repeats are 60 dB down.
            return repeats >= 0.97 ? 12 : each * (1 + 3 / -log10(max(repeats, 0.001)))
        default: return 0
        }
    }
}

/// A ready-made chain of effects.
public struct EffectPreset: Identifiable, Sendable {
    public var name: String
    public var effects: [Effect]
    public var id: String { name }

    public static let all: [EffectPreset] = [
        .init(name: "Bedroom tape", effects: [
            Effect(.eq, ["lowCut": 90, "high": -2]), Effect(.compressor, ["threshold": -24, "ratio": 3, "gain": 3]),
            Effect(.tape, ["drive": 0.5, "wow": 0.45, "flutter": 0.25, "age": 0.5, "hiss": 0.25]),
            Effect(.reverb, ["type": 0, "decay": 0.6, "tone": 0.35, "mix": 0.16])]),
        .init(name: "Rotten disc", effects: [
            Effect(.chorus, ["rate": 0.35, "depth": 0.45, "mix": 0.4]), Effect(.reverb, ["type": 1, "decay": 2.8, "tone": 0.4, "mix": 0.28]),
            Effect(.crusher, ["bits": 11, "rate": 19000, "tone": 9000, "mix": 0.7]),
            Effect(.disc, ["ruin": 0.5, "skips": 0.45, "dropouts": 0.55, "crackle": 0.5, "grit": 0.5])]),
        .init(name: "Cold electronics", effects: [
            Effect(.eq, ["lowCut": 140, "mid": -3, "midFreq": 500, "high": 3]), Effect(.crusher, ["bits": 10, "rate": 16000, "mix": 0.45]),
            Effect(.echo, ["sync": 4, "repeats": 0.5, "age": 0.3, "wobble": 0.1, "mix": 0.24]),
            Effect(.reverb, ["type": 2, "decay": 5, "delay": 0.03, "tone": 0.7, "mix": 0.24])]),
        .init(name: "Close vocal", effects: [
            Effect(.eq, ["lowCut": 110, "mid": -2, "midFreq": 400, "high": 3]), Effect(.compressor, ["threshold": -28, "ratio": 4, "attack": 0.004, "release": 0.12, "gain": 6]),
            Effect(.reverb, ["type": 0, "decay": 0.5, "mix": 0.1])]),
        .init(name: "Wall of fuzz", effects: [
            Effect(.fuzz, ["fuzz": 0.8, "tone": 0.45, "level": -3]), Effect(.chorus, ["rate": 0.4, "depth": 0.4, "mix": 0.35]),
            Effect(.reverb, ["type": 2, "decay": 6, "tone": 0.4, "mix": 0.4])]),
        .init(name: "Backwards haze", effects: [
            Effect(.chorus, ["rate": 0.3, "depth": 0.5, "mix": 0.4]), Effect(.reverb, ["type": 3, "decay": 2.5, "tone": 0.5, "mix": 0.55])]),
        .init(name: "Small amp", effects: [
            Effect(.compressor, ["threshold": -22, "ratio": 3, "gain": 2]), Effect(.amp, ["gain": 0.3, "bass": 0.45, "middle": 0.6, "treble": 0.55, "level": -3]),
            Effect(.reverb, ["type": 0, "decay": 0.9, "mix": 0.15])]),
        .init(name: "Runaway echo", effects: [
            Effect(.echo, ["sync": 3, "repeats": 0.85, "age": 0.6, "wobble": 0.5, "mix": 0.4])]),
    ]

    /// Fresh copies, ready to put on a track.
    public func make() -> [Effect] { effects.map { $0.copy() } }
}

extension Project {
    /// The song's effects: those on one track, or on everything when `track` is nil.
    public subscript(effectsOn track: UUID?) -> [Effect] {
        get { track == nil ? masterEffects : trackIndex(track).map { tracks[$0].effects } ?? [] }
        set {
            let new = Array(newValue.prefix(Self.maxEffects))
            if track == nil { masterEffects = new } else if let t = trackIndex(track) { tracks[t].effects = new }
        }
    }

    /// Every audio file the song plays from.
    public var files: Set<String> { Set(tracks.flatMap { $0.clips.map(\.file) + [$0.frozen].compactMap { $0 } }) }

    /// Unfreezes tracks whose clips or effects have changed, since what was frozen no longer matches.
    public mutating func thaw(since old: Project) {
        for t in tracks.indices where tracks[t].frozen != nil {
            guard let before = old.trackIndex(tracks[t].id).map({ old.tracks[$0] }), before.frozen == tracks[t].frozen else { continue }
            let followsTempo = tempo != old.tempo && tracks[t].effects.contains { !$0.usesOwnTime }
            if before.clips != tracks[t].clips || before.effects != tracks[t].effects || followsTempo { tracks[t].frozen = nil }
        }
    }

    /// How long the effects ring on after the last clip, in frames of the song.
    public var tail: Int64 {
        let longest = tracks.filter { isAudible($0) && !$0.clips.isEmpty }.map { $0.effects.reduce(0) { $0 + $1.tail(tempo) } }.max() ?? 0
        return frames(seconds: min(longest + masterEffects.reduce(0) { $0 + $1.tail(tempo) }, 20))
    }
}
