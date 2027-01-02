import StudioCore
import SwiftUI

/// Every track side by side, with the whole song at the end.
struct Mixer: View {
    var model: StudioModel

    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 1) {
                        ForEach(model.project.tracks) { track in TrackStrip(model: model, track: track).id(track.id) }
                        if model.project.canAddTrack {
                            Button("New track", systemImage: "plus", action: model.addTrack).labelStyle(.iconOnly)
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.secondary)
                                .frame(width: 52).frame(maxHeight: .infinity).contentShape(Rectangle())
                                .buttonStyle(.plain).disabled(model.transport == .recording)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onAppear { reader.scrollTo(model.selectedTrack) }
                .onChange(of: model.selectedTrack) { withAnimation(.snappy(duration: 0.25)) { reader.scrollTo(model.selectedTrack) } }
            }
            Rectangle().fill(.black).frame(width: 2).ignoresSafeArea(edges: .bottom)
            MasterStrip(model: model)
        }
        .background(Theme.lane, ignoresSafeAreaEdges: .all)
    }
}

private struct TrackStrip: View {
    var model: StudioModel
    var track: Track

    private var isSelected: Bool { model.selectedTrack == track.id }
    private var isOpen: Bool { model.panel == .effects(track.id) }

    var body: some View {
        VStack(spacing: 0) {
            EffectSlots(title: "Effects on \(track.name)", effects: track.effects, isOpen: isOpen, isFrozen: track.frozen != nil) { model.openEffects(on: track.id) }
            Knob(title: "Pan for \(track.name)", value: track.pan, range: -1...1, reset: 0, label: panLabel) { value in
                model.editTrack(track.id, "pan \(track.id)") { $0.pan = value }
            } onEnd: { model.endGesture() }
                .padding(.top, 4)
            Level(title: "Volume for \(track.name)", gain: track.volume) { gain in
                model.editTrack(track.id, "volume \(track.id)") { $0.volume = gain }
            } onEnd: { model.endGesture() } meter: { TrackMeter(model: model, track: track.id) }
            HStack(spacing: 6) {
                Button("M") { model.editTrack(track.id) { $0.isMuted.toggle() } }
                    .buttonStyle(TrackSwitchStyle(color: track.isMuted ? Theme.blue : nil))
                    .accessibilityLabel("Mute \(track.name)").accessibilityAddTraits(track.isMuted ? .isSelected : [])
                Button("S") { model.editTrack(track.id) { $0.isSoloed.toggle() } }
                    .buttonStyle(TrackSwitchStyle(color: track.isSoloed ? Theme.yellow : nil))
                    .accessibilityLabel("Solo \(track.name)").accessibilityAddTraits(track.isSoloed ? .isSelected : [])
            }
            .frame(height: 30)
            Button { if model.transport != .recording { model.selectedTrack = track.id } } label: {
                StripName(name: track.name, color: Theme.track(track.color), isLit: model.project.isAudible(track))
                    .overlay(alignment: .topTrailing) { if isSelected { Circle().fill(Theme.red).frame(width: 6, height: 6).padding(.top, 6).padding(.trailing, 3) } }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Record to \(track.name)").accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .frame(width: 80)
        .background(isSelected ? Theme.raised : Theme.surface, ignoresSafeAreaEdges: .bottom)
    }
}

private struct MasterStrip: View {
    var model: StudioModel

    var body: some View {
        VStack(spacing: 0) {
            EffectSlots(title: "Effects on the whole song", effects: model.project.masterEffects, isOpen: model.panel == .effects(nil)) { model.openEffects(on: nil) }
            // Empty where tracks have pan, mute and solo, so every fader lines up.
            Color.clear.frame(height: 36)
            Level(title: "Volume for the whole song", gain: model.project.masterVolume) { gain in
                model.edit("master volume") { $0.masterVolume = gain }
            } onEnd: { model.endGesture() } meter: { SongMeter(model: model) }
            Color.clear.frame(height: 30)
            StripName(name: "Master", color: Theme.text, isLit: true)
        }
        .frame(width: 88)
        .background(Theme.raised, ignoresSafeAreaEdges: [.trailing, .bottom])
    }

    /// Split out so that only the meter is redrawn as it moves.
    private struct SongMeter: View {
        var model: StudioModel
        var body: some View { Meter(level: model.masterLevel) }
    }
}

private struct StripName: View {
    var name: String
    var color: Color
    var isLit: Bool

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(isLit ? color : Theme.silenced).frame(height: 3)
            Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(isLit ? Theme.text : Theme.secondary)
                .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.8)
                .padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 25)
        }
        .contentShape(Rectangle())
    }
}

/// A tall fader beside its meter, with the exact level underneath.
private struct Level<MeterView: View>: View {
    var title: String
    var gain: Float
    var onChange: (Float) -> Void
    var onEnd: () -> Void
    @ViewBuilder var meter: MeterView

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                TallFader(title: title, gain: gain, onChange: onChange, onEnd: onEnd)
                meter.frame(width: 9).padding(.vertical, TallFader.cap / 2).accessibilityHidden(true)
            }
            .padding(.leading, 6).padding(.trailing, 10)
            Text(FaderLaw.label(gain)).font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(gain == 1 ? Theme.secondary : Theme.text)
                .accessibilityHidden(true)
        }
        .padding(.top, 4)
    }
}

/// What's on a track, in order. Tap anywhere on it to change the effects.
private struct EffectSlots: View {
    var title: String
    var effects: [Effect]
    var isOpen: Bool
    var isFrozen = false
    var onTap: () -> Void
    private static let rows = 4

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 3) {
                // The last row says how many more there are when they don't all fit.
                let shown = effects.count > Self.rows ? Self.rows - 1 : effects.count
                ForEach(effects.prefix(shown)) { effect in
                    HStack(spacing: 4) {
                        Circle().fill(effect.isOn ? isFrozen ? Theme.ice : Theme.accent : Theme.tertiary.opacity(0.5)).frame(width: 4, height: 4)
                        Text(effect.kind.title).foregroundStyle(effect.isOn ? Theme.text : Theme.tertiary)
                    }
                }
                if effects.count > shown { Text("+\(effects.count - shown) more").foregroundStyle(Theme.secondary).padding(.leading, 8) }
                if effects.isEmpty {
                    VStack(spacing: 4) { Image(systemName: "plus").font(.system(size: 12, weight: .semibold)); Text("Effects") }
                        .foregroundStyle(Theme.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .font(.system(size: 9.5, weight: .medium)).lineLimit(1).minimumScaleFactor(0.85)
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .topLeading).frame(height: 68, alignment: .topLeading)
            .background(Theme.well, in: .rect(cornerRadius: 6))
            .overlay(alignment: .bottomTrailing) {
                if isFrozen { Image(systemName: "snowflake").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ice).padding(5) }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isOpen ? Theme.accent.opacity(0.8) : Theme.hairline))
            .padding(.horizontal, 5).padding(.top, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(effects.isEmpty ? "None" : effects.map { $0.isOn ? $0.kind.title : "\($0.kind.title), off" }.joined(separator: ", "))
    }
}
