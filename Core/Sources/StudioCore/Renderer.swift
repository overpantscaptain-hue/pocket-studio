import Foundation
import Synchronization

/// Clicks for the metronome or a count-in, precomputed so the audio thread only looks them up.
public final class ClickTrack: @unchecked Sendable {
    struct Click { var frame: Int64; var accent: Int32 }
    let clicks: UnsafeMutableBufferPointer<Click>

    init(_ beats: [GridBeat]) {
        clicks = .allocate(capacity: beats.count)
        _ = clicks.initialize(from: beats.map { Click(frame: $0.frame, accent: Int32($0.accent.rawValue)) })
    }

    deinit { clicks.deallocate() }

    /// Index of the first click at or after `frame`.
    func first(from frame: Int64) -> Int {
        var low = 0, high = clicks.count
        while low < high {
            let mid = (low + high) / 2
            if clicks[mid].frame < frame { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

/// An unchanging snapshot of everything that can be heard. The app builds a new one after each edit
/// and the audio thread switches to it between buffers, so neither side ever waits for the other.
final class RenderPlan: @unchecked Sendable {
    struct TrackItem { var slot: Int; var left: Float; var right: Float; var clips: Range<Int> }
    struct ClipItem {
        var samples: UnsafePointer<Float>
        var channels: Int
        var offset: Int64
        var start: Int64
        var end: Int64
        var gain: Float
        /// Zero where the clip carries straight on from its neighbor.
        var fadeIn: Int64
        var fadeOut: Int64
    }

    let id: Int
    let tracks: UnsafeMutableBufferPointer<TrackItem>
    let clips: UnsafeMutableBufferPointer<ClipItem>
    let clicks: ClickTrack?
    let loop: Range<Int64>?
    let master: Float
    private let sources: [AudioSource]

    init(id: Int, tracks: [TrackItem], clips: [ClipItem], clicks: ClickTrack?, loop: Range<Int64>?,
         master: Float, sources: [AudioSource]) {
        self.id = id
        self.tracks = .allocate(capacity: tracks.count); _ = self.tracks.initialize(from: tracks)
        self.clips = .allocate(capacity: clips.count); _ = self.clips.initialize(from: clips)
        self.clicks = clicks; self.loop = loop; self.master = master; self.sources = sources
    }

    deinit { tracks.deallocate(); clips.deallocate() }
}

/// Where the song was at a known moment, used to line recordings up with what was heard.
public struct ClockAnchor: Equatable, Sendable {
    public var hostSeconds: Double
    public var frame: Int64
    public init(hostSeconds: Double, frame: Int64) { self.hostSeconds = hostSeconds; self.frame = frame }
}

public struct StereoLevel: Equatable, Sendable {
    public var left: Float
    public var right: Float
    public static let zero = StereoLevel(left: 0, right: 0)
    public init(left: Float, right: Float) { self.left = left; self.right = right }
}

/// Mixes the song. The same code feeds the headphones and the exported file, so they always match.
///
/// `render` is called from the audio thread and must never allocate, block, or touch the project.
/// Every other method belongs to the main thread.
public final class Renderer: @unchecked Sendable {
    private enum Command { case play(from: Int64, countIn: ClickTrack?, countInLength: Int64), stop(at: Int64) }
    private struct Inbox { var plan: RenderPlan?; var command: Command? }
    private struct Slot { var left: Float = 0; var right: Float = 0; var isFresh = true }
    private struct Voice { var phase: Double = 0; var step: Double = 0; var level: Float = 0 }

    private static let fadeOut = 128
    private static let fadeIn: Int64 = 32
    private static let maxBlock = 4096

    // Shared between threads
    private let inbox = Mutex(Inbox())
    private let planInUse = Atomic<Int>(0)
    private let sharedPosition = Atomic<Int64>(0)
    private let sharedPlaying = Atomic<Bool>(false)
    private let anchorSequence = Atomic<UInt64>(0)
    private let anchorHost = Atomic<UInt64>(0)
    private let anchorFrame = Atomic<Int64>(0)
    private let meters: UnsafeMutablePointer<Atomic<UInt32>>
    private static let meterCount = (Project.maxTracks + 1) * 2

    // Audio thread only
    private var plan: RenderPlan?
    private var slots: UnsafeMutablePointer<Slot>
    private var busL: UnsafeMutablePointer<Float>
    private var busR: UnsafeMutablePointer<Float>
    private var playing = false
    private var position: Int64 = 0
    private var sinceJump: Int64 = 0
    private var countIn: ClickTrack?
    private var songStart: Int64 = 0
    private var voice = Voice()
    private var masterGain: Float = 1

    // Main thread only
    private var nextPlanID = 1
    private var livePlans: [RenderPlan] = []
    private var liveCountIns: [ClickTrack] = []
    private var slotOfTrack: [UUID: Int] = [:]
    private var clickCache: (tempo: TempoMap, length: Int64, track: ClickTrack)?

    public init() {
        slots = .allocate(capacity: Project.maxTracks)
        slots.initialize(repeating: Slot(), count: Project.maxTracks)
        busL = .allocate(capacity: Self.maxBlock); busL.initialize(repeating: 0, count: Self.maxBlock)
        busR = .allocate(capacity: Self.maxBlock); busR.initialize(repeating: 0, count: Self.maxBlock)
        meters = .allocate(capacity: Self.meterCount)
        for i in 0..<Self.meterCount { (meters + i).initialize(to: Atomic<UInt32>(0)) }
    }

    deinit {
        slots.deallocate(); busL.deallocate(); busR.deallocate()
        meters.deinitialize(count: Self.meterCount); meters.deallocate()
    }

    // MARK: Main thread

    public var isPlaying: Bool { sharedPlaying.load(ordering: .acquiring) }
    /// During a count-in this waits at the point where the song will start.
    public var currentFrame: Int64 { sharedPosition.load(ordering: .acquiring) }

    public var clockAnchor: ClockAnchor? {
        for _ in 0..<100 {
            let before = anchorSequence.load(ordering: .sequentiallyConsistent)
            let host = anchorHost.load(ordering: .sequentiallyConsistent)
            let frame = anchorFrame.load(ordering: .sequentiallyConsistent)
            let after = anchorSequence.load(ordering: .sequentiallyConsistent)
            if before == after, before % 2 == 0 {
                return before == 0 ? nil : ClockAnchor(hostSeconds: Double(bitPattern: host), frame: frame)
            }
        }
        return nil
    }

    var heldPlans: Int { livePlans.count }

    /// Loads a project for playback. Clips whose audio is missing from `sources` are skipped.
    public func load(_ project: Project, sources: [String: AudioSource], metronome: Bool, useLoop: Bool = true) {
        let ids = Set(project.tracks.map(\.id))
        slotOfTrack = slotOfTrack.filter { ids.contains($0.key) }
        var free = Set(0..<Project.maxTracks).subtracting(slotOfTrack.values)
        var tracks: [RenderPlan.TrackItem] = [], clips: [RenderPlan.ClipItem] = [], kept: [AudioSource] = []
        for track in project.tracks.prefix(Project.maxTracks) {
            let slot: Int
            if let s = slotOfTrack[track.id] { slot = s } else {
                guard let s = free.min() else { continue }
                free.remove(s); slotOfTrack[track.id] = s; slot = s
            }
            let first = clips.count
            var isStereo = false
            for (i, clip) in track.clips.enumerated() {
                guard let source = sources[clip.file] else { continue }
                let end = min(clip.end, clip.start + source.frameCount - clip.sourceOffset)
                guard end > clip.start else { continue }
                isStereo = isStereo || source.channels == 2
                kept.append(source)
                // A 2 ms ramp at each edge stops cuts from clicking, except inside a split, where there's nothing to hide.
                let fades = track.fades(at: i)
                let joinsPrevious = i > 0 && track.clips[i - 1].continues(into: clip)
                let joinsNext = i + 1 < track.clips.count && clip.continues(into: track.clips[i + 1])
                clips.append(.init(samples: source.samples, channels: source.channels, offset: clip.sourceOffset,
                                   start: clip.start, end: end, gain: clip.gain,
                                   fadeIn: joinsPrevious ? 0 : max(fades.fadeIn, 96), fadeOut: joinsNext ? 0 : max(fades.fadeOut, 96)))
            }
            let gain = project.isAudible(track) ? track.volume : 0
            let pan = Self.panGains(track.pan, stereo: isStereo)
            tracks.append(.init(slot: slot, left: gain * pan.left, right: gain * pan.right, clips: first..<clips.count))
        }
        var loop: Range<Int64>?
        if useLoop, let l = project.loop, l.isOn, l.end - l.start >= 2400 { loop = l.start..<l.end }
        let new = RenderPlan(id: nextPlanID, tracks: tracks, clips: clips,
                             clicks: metronome ? clickTrack(project) : nil,
                             loop: loop, master: project.masterVolume, sources: kept)
        nextPlanID += 1
        // The audio thread must never be the one to free a plan, so hold on to the one it is using.
        // It only switches while holding the inbox, which makes this reading exact.
        livePlans.append(new)
        let inUse = inbox.withLock { box in
            box.plan = new
            return planInUse.load(ordering: .acquiring)
        }
        livePlans.removeAll { $0.id != inUse && $0.id != new.id }
    }

    private func clickTrack(_ project: Project) -> ClickTrack {
        let needed = project.end + frames(seconds: 600)
        if let c = clickCache, c.tempo == project.tempo, c.length >= needed { return c.track }
        let length = needed + frames(seconds: 1200)
        let track = ClickTrack(project.tempo.beats(in: 0..<length))
        clickCache = (project.tempo, length, track)
        return track
    }

    public func play(from frame: Int64, countIn: (length: Int64, beats: [GridBeat])? = nil) {
        let clicks = countIn.map { ClickTrack($0.beats) }
        if let clicks {
            liveCountIns.append(clicks)
            if liveCountIns.count > 8 { liveCountIns.removeFirst() }
        }
        inbox.withLock { $0.command = .play(from: max(0, frame), countIn: clicks, countInLength: countIn?.length ?? 0) }
    }

    /// Stops and parks the playhead at `frame`.
    public func stop(at frame: Int64) {
        inbox.withLock { $0.command = .stop(at: max(0, frame)) }
    }

    /// Peak level since the last call.
    public func takeLevel(track: UUID) -> StereoLevel { slotOfTrack[track].map { takeMeter($0) } ?? .zero }
    public func takeMasterLevel() -> StereoLevel { takeMeter(Project.maxTracks) }

    private func takeMeter(_ i: Int) -> StereoLevel {
        StereoLevel(left: Float(bitPattern: meters[i * 2].exchange(0, ordering: .relaxed)),
                    right: Float(bitPattern: meters[i * 2 + 1].exchange(0, ordering: .relaxed)))
    }

    /// Centered sounds play at full level; panning keeps the overall loudness steady.
    static func panGains(_ pan: Float, stereo: Bool) -> StereoLevel {
        if pan == 0 { return StereoLevel(left: 1, right: 1) }
        let angle = (min(max(pan, -1), 1) + 1) * .pi / 4
        let l = cos(angle) * Float(2).squareRoot(), r = sin(angle) * Float(2).squareRoot()
        // A stereo file already has both sides, so panning only turns the far side down.
        return stereo ? StereoLevel(left: min(1, l), right: min(1, r)) : StereoLevel(left: l, right: r)
    }

    // MARK: Audio thread

    /// `hostSeconds` is when the first frame of this buffer reaches the audio hardware.
    public func render(frames: Int, hostSeconds: Double,
                       left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        left.update(repeating: 0, count: frames)
        right.update(repeating: 0, count: frames)

        var command: Command?
        // If the main thread is mid-update, carry on and pick the change up next time.
        _ = inbox.withLockIfAvailable { box in
            if let new = box.plan { plan = new; box.plan = nil; planInUse.store(new.id, ordering: .releasing) }
            command = box.command
            box.command = nil
        }

        var done = 0
        if let command {
            if playing {
                done = min(frames, Self.fadeOut)
                renderSong(offset: 0, frames: done, left: left, right: right)
                for i in 0..<done {
                    let g = 1 - Float(i + 1) / Float(done)
                    left[i] *= g; right[i] *= g
                }
            }
            voice.level = 0
            sinceJump = 0
            switch command {
            case .play(let from, let clicks, let length):
                playing = true
                songStart = from
                position = from - length
                countIn = clicks
            case .stop(let at):
                playing = false
                position = at
                songStart = at
                countIn = nil
            }
            sharedPlaying.store(playing, ordering: .releasing)
        }

        if playing {
            publishAnchor(ClockAnchor(hostSeconds: hostSeconds + Double(done) / studioSampleRate, frame: position))
            renderSong(offset: done, frames: frames - done, left: left, right: right)
        }
        sharedPosition.store(max(position, songStart), ordering: .releasing)

        finish(frames: frames, left: left, right: right)
    }

    private func publishAnchor(_ anchor: ClockAnchor) {
        anchorSequence.add(1, ordering: .sequentiallyConsistent)
        anchorHost.store(anchor.hostSeconds.bitPattern, ordering: .sequentiallyConsistent)
        anchorFrame.store(anchor.frame, ordering: .sequentiallyConsistent)
        anchorSequence.add(1, ordering: .sequentiallyConsistent)
    }

    /// Plays forward, splitting the work wherever a count-in ends or the loop wraps.
    private func renderSong(offset: Int, frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        var at = offset
        let end = offset + frames
        while at < end {
            var n = min(end - at, Self.maxBlock)
            if position < songStart {
                n = min(n, Int(min(songStart - position, Int64(n))))
                if let countIn { renderClicks(countIn, from: position - songStart, frames: n, left: left + at, right: right + at) }
                position += Int64(n); at += n
                continue
            }
            let loop = plan?.loop
            if let loop, position < loop.upperBound { n = Int(min(Int64(n), loop.upperBound - position)) }
            mix(frames: n, loopEnd: loop.flatMap { position < $0.upperBound ? $0.upperBound : nil }, left: left + at, right: right + at)
            if let clicks = plan?.clicks { renderClicks(clicks, from: position, frames: n, left: left + at, right: right + at) }
            position += Int64(n); at += n; sinceJump += Int64(n)
            if let loop, position == loop.upperBound {
                position = loop.lowerBound
                songStart = min(songStart, position)
                sinceJump = 0
            }
        }
    }

    private func mix(frames n: Int, loopEnd: Int64?, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        guard let plan else { return }
        let from = position, to = position + Int64(n)
        for track in plan.tracks {
            let slot = slots + track.slot
            if slot.pointee.isFresh || sinceJump == 0 {
                slot.pointee = Slot(left: track.left, right: track.right, isFresh: false)
            }
            busL.update(repeating: 0, count: n)
            busR.update(repeating: 0, count: n)
            var any = false
            for c in track.clips {
                let clip = plan.clips[c]
                let s = max(from, clip.start), e = min(to, clip.end)
                guard e > s else { continue }
                any = true
                for f in s..<e {
                    var g = clip.gain
                    let after = f - clip.start + 1, before = clip.end - f
                    if after < clip.fadeIn { g *= fadeGain(Float(after) / Float(clip.fadeIn)) }
                    if before < clip.fadeOut { g *= fadeGain(Float(before) / Float(clip.fadeOut)) }
                    let i = Int(f - from), at = Int(f - clip.start + clip.offset)
                    if clip.channels == 2 {
                        busL[i] += clip.samples[at * 2] * g
                        busR[i] += clip.samples[at * 2 + 1] * g
                    } else {
                        let v = clip.samples[at] * g
                        busL[i] += v; busR[i] += v
                    }
                }
            }
            // Gains glide across the buffer so moving a fader doesn't crackle.
            let stepL = (track.left - slot.pointee.left) / Float(n), stepR = (track.right - slot.pointee.right) / Float(n)
            if any {
                var gl = slot.pointee.left, gr = slot.pointee.right, peakL: Float = 0, peakR: Float = 0
                for i in 0..<n {
                    gl += stepL; gr += stepR
                    let l = busL[i] * gl, r = busR[i] * gr
                    peakL = max(peakL, abs(l)); peakR = max(peakR, abs(r))
                    left[i] += l; right[i] += r
                }
                raiseMeter(track.slot, peakL, peakR)
            }
            slot.pointee.left = track.left; slot.pointee.right = track.right
        }
        if sinceJump < Self.fadeIn {
            for i in 0..<min(n, Int(Self.fadeIn - sinceJump)) {
                let g = Float(sinceJump + Int64(i) + 1) / Float(Self.fadeIn)
                left[i] *= g; right[i] *= g
            }
        }
        if let loopEnd, loopEnd - to < 96 {
            for i in 0..<n {
                let g = min(1, Float(loopEnd - from - Int64(i)) / 96)
                left[i] *= g; right[i] *= g
            }
        }
    }

    private func renderClicks(_ track: ClickTrack, from: Int64, frames n: Int,
                              left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        var next = track.first(from: from)
        for i in 0..<n {
            if next < track.clicks.count, track.clicks[next].frame == from + Int64(i) {
                let accent = track.clicks[next].accent
                voice = Voice(phase: 0, step: 2 * .pi * (accent == 2 ? 1760 : accent == 1 ? 1320 : 990) / studioSampleRate,
                              level: accent == 2 ? 0.5 : 0.35)
                next += 1
            }
            if voice.level > 0.0005 {
                let v = Float(sin(voice.phase)) * voice.level
                voice.phase += voice.step
                voice.level *= 0.9975
                left[i] += v; right[i] += v
            }
        }
    }

    private func finish(frames n: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        let target = plan?.master ?? 1
        let step = (target - masterGain) / Float(max(n, 1))
        var peakL: Float = 0, peakR: Float = 0
        for i in 0..<n {
            masterGain += step
            let l = left[i] * masterGain, r = right[i] * masterGain
            peakL = max(peakL, abs(l)); peakR = max(peakR, abs(r))
            left[i] = Self.softLimit(l); right[i] = Self.softLimit(r)
        }
        masterGain = target
        raiseMeter(Project.maxTracks, peakL, peakR)
    }

    /// Untouched up to -2 dB, then rounds off smoothly and never passes full scale.
    @inline(__always) static func softLimit(_ x: Float) -> Float {
        let knee: Float = 0.8
        let a = abs(x)
        guard a > knee else { return x }
        let over = (a - knee) / (1 - knee)
        let y = knee + (1 - knee) * (over / (1 + over))
        return x < 0 ? -y : y
    }

    private func raiseMeter(_ i: Int, _ l: Float, _ r: Float) {
        // All positive floats, so their bit patterns sort the same way the values do.
        meters[i * 2].max(l.bitPattern, ordering: .relaxed)
        meters[i * 2 + 1].max(r.bitPattern, ordering: .relaxed)
    }
}
