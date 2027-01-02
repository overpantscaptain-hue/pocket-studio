import Foundation

struct EffectItem {
    var processor: Unmanaged<Processor>
    /// Where its settings start among all the settings.
    var values: Int
    var isOn: Bool
}

/// Gathers the working parts of some effects, ready for the audio thread. Effects keep their parts
/// from one rack to the next, so turning a knob doesn't cut off a reverb.
struct EffectRack {
    private(set) var items: [EffectItem] = []
    private(set) var values: [Float] = []
    private var parts: [UUID: (variant: Int, processor: Processor)] = [:]
    private let old: [UUID: (variant: Int, processor: Processor)]

    init(after last: EffectRack? = nil) { old = last?.parts ?? [:] }

    /// Must be kept for as long as the audio thread uses the items.
    var processors: [Processor] { parts.values.map(\.processor) }

    mutating func add(_ chain: [Effect], _ tempo: TempoMap) -> Range<Int> {
        let first = items.count
        for effect in chain where parts[effect.id] == nil {
            let variant = Processor.variant(effect)
            let processor: Processor
            if let kept = old[effect.id], kept.variant == variant { processor = kept.processor } else { processor = Processor.make(effect) }
            parts[effect.id] = (variant, processor)
            items.append(EffectItem(processor: .passUnretained(processor), values: values.count, isOn: effect.isOn))
            values += effect.resolved(tempo)
        }
        return first..<items.count
    }
}

/// A finished rack that the audio thread can read without waiting for anything.
final class EffectChains {
    let items: UnsafeMutableBufferPointer<EffectItem>
    private let values: UnsafeMutableBufferPointer<Float>
    private let processors: [Processor]

    init(_ rack: EffectRack) {
        items = .allocate(capacity: rack.items.count); _ = items.initialize(from: rack.items)
        values = .allocate(capacity: rack.values.count); _ = values.initialize(from: rack.values)
        processors = rack.processors
    }
    deinit { items.deallocate(); values.deallocate() }

    /// Puts the sound through a chain and returns how loud it came out.
    func run(_ chain: Range<Int>, _ left: Samples, _ right: Samples, _ n: Int, clock: Int64, position: Int64) -> Float {
        guard let values = values.baseAddress, n > 0 else { return 0 }
        for i in chain {
            let item = items[i]
            item.processor._withUnsafeGuaranteedRef {
                $0.run(values + item.values, isOn: item.isOn, left, right, n, clock: clock, position: position)
            }
        }
        var peak: Float = 0
        for i in 0..<n { peak = max(peak, abs(left[i]), abs(right[i])) }
        // Should never happen, but one bad number would otherwise echo around forever.
        if !(peak < 1000) || !left[n - 1].isFinite || !right[n - 1].isFinite {
            left.update(repeating: 0, count: n); right.update(repeating: 0, count: n)
            restart(chain)
            return 0
        }
        return peak
    }

    func restart(_ chain: Range<Int>) {
        for i in chain { let item = items[i]; item.processor._withUnsafeGuaranteedRef { $0.restart(isOn: item.isOn) } }
    }
}
