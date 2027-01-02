import Foundation
import Synchronization

/// Puts what you're playing through a track's effects as you play it, adding no delay of its own.
public final class LiveEffects: @unchecked Sendable {
    private final class Plan: @unchecked Sendable {
        let id: Int, chain: Range<Int>, effects: EffectChains
        init(id: Int, chain: Range<Int>, effects: EffectChains) { self.id = id; self.chain = chain; self.effects = effects }
    }

    private let inbox = Mutex<Plan?>(nil)
    private let planInUse = Atomic<Int>(0)
    private let sharedLevel = Atomic<UInt32>(Float(1).bitPattern)
    private let played = Atomic<Int64>(0)
    private let startsOver = Atomic<Bool>(false)

    // Audio thread only
    private var plan: Plan?
    private var clock: Int64 = 0
    private var gain: Float?

    // Main thread only
    private var plans: [Plan] = []
    private var nextID = 1
    private var rack = EffectRack()
    private var loaded: (effects: [Effect], tempo: TempoMap)?

    public init() {}

    /// How loud you hear yourself. It comes after the effects, so it doesn't change their sound.
    public var level: Float {
        get { Float(bitPattern: sharedLevel.load(ordering: .relaxed)) }
        set { sharedLevel.store(newValue.bitPattern, ordering: .relaxed) }
    }

    /// Forgets the echoes of whatever was played before.
    public func startOver() { startsOver.store(true, ordering: .relaxed) }

    /// How much sound has gone through so far.
    public var framesPlayed: Int64 { played.load(ordering: .relaxed) }

    public func load(_ effects: [Effect], tempo: TempoMap) {
        if let loaded, loaded.effects == effects, loaded.tempo == tempo { return }
        loaded = (effects, tempo)
        var new = EffectRack(after: rack)
        let chain = new.add(effects, tempo)
        rack = new
        let plan = Plan(id: nextID, chain: chain, effects: EffectChains(new))
        nextID += 1
        // The audio thread must never be the one to free a plan, so hold on to the one it's using.
        plans.append(plan)
        let inUse = inbox.withLock { box in box = plan; return planInUse.load(ordering: .acquiring) }
        plans.removeAll { $0.id != inUse && $0.id != plan.id }
    }

    /// Audio thread. Changes the sound in place.
    public func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames n: Int) {
        _ = inbox.withLockIfAvailable { box in
            if let new = box { plan = new; box = nil; planInUse.store(new.id, ordering: .releasing) }
        }
        if startsOver.exchange(false, ordering: .relaxed) { plan.map { $0.effects.restart($0.chain) } }
        if let plan, !plan.chain.isEmpty { _ = plan.effects.run(plan.chain, left, right, n, clock: clock, position: clock) }
        let target = level
        var now = gain ?? target
        let step = (target - now) / Float(max(n, 1))
        for i in 0..<n { now += step; left[i] = Renderer.softLimit(left[i] * now); right[i] = Renderer.softLimit(right[i] * now) }
        gain = target
        clock += Int64(n)
        played.store(clock, ordering: .relaxed)
    }
}
