import StudioCore
import SwiftUI

extension EffectKind {
    var symbol: String {
        switch self {
        case .eq: "slider.vertical.3"
        case .compressor: "arrow.down.right.and.arrow.up.left"
        case .fuzz: "bolt.fill"
        case .amp: "amplifier"
        case .chorus: "water.waves"
        case .echo: "repeat"
        case .reverb: "dot.radiowaves.left.and.right"
        case .tape: "recordingtape"
        case .disc: "opticaldisc"
        case .crusher: "squareshape.split.3x3"
        }
    }
}

/// The effects on one track, or on the whole song when there's no track.
struct EffectsPanel: View {
    var model: StudioModel
    var track: UUID?
    var onClose: () -> Void
    @State private var open: UUID?

    private var effects: [Effect] { model.project[effectsOn: track] }
    private var isFull: Bool { effects.count >= Project.maxEffects }

    var body: some View {
        SidePanel(title: model.project.trackIndex(track).map { model.project.tracks[$0].name } ?? "Master", onClose: onClose) {
            if effects.isEmpty { start } else { chain }
        }
        .onAppear { open = effects.first?.id }
        .onChange(of: track) { open = effects.first?.id }
        .onDisappear { model.endGesture() }
    }

    /// With nothing on the track yet, everything there is to choose from.
    private var start: some View {
        VStack(spacing: 0) {
            Text("Presets").panelHeading().padding(.top, -14)
            grid(EffectPreset.all) { preset in
                Button { use(preset) } label: { Choice(title: preset.name) }
            }
            Text("Effects").panelHeading()
            grid(EffectKind.allCases.map(Kind.init)) { item in
                Button { add(item.kind) } label: { Choice(title: item.kind.title, symbol: item.kind.symbol) }
            }
        }
        .buttonStyle(.plain)
    }

    private struct Kind: Identifiable { var kind: EffectKind; var id: String { kind.rawValue } }

    private func grid<Item: Identifiable>(_ items: [Item], @ViewBuilder cell: @escaping (Item) -> some View) -> some View {
        // Not a lazy grid: VoiceOver should find what's further down without scrolling there first.
        VStack(spacing: 6) {
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { first in
                HStack(spacing: 6) { ForEach(items[first..<min(first + 2, items.count)]) { cell($0).frame(maxWidth: .infinity) } }
            }
        }
    }

    private struct Choice: View {
        var title: String
        var symbol: String?
        var body: some View {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accent).frame(width: 18).accessibilityHidden(true) }
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 38)
            .background(Theme.control, in: .rect(cornerRadius: 7))
            .contentShape(Rectangle())
        }
    }

    private var chain: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Menu {
                    ForEach(EffectKind.allCases, id: \.self) { kind in Button(kind.title, systemImage: kind.symbol) { add(kind) } }
                } label: { MenuButton(title: "Add effect", symbol: "plus") }
                    .disabled(isFull).opacity(isFull ? 0.4 : 1)
                Menu {
                    ForEach(EffectPreset.all) { preset in Button(preset.name) { use(preset) } }
                    Divider()
                    Button("Remove all effects", systemImage: "trash", role: .destructive) { edit { $0 = [] } }
                } label: { MenuButton(title: "Presets", symbol: "chevron.up.chevron.down") }
            }
            ForEach(effects) { effect in
                EffectCard(effect: effect, isOpen: open == effect.id, isFirst: effect.id == effects.first?.id, isLast: effect.id == effects.last?.id) {
                    withAnimation(.snappy(duration: 0.2)) { open = open == effect.id ? nil : effect.id }
                } onChange: { key, change in
                    edit(key.map { "\($0) \(effect.id)" }) { all in
                        if let i = all.firstIndex(where: { $0.id == effect.id }) { change(&all[i]) }
                    }
                } onEnd: { model.endGesture() } onMove: { step in
                    withAnimation(.snappy(duration: 0.25)) {
                        edit { all in
                            guard let i = all.firstIndex(where: { $0.id == effect.id }), all.indices.contains(i + step) else { return }
                            all.swapAt(i, i + step)
                        }
                    }
                } onRemove: {
                    withAnimation(.snappy(duration: 0.25)) { edit { $0.removeAll { $0.id == effect.id } } }
                }
            }
            if let t = model.project.trackIndex(track), !model.project.tracks[t].clips.isEmpty {
                CompactToggle(title: "Freeze track", isOn: Binding(get: { model.project.tracks.indices.contains(t) && model.project.tracks[t].frozen != nil },
                                                                   set: { _ in if let track { model.toggleFreeze(track) } }))
                    .panelRow().padding(.top, 4)
            }
        }
    }

    private struct MenuButton: View {
        var title: String, symbol: String
        var body: some View {
            HStack(spacing: 6) { Image(systemName: symbol).font(.system(size: 10, weight: .bold)).accessibilityHidden(true); Text(title) }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, minHeight: 34).background(Theme.control, in: .rect(cornerRadius: 7)).contentShape(Rectangle())
        }
    }

    private func edit(_ key: String? = nil, _ change: (inout [Effect]) -> Void) { model.edit(key) { change(&$0[effectsOn: track]) } }

    private func add(_ kind: EffectKind) {
        guard !isFull else { return }
        let new = Effect(kind)
        edit { $0.append(new) }
        open = new.id
    }

    private func use(_ preset: EffectPreset) {
        let new = preset.make()
        edit { $0 = new }
        open = new.first?.id
    }
}

private struct EffectCard: View {
    var effect: Effect
    var isOpen: Bool
    var isFirst: Bool
    var isLast: Bool
    var onToggle: () -> Void
    /// Changes sharing a key are one step to undo.
    var onChange: (String?, (inout Effect) -> Void) -> Void
    var onEnd: () -> Void
    var onMove: (Int) -> Void
    var onRemove: () -> Void

    private var title: String { effect.kind.title }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { onChange(nil) { $0.isOn.toggle() } } label: {
                    Image(systemName: "power").font(.system(size: 13, weight: .bold)).foregroundStyle(effect.isOn ? Theme.accent : Theme.tertiary)
                        .frame(width: 38, height: 38).contentShape(Rectangle())
                }
                .accessibilityLabel("\(title) on").accessibilityAddTraits(effect.isOn ? .isSelected : [])
                Button(action: onToggle) {
                    HStack {
                        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(effect.isOn ? Theme.text : Theme.secondary)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.tertiary).rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                    .frame(height: 38).contentShape(Rectangle())
                }
                .accessibilityLabel(isOpen ? "Close \(title)" : "Open \(title)")
                Menu {
                    Button("Move up", systemImage: "arrow.up") { onMove(-1) }.disabled(isFirst)
                    Button("Move down", systemImage: "arrow.down") { onMove(1) }.disabled(isLast)
                    Button("Reset", systemImage: "arrow.counterclockwise") {
                        onChange(nil) { e in for p in e.kind.parameters { e[p.key] = p.normal } }
                    }
                    Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.secondary)
                        .frame(width: 38, height: 38).contentShape(Rectangle())
                }
                .accessibilityLabel("Options for \(title)")
            }
            .buttonStyle(.plain)
            if isOpen { settings.opacity(effect.isOn ? 1 : 0.45).padding(.horizontal, 8).padding(.bottom, 10) }
        }
        .background(Theme.raised, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline))
        // Keeps knobs from sliding over the next card while it opens.
        .clipShape(.rect(cornerRadius: 8))
    }

    private var settings: some View {
        VStack(spacing: 6) {
            ForEach(effect.kind.parameters.filter { $0.choices != nil }) { choice($0) }
            // An echo that follows the tempo has no time of its own to set.
            let knobs = effect.kind.parameters.filter { $0.choices == nil && ($0.key != "time" || effect.usesOwnTime) }
            let across = knobs.count == 4 ? 4 : 3
            ForEach(Array(stride(from: 0, to: knobs.count, by: across)), id: \.self) { first in
                HStack(spacing: 0) {
                    ForEach(knobs[first..<min(first + across, knobs.count)]) { knob($0).frame(width: 262 / CGFloat(across)) }
                }
            }
        }
    }

    private func knob(_ p: EffectParameter) -> some View {
        let value = effect[p.key]
        // Settings that go both ways are drawn from their middle, and the rest from the bottom.
        let origin = p.range.lowerBound < 0 && p.range.upperBound > 0 ? Float(p.position(of: 0)) : 0
        return VStack(spacing: 1) {
            Knob(title: p.title, value: Float(p.position(of: value)), range: 0...1, reset: Float(p.position(of: p.normal)), origin: origin, size: 38, showsTag: false) {
                p.label(p.value(at: Double($0)))
            } onChange: { position in
                onChange(p.key) { $0[p.key] = p.value(at: Double(position)) }
            } onEnd: { onEnd() }
            Group {
                Text(p.title).foregroundStyle(Theme.secondary)
                Text(p.label(value)).foregroundStyle(Theme.text).monospacedDigit()
            }
            .font(.system(size: 10, weight: .medium)).lineLimit(1).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func choice(_ p: EffectParameter) -> some View {
        let names = p.choices ?? []
        let selection = Binding(get: { Int(effect[p.key]) }, set: { new in onChange(nil) { $0[p.key] = Float(new) } })
        if names.count <= 4 {
            Segments(options: names.enumerated().map { ($1, $0) }, selection: selection)
        } else {
            HStack {
                Text(p.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.secondary)
                Spacer()
                Menu {
                    Picker(p.title, selection: selection) { ForEach(names.indices, id: \.self) { Text(names[$0]) } }.pickerStyle(.inline)
                } label: { MenuValue(text: names[selection.wrappedValue]) }
                    .accessibilityLabel("\(p.title), \(names[selection.wrappedValue])")
            }
            .padding(.horizontal, 6).frame(height: 30)
        }
    }
}
