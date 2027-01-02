import Foundation

/// What clips and the playhead line up with when you drag them.
public enum Snap: String, CaseIterable, Sendable {
    case bar, beat, half, quarter, off
}

extension TempoMap {
    /// The nearest grid line, or the same place when snapping is off.
    public func snapped(_ frame: Int64, to snap: Snap) -> Int64 {
        guard snap != .off, frame > 0 else { return max(0, frame) }
        if snap == .beat { return nearestBeat(to: frame) }
        let here = barBeat(at: frame)
        let low: Int64, high: Int64, parts: Int64
        if snap == .bar {
            low = self.frame(bar: here.bar); high = self.frame(bar: here.bar + 1); parts = 1
        } else {
            low = self.frame(bar: here.bar, beat: here.beat)
            high = here.beat + 1 >= signature(atBar: here.bar).beats ? self.frame(bar: here.bar + 1) : self.frame(bar: here.bar, beat: here.beat + 1)
            parts = snap == .half ? 2 : 4
        }
        let step = Double(high - low) / Double(parts)
        let n = (Double(frame - low) / step).rounded()
        return low + Int64((n * step).rounded())
    }

    /// Snaps a moved clip. One that sat a hair off the grid, such as a take nudged into time, keeps that offset.
    func snappedMove(from old: Int64, to new: Int64, _ snap: Snap) -> Int64 {
        guard snap != .off else { return max(0, new) }
        let offset = old - snapped(old, to: .quarter)
        let keep = abs(offset) <= frames(seconds: 0.03) ? offset : 0
        return max(0, snapped(new - keep, to: snap) + keep)
    }
}

extension Clip {
    /// The shortest a clip can be trimmed to: 10 ms.
    public static let minimumLength: Int64 = 480

    /// Keeps the fades inside the clip after its length changes.
    mutating func fitFades() {
        fadeIn = min(max(0, fadeIn), length)
        fadeOut = min(max(0, fadeOut), length - fadeIn)
    }

    /// Moves the left edge, uncovering or hiding audio. The sound itself stays where it is in the song.
    mutating func trimStart(to frame: Int64) {
        // With several takes, only as far back as the first one reaches, so they can all be swapped in.
        let reach = takes.indices.contains(take) ? sourceOffset - takes[take] + (takes.min() ?? 0) : sourceOffset
        let earliest = max(0, start - max(0, reach))
        let new = max(earliest, min(frame, end - Self.minimumLength))
        sourceOffset += new - start; length -= new - start; start = new
        fitFades()
    }

    mutating func trimEnd(to frame: Int64, sourceLength: Int64) {
        let latest = max(end, start - sourceOffset + sourceLength)
        length = min(max(frame, start + Self.minimumLength), latest) - start
        fitFades()
    }

    /// True when `next` carries straight on from this clip, as the two halves of a split do.
    func continues(into next: Clip) -> Bool {
        file == next.file && end == next.start && sourceOffset + length == next.sourceOffset
            && gain == next.gain && fadeOut == 0 && next.fadeIn == 0
    }
}

extension Track {
    /// Puts a clip down. Where it only partly overlaps a neighbor the two crossfade;
    /// anything completely underneath it is replaced.
    public mutating func place(_ clip: Clip) {
        clips = clips.flatMap { old -> [Clip] in
            if old.start >= clip.start, old.end <= clip.end { return [] }
            guard old.start <= clip.start, old.end >= clip.end else { return [old] }
            return old.cut(around: clip.start..<clip.end)
        }
        clips.append(clip)
        clips.sort { ($0.start, $0.end) < ($1.start, $1.end) }
        // Drop slivers left buried under a neighbor.
        var i = 0
        while i + 1 < clips.count {
            if clips[i + 1].end <= clips[i].end { clips.remove(at: i + 1) } else if clips[i].start == clips[i + 1].start { clips.remove(at: i) } else { i += 1 }
        }
        // Never more than two at once.
        i = 0
        while i + 2 < clips.count {
            if clips[i].end <= clips[i + 2].start { i += 1; continue }
            if let cropped = clips[i].cropped(to: clips[i].start..<clips[i + 2].start) { clips[i] = cropped; i += 1 } else { clips.remove(at: i) }
        }
    }

    /// How long a clip takes to fade in and out as heard: its own fades, or the overlap with its neighbors.
    public func fades(at index: Int) -> (fadeIn: Int64, fadeOut: Int64) {
        let clip = clips[index]
        var fadeIn = clip.fadeIn, fadeOut = clip.fadeOut
        if index > 0 { fadeIn = max(fadeIn, clips[index - 1].end - clip.start) }
        if index + 1 < clips.count { fadeOut = max(fadeOut, clip.end - clips[index + 1].start) }
        fadeIn = min(fadeIn, clip.length)
        return (fadeIn, min(fadeOut, clip.length - fadeIn))
    }
}

/// The shape of every fade. Two of these crossing keep the loudness steady.
public func fadeGain(_ position: Float) -> Float { sin(min(max(position, 0), 1) * .pi / 2) }

extension Project {
    /// Cuts a clip in two without changing how it sounds. Returns the right half.
    public mutating func split(_ id: UUID, at frame: Int64) -> UUID? {
        guard let at = clip(id), canSplit(id, at: frame) else { return nil }
        let clip = tracks[at.track].clips[at.clip]
        var left = clip, right = clip
        left.length = frame - clip.start; left.fadeOut = 0; left.fitFades()
        right.id = UUID(); right.start = frame; right.length = clip.end - frame
        right.sourceOffset += left.length; right.fadeIn = 0
        right.fadeOut = min(clip.fadeOut, right.length); right.fitFades()
        tracks[at.track].clips.replaceSubrange(at.clip...at.clip, with: [left, right])
        return right.id
    }

    public func canSplit(_ id: UUID?, at frame: Int64) -> Bool {
        guard let at = clip(id) else { return false }
        let clips = tracks[at.track].clips, clip = clips[at.clip]
        // Not inside a crossfade, where two clips share the spot.
        let low = at.clip > 0 ? max(clip.start, clips[at.clip - 1].end) : clip.start
        let high = at.clip + 1 < clips.count ? min(clip.end, clips[at.clip + 1].start) : clip.end
        return frame >= max(low, clip.start + Clip.minimumLength) && frame <= min(high, clip.end - Clip.minimumLength)
    }

    /// Moves a clip by some time and onto another track.
    public mutating func move(_ id: UUID, to start: Int64, track: Int? = nil, snap: Snap) {
        guard let at = clip(id) else { return }
        let target = track.map { min(max($0, 0), tracks.count - 1) } ?? at.track
        var clip = tracks[at.track].clips[at.clip]
        let new = tempo.snappedMove(from: clip.start, to: start, snap)
        guard new != clip.start || target != at.track else { return }
        tracks[at.track].clips.remove(at: at.clip)
        clip.start = new
        tracks[target].place(clip)
    }

    public mutating func trimStart(_ id: UUID, to frame: Int64, snap: Snap) {
        guard let at = clip(id) else { return }
        var clip = tracks[at.track].clips.remove(at: at.clip)
        clip.trimStart(to: tempo.snapped(frame, to: snap))
        tracks[at.track].place(clip)
    }

    public mutating func trimEnd(_ id: UUID, to frame: Int64, snap: Snap, sourceLength: Int64) {
        guard let at = clip(id) else { return }
        var clip = tracks[at.track].clips.remove(at: at.clip)
        clip.trimEnd(to: tempo.snapped(frame, to: snap), sourceLength: sourceLength)
        tracks[at.track].place(clip)
    }

    /// Puts a copy right after the clip, on the grid when the clip is close to a whole number of beats,
    /// so repeated loops stay in time. Returns the copy.
    public mutating func duplicate(_ id: UUID) -> UUID? {
        guard let at = clip(id) else { return nil }
        var copy = tracks[at.track].clips[at.clip]
        let onGrid = tempo.snappedMove(from: copy.start, to: copy.end, .beat)
        let isClose = abs(onGrid - copy.end) <= frames(seconds: 0.06) && onGrid > copy.start
        copy.id = UUID()
        copy.start = isClose ? onGrid : copy.end
        tracks[at.track].place(copy)
        return copy.id
    }
}

extension Project {
    public mutating func setFade(_ id: UUID, fadeIn: Int64? = nil, fadeOut: Int64? = nil) {
        guard let at = clip(id) else { return }
        var clip = tracks[at.track].clips[at.clip]
        if let fadeIn { clip.fadeIn = min(max(0, fadeIn), clip.length - clip.fadeOut) }
        if let fadeOut { clip.fadeOut = min(max(0, fadeOut), clip.length - clip.fadeIn) }
        tracks[at.track].clips[at.clip] = clip
    }
}
