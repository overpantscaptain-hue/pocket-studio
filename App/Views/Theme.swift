import StudioCore
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// One set of surfaces, one accent, and state colors that always mean the same thing:
/// red records, green plays, blue mutes, yellow solos.
enum Theme {
    static let background = Color(hex: 0x0D0E10)
    static let lane = Color(hex: 0x121316)
    static let laneAlternate = Color(hex: 0x16181B)
    static let surface = Color(hex: 0x1A1C1F)
    static let raised = Color(hex: 0x222529)
    static let control = Color(hex: 0x2D3136)
    static let well = Color(hex: 0x0A0B0C)
    static let hairline = Color.white.opacity(0.07)

    static let text = Color(hex: 0xECEDEF)
    static let secondary = Color(hex: 0x979CA3)
    static let tertiary = Color(hex: 0x7A8088)

    static let accent = Color(hex: 0xF0A13C)
    static let red = Color(hex: 0xE5484D)
    static let green = Color(hex: 0x4CC38A)
    static let blue = Color(hex: 0x5E9EEA)
    static let yellow = Color(hex: 0xE6C34A)
    static let ice = Color(hex: 0x8FD6EA)
    static let onAccent = Color(hex: 0x17120A)

    // Equal lightness, so no track shouts over another.
    private static let trackColors = [0xE39761, 0x60B4EC, 0x7BBE7D, 0xE18CB5, 0xB09CEC, 0xC2AA4E, 0x37C2BB, 0xEA8C8D].map { Color(hex: $0) }
    static let silenced = Color(hex: 0x70757C)
    static func track(_ i: Int) -> Color { trackColors[((i % trackColors.count) + trackColors.count) % trackColors.count] }

    private static let trackClips = trackColors.map(ClipColors.init)
    private static let silencedClips = ClipColors(silenced)
    static func clip(_ i: Int, isAudible: Bool) -> ClipColors {
        isAudible ? trackClips[((i % trackClips.count) + trackClips.count) % trackClips.count] : silencedClips
    }
}

/// The shades a clip is drawn in, mixed once from its track's color.
struct ClipColors {
    var body: Color, selectedBody: Color, wave: Color, loud: Color

    init(_ color: Color) {
        body = color.mix(with: Theme.background, by: 0.62)
        selectedBody = color.mix(with: Theme.background, by: 0.34)
        wave = color.mix(with: .white, by: 0.1)
        loud = color.mix(with: .white, by: 0.52)
    }
}

// MARK: Buttons

/// A bare icon in a toolbar. Lights up in the accent color when it's switched on.
struct ToolbarIconStyle: ButtonStyle {
    var isOn = false
    var width: CGFloat = 34
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(isOn ? Theme.accent : Theme.text.opacity(0.82))
            .frame(width: width, height: 32)
            .background(Theme.control.opacity(configuration.isPressed ? 1 : 0), in: .rect(cornerRadius: 6))
            .opacity(isEnabled ? 1 : 0.28)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
    }
}

/// A segment of the transport strip.
struct TransportStyle: ButtonStyle {
    var tint: Color = Theme.text
    var fill: Color = .clear
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 43, height: 32)
            .background(fill)
            .background(Theme.control.opacity(configuration.isPressed ? 1 : 0))
            .opacity(isEnabled ? 1 : 0.3)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
    }
}

struct FlatButtonStyle: ButtonStyle {
    var isProminent = false
    var tint: Color?
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(isProminent ? Theme.onAccent : tint ?? Theme.text)
            .padding(.horizontal, 14)
            .frame(minWidth: 40, minHeight: 32)
            .background(isProminent ? Theme.accent : Theme.control, in: .rect(cornerRadius: 7))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle().inset(by: -6))
    }
}

/// The small R, M and S switches on each track.
struct TrackSwitchStyle: ButtonStyle {
    var color: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(color == nil ? Theme.secondary : color == Theme.red ? .white : Theme.background)
            .frame(width: 25, height: 21)
            .background(color ?? Theme.control, in: .rect(cornerRadius: 4))
            .brightness(configuration.isPressed ? 0.1 : 0)
            // Taller than it looks, so it's easy to hit.
            .frame(height: 30)
            .contentShape(Rectangle())
    }
}

// MARK: Knobs, faders, meters

/// A rotary knob: drag to turn it, double-tap to reset it.
struct Knob: View {
    var title: String
    var value: Float
    var range: ClosedRange<Float>
    var reset: Float
    /// Where the lit part starts, if not at the resting place.
    var origin: Float?
    var size: CGFloat = 25
    var showsTag = true
    var label: (Float) -> String
    var onChange: (Float) -> Void
    var onEnd: () -> Void = {}

    @State private var drag: NotchedDrag?

    private func fraction(_ v: Float) -> Double { Double((v - range.lowerBound) / (range.upperBound - range.lowerBound)) }

    var body: some View {
        let now = fraction(value), home = fraction(origin ?? reset)
        ZStack {
            arc(0, 1).stroke(Theme.well, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            if abs(now - home) > 0.001 {
                arc(min(now, home), max(now, home)).stroke(Theme.accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            }
            Circle().fill(Color(hex: 0x3B4046)).padding(size * 0.165)
                .overlay(Circle().inset(by: size * 0.165).stroke(.white.opacity(0.08), lineWidth: 0.5))
            Capsule().fill(Theme.text).frame(width: 1.8, height: size * 0.19)
                .offset(y: -size * 0.2)
                .rotationEffect(.degrees(-135 + 270 * now))
        }
        .frame(width: size, height: size)
        .frame(width: size + 9, height: size + 7)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onChange(reset); onEnd() }
        .gesture(
            ControlDrag {
                drag = NotchedDrag(from: CGFloat(fraction(value)), notch: CGFloat(fraction(reset)), width: 0.02)
            } onMove: { step in
                guard let now = drag?.move(by: (step.width - step.height) / 140) else { return }
                onChange(range.lowerBound + Float(now) * (range.upperBound - range.lowerBound))
            } onEnd: { drag = nil; onEnd() }
        )
        .overlay(alignment: .top) { if showsTag, drag != nil { ValueTag(text: label(value)) } }
        .sensoryFeedback(.selection, trigger: drag != nil && value == reset)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(label(value))
        .accessibilityAdjustableAction { way in
            let step = (range.upperBound - range.lowerBound) / 20
            onChange(min(max(value + (way == .increment ? step : -step), range.lowerBound), range.upperBound))
            onEnd()
        }
    }

    private func arc(_ from: Double, _ to: Double) -> some Shape {
        Circle().inset(by: 1.1).trim(from: 0.75 * from, to: 0.75 * to).rotation(.degrees(135))
    }
}

/// A horizontal slider with a mark at its resting place. Double-tap to go back to it.
struct SlideControl: View {
    var title: String
    /// 0 to 1.
    var position: Double
    var notch: Double
    var label: String
    var step = 0.05
    var onChange: (Double) -> Void
    var onEnd: () -> Void = {}

    @State private var drag: NotchedDrag?

    var body: some View {
        GeometryReader { geo in
            let cap: CGFloat = 11
            let travel = max(1, geo.size.width - cap)
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.tertiary).frame(width: 1, height: 11).offset(x: notch * travel + cap / 2 - 0.5)
                Capsule().fill(Theme.well).frame(height: 3)
                Capsule().fill(Color(hex: 0x6E747C)).frame(width: position * travel + cap / 2, height: 3)
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(LinearGradient(colors: [Color(hex: 0xDCDEE1), Color(hex: 0xA6AAB0)], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().fill(Theme.surface).frame(width: 1.5, height: 12))
                    .frame(width: cap, height: 18)
                    .shadow(color: .black.opacity(0.7), radius: 1.5, y: 1)
                    .offset(x: position * travel)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onChange(notch); onEnd() }
            .gesture(
                ControlDrag(direction: .sideways) {
                    drag = NotchedDrag(from: position, notch: notch, width: 0.012)
                } onMove: { step in
                    if let now = drag?.move(by: step.width / travel) { onChange(now) }
                } onEnd: { drag = nil; onEnd() }
            )
            .overlay(alignment: .top) { if drag != nil { ValueTag(text: label) } }
        }
        .frame(height: 32)
        .sensoryFeedback(.selection, trigger: drag != nil && position == notch)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(label)
        .accessibilityAdjustableAction { way in
            onChange(min(max(position + (way == .increment ? step : -step), 0), 1))
            onEnd()
        }
    }
}

/// Volume in decibels, resting at 0 dB.
struct Fader: View {
    var title: String
    var gain: Float
    var onChange: (Float) -> Void
    var onEnd: () -> Void = {}

    var body: some View {
        let unity = Double(FaderLaw.position(1))
        SlideControl(title: title, position: gain == 1 ? unity : Double(FaderLaw.position(gain)), notch: unity, label: "\(FaderLaw.label(gain)) dB",
                     onChange: { onChange($0 == unity ? 1 : FaderLaw.gain(Float($0))) }, onEnd: onEnd)
    }
}

/// An upright fader with a scale beside it, resting at 0 dB.
struct TallFader: View {
    static let cap: CGFloat = 24
    var title: String
    var gain: Float
    var onChange: (Float) -> Void
    var onEnd: () -> Void = {}

    @State private var drag: NotchedDrag?

    var body: some View {
        let unity = CGFloat(FaderLaw.position(1)), position = gain == 1 ? unity : CGFloat(FaderLaw.position(gain))
        GeometryReader { geo in
            let travel = max(1, geo.size.height - Self.cap), center = geo.size.width - 16
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    context.fill(Path(roundedRect: CGRect(x: center - 2, y: Self.cap / 2 - 2, width: 4, height: travel + 4), cornerRadius: 2), with: .color(Theme.well))
                    for db: Float in [6, 0, -6, -12, -24, -48] {
                        let y = Self.cap / 2 + (1 - CGFloat(FaderLaw.position(pow(10, db / 20)))) * travel
                        context.fill(Path(CGRect(x: center - 13, y: y - 0.5, width: 8, height: 1)), with: .color(db == 0 ? Theme.secondary : Theme.tertiary.opacity(0.5)))
                        context.draw(Text("\(abs(Int(db)))").font(.system(size: 8, weight: .medium).monospacedDigit()).foregroundStyle(db == 0 ? Theme.secondary : Theme.tertiary),
                                     at: CGPoint(x: center - 16, y: y), anchor: .trailing)
                    }
                }
                RoundedRectangle(cornerRadius: 3.5)
                    .fill(LinearGradient(colors: [Color(hex: 0xE0E2E5), Color(hex: 0xB4B8BE), Color(hex: 0x8E9399)], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().fill(Theme.surface).frame(height: 2))
                    .frame(width: 28, height: Self.cap)
                    .shadow(color: .black.opacity(0.7), radius: 2, y: 2)
                    .offset(x: center - 14, y: (1 - position) * travel)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onChange(1); onEnd() }
            .gesture(
                ControlDrag(direction: .upAndDown) {
                    drag = NotchedDrag(from: position, notch: unity, width: 0.014)
                } onMove: { step in
                    if let now = drag?.move(by: -step.height / travel) { onChange(now == unity ? 1 : FaderLaw.gain(Float(now))) }
                } onEnd: { drag = nil; onEnd() }
            )
        }
        .sensoryFeedback(.selection, trigger: drag != nil && gain == 1)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue("\(FaderLaw.label(gain)) dB")
        .accessibilityAdjustableAction { way in
            onChange(FaderLaw.gain(Float(min(max(position + (way == .increment ? 0.05 : -0.05), 0), 1))))
            onEnd()
        }
    }
}

func panLabel(_ pan: Float) -> String {
    let n = Int((abs(pan) * 100).rounded())
    return n == 0 ? "Center" : "\(pan < 0 ? "L" : "R")\(n)"
}

/// Speed and pitch together, in semitones.
struct SpeedControl: View {
    var title: String
    var semitones: Double
    /// Whether the change is heard during the drag, or made once when the finger lifts.
    var isLive: Bool
    var onChange: (Double) -> Void
    var onEnd: () -> Void = {}

    @State private var draft: Double?

    var body: some View {
        let now = draft ?? semitones
        HStack(spacing: 8) {
            button("One semitone slower", "minus", now - 1)
            SlideControl(title: title, position: (now + 12) / 24, notch: 0.5, label: Varispeed.label(now), step: 1.0 / 24) { position in
                let new = Varispeed.clamp(position * 24 - 12)
                if isLive { onChange(new) } else { draft = new }
            } onEnd: {
                if let draft, draft != semitones { onChange(draft) } else { draft = nil }
                onEnd()
            }
            button("One semitone faster", "plus", now + 1)
            VStack(alignment: .trailing, spacing: 1) {
                Text(now == 0 ? "0 st" : Varispeed.label(now)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                Text("\(Int((Varispeed.rate(now) * 100).rounded()))%").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.secondary)
            }
            .monospacedDigit()
            .frame(width: 50, alignment: .trailing)
        }
        .onChange(of: semitones) { draft = nil }
    }

    private func button(_ name: String, _ icon: String, _ value: Double) -> some View {
        Button { onChange(Varispeed.clamp(value)); onEnd() } label: {
            Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text)
                .frame(width: 32, height: 30).background(Theme.control, in: .rect(cornerRadius: 6)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }
}

/// The readout that appears above a control while you move it.
struct ValueTag: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Theme.background, in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.hairline))
            .fixedSize()
            .offset(y: -17)
    }
}

/// A two-channel level meter covering -54 to 0 dB.
struct Meter: View {
    var level: StereoLevel

    var body: some View {
        Canvas { context, size in
            let gap: CGFloat = 1, width = (size.width - gap) / 2
            let colors = Gradient(stops: [
                .init(color: Theme.green.opacity(0.85), location: 0), .init(color: Theme.green, location: 0.66),
                .init(color: Theme.yellow, location: 0.86), .init(color: Theme.red, location: 0.98),
            ])
            for (i, value) in [level.left, level.right].enumerated() {
                let x = CGFloat(i) * (width + gap)
                context.fill(Path(CGRect(x: x, y: 0, width: width, height: size.height)), with: .color(Theme.well))
                let db = value > 0.001 ? 20 * log10(value) : -60
                let height = size.height * CGFloat(min(max((db + 54) / 54, 0), 1))
                context.fill(Path(CGRect(x: x, y: size.height - height, width: width, height: height)),
                             with: .linearGradient(colors, startPoint: CGPoint(x: 0, y: size.height), endPoint: .zero))
            }
        }
        .clipShape(.rect(cornerRadius: 1))
        .accessibilityHidden(true)
    }
}

/// The song's level, laid on its side with a scale. The thin line holds the latest peak,
/// and the end turns red if the song got too loud. Tap to clear it.
struct MasterMeter: View {
    var model: StudioModel
    private static let floor: Float = -54

    @State private var held = StereoLevel.zero
    @State private var heldAt = Date.distantPast
    @State private var wentOver = false

    private static func fraction(_ level: Float) -> CGFloat {
        level > 0.001 ? CGFloat(min(max((20 * log10(level) - floor) / -floor, 0), 1)) : 0
    }

    var body: some View {
        let level = model.masterLevel
        Canvas { context, size in
            let light: CGFloat = 5, width = size.width - light - 1
            let colors = Gradient(stops: [
                .init(color: Theme.green.opacity(0.85), location: 0), .init(color: Theme.green, location: 0.66),
                .init(color: Theme.yellow, location: 0.86), .init(color: Theme.red, location: 0.98),
            ])
            for (i, (value, peak)) in [(level.left, held.left), (level.right, held.right)].enumerated() {
                let y = CGFloat(i) * 7
                context.fill(Path(CGRect(x: 0, y: y, width: width, height: 6)), with: .color(Theme.well))
                context.fill(Path(CGRect(x: 0, y: y, width: width * Self.fraction(value), height: 6)),
                             with: .linearGradient(colors, startPoint: .zero, endPoint: CGPoint(x: width, y: 0)))
                let x = width * Self.fraction(peak)
                if x > 1 { context.fill(Path(CGRect(x: x - 1, y: y, width: 1, height: 6)), with: .color(Theme.text)) }
            }
            context.fill(Path(CGRect(x: width + 1, y: 0, width: light, height: 13)), with: .color(wentOver ? Theme.red : Theme.well))
            for db in [-48, -24, -12, 0] {
                let x = width * CGFloat((Float(db) - Self.floor) / -Self.floor)
                context.fill(Path(CGRect(x: x - 0.5, y: 15, width: 0.67, height: 2.5)), with: .color(Theme.tertiary))
                context.draw(Text("\(db)").font(.system(size: 7.5, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.tertiary),
                             at: CGPoint(x: x, y: 23), anchor: db == 0 ? UnitPoint(x: 0.8, y: 0.5) : .center)
            }
        }
        .frame(height: 28)
        .contentShape(Rectangle())
        .onTapGesture { wentOver = false; held = .zero }
        .onChange(of: level) { hold(level) }
        .onChange(of: model.transport) { if model.transport != .stopped { wentOver = false; held = .zero } }
        .accessibilityElement()
        .accessibilityLabel("Song level")
        .accessibilityValue(wentOver ? "Too loud" : "OK")
    }

    private func hold(_ level: StereoLevel) {
        if max(level.left, level.right) >= 1, !wentOver { wentOver = true }
        let now = Date.now
        if level.left >= held.left || level.right >= held.right {
            held = StereoLevel(left: max(level.left, held.left), right: max(level.right, held.right)); heldAt = now
        } else if now.timeIntervalSince(heldAt) > 1.2 {
            held = level; heldAt = now
        }
    }
}

// MARK: Panel parts

struct CompactToggle: View {
    var title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack {
                Text(title)
                Spacer(minLength: 12)
                Capsule().fill(isOn ? Theme.accent : Theme.control)
                    .frame(width: 36, height: 21)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle().fill(isOn ? Theme.onAccent : Theme.secondary).padding(3)
                    }
                    .animation(.snappy(duration: 0.18), value: isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(title, isOn: $isOn) }
    }
}

struct Segments<Value: Hashable>: View {
    var options: [(label: String, value: Value)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let option = options[i]
                let isOn = option.value == selection
                Button(option.label) { selection = option.value }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isOn ? Theme.text : Theme.secondary)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(isOn ? Theme.control : .clear, in: .rect(cornerRadius: 5))
                    .contentShape(Rectangle())
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.well, in: .rect(cornerRadius: 7))
    }
}

/// One line in a side panel.
struct PanelRow<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack { Text(title); Spacer(minLength: 12); content }.panelRow()
    }
}

extension View {
    func panelRow() -> some View {
        frame(maxWidth: .infinity, minHeight: 38)
            .font(.system(size: 13))
            .foregroundStyle(Theme.text)
            .overlay(alignment: .top) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }

    func panelHeading() -> some View {
        font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 16).padding(.bottom, 7)
            .accessibilityAddTraits(.isHeader)
    }

    func panelNote() -> some View {
        font(.system(size: 11)).foregroundStyle(Theme.secondary).lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
    }

    func problemAlert(_ problem: Binding<String?>) -> some View {
        alert("Something went wrong", isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK") {}
        } message: { Text(problem.wrappedValue ?? "") }
    }
}

func clock(_ frame: Int64, tenths: Bool = false) -> String {
    let total = max(0, seconds(frames: frame))
    let whole = Int(total)
    let base = String(format: "%d:%02d", whole / 60, whole % 60)
    return tenths ? base + String(format: ".%d", Int((total - Double(whole)) * 10)) : base
}
