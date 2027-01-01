import StudioCore
import SwiftUI

enum Theme {
    static let amber = Color(red: 1, green: 0.66, blue: 0.2)
    static let red = Color(red: 1, green: 0.27, blue: 0.23)
    static let green = Color(red: 0.35, green: 0.9, blue: 0.45)
    static let blue = Color(red: 0.35, green: 0.7, blue: 1)
    static let panel = LinearGradient(colors: [Color(white: 0.21), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
    static let panelEdge = Color(white: 0.3)
    static let well = Color(white: 0.075)
    static let lane = Color(white: 0.105)
    static let dim = Color(white: 0.62)

    private static let trackColors: [Color] = [
        Color(red: 1, green: 0.62, blue: 0.3), Color(red: 0.4, green: 0.78, blue: 1), Color(red: 0.62, green: 0.88, blue: 0.42),
        Color(red: 0.95, green: 0.5, blue: 0.7), Color(red: 0.72, green: 0.6, blue: 1), Color(red: 0.98, green: 0.84, blue: 0.36),
        Color(red: 0.36, green: 0.86, blue: 0.76), Color(red: 1, green: 0.47, blue: 0.4),
    ]
    static func track(_ i: Int) -> Color { trackColors[((i % trackColors.count) + trackColors.count) % trackColors.count] }
}

/// A chunky hardware-style button with a light in it.
struct PadButtonStyle: ButtonStyle {
    var lit: Color?
    var width: CGFloat = 38
    var height: CGFloat = 38
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: min(height * 0.42, 16), weight: .bold))
            .foregroundStyle(lit ?? Color(white: 0.82))
            .frame(width: width, height: height)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(LinearGradient(colors: configuration.isPressed ? [Color(white: 0.12), Color(white: 0.17)] : [Color(white: 0.3), Color(white: 0.18)],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 6).fill((lit ?? .clear).opacity(0.16)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.black.opacity(0.6)))
                    .shadow(color: (lit ?? .black).opacity(0.45), radius: lit == nil ? 1 : 5, y: lit == nil ? 1 : 0)
            }
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(Rectangle())
    }
}

/// A rotary knob: drag up or down to turn it, double-tap to reset it.
struct Knob: View {
    var title: String
    var value: Float
    var range: ClosedRange<Float>
    var reset: Float
    var size: CGFloat = 34
    var label: (Float) -> String
    var onChange: (Float) -> Void
    var onEnd: () -> Void = {}

    @State private var start: Float?

    private var fraction: Double { Double((value - range.lowerBound) / (range.upperBound - range.lowerBound)) }
    private var origin: Double { Double((reset - range.lowerBound) / (range.upperBound - range.lowerBound)) }

    var body: some View {
        ZStack {
            arc(0, 1).stroke(.black, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            arc(min(fraction, origin), max(fraction, origin)).stroke(Theme.amber, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            Circle()
                .fill(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.16)], startPoint: .top, endPoint: .bottom))
                .overlay(Circle().strokeBorder(.black.opacity(0.7)))
                .padding(size * 0.14)
            Capsule().fill(.white).frame(width: 2.5, height: size * 0.24)
                .offset(y: -size * 0.2)
                .rotationEffect(.degrees(-135 + 270 * fraction))
        }
        .frame(width: size, height: size)
        .frame(minWidth: 40, minHeight: 44)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onChange(reset); onEnd() }
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    let from = start ?? value
                    start = from
                    let travel = Float((drag.translation.width - drag.translation.height) / 140) * (range.upperBound - range.lowerBound)
                    onChange(min(max(from + travel, range.lowerBound), range.upperBound))
                }
                .onEnded { _ in start = nil; onEnd() }
        )
        .overlay(alignment: .top) {
            if start != nil {
                Text(label(value)).font(.caption2.monospacedDigit().bold()).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black, in: .capsule).fixedSize().offset(y: -14)
            }
        }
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
        Circle().inset(by: 2).trim(from: 0.75 * from, to: 0.75 * to).rotation(.degrees(135))
    }
}

/// A horizontal fader with the track's level lit up behind it.
struct Fader: View {
    var title: String
    var gain: Float
    var level: StereoLevel
    var onChange: (Float) -> Void
    var onEnd: () -> Void = {}

    @State private var start: Float?

    var body: some View {
        GeometryReader { geo in
            let cap: CGFloat = 16
            let travel = max(1, geo.size.width - cap)
            let position = FaderLaw.position(gain)
            ZStack(alignment: .leading) {
                VStack(spacing: 1) { bar(level.left); bar(level.right) }
                    .frame(height: 9)
                    .clipShape(.rect(cornerRadius: 2))
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [Color(white: 0.75), Color(white: 0.4)], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().fill(.black.opacity(0.7)).frame(width: 1.5))
                    .frame(width: cap, height: 20)
                    .shadow(radius: 1, y: 1)
                    .offset(x: CGFloat(position) * travel)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { onChange(1); onEnd() }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { drag in
                        let from = start ?? position
                        start = from
                        onChange(FaderLaw.gain(from + Float(drag.translation.width / travel)))
                    }
                    .onEnded { _ in start = nil; onEnd() }
            )
            .overlay(alignment: .top) {
                if start != nil {
                    Text("\(FaderLaw.label(gain)) dB").font(.caption2.monospacedDigit().bold()).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black, in: .capsule).fixedSize().offset(y: -14)
                }
            }
        }
        .frame(height: 30)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue("\(FaderLaw.label(gain)) decibels")
        .accessibilityAdjustableAction { way in
            onChange(FaderLaw.gain(FaderLaw.position(gain) + (way == .increment ? 0.05 : -0.05)))
            onEnd()
        }
    }

    private func bar(_ value: Float) -> some View { LevelBar(level: value) }
}

struct LevelBar: View {
    var level: Float

    var body: some View {
        GeometryReader { geo in
            let db = level > 0.001 ? 20 * log10(level) : -60
            let shown = CGFloat(min(max((db + 60) / 60, 0), 1))
            ZStack(alignment: .leading) {
                Theme.well
                LinearGradient(stops: [.init(color: Theme.green, location: 0), .init(color: Theme.green, location: 0.75),
                                       .init(color: Theme.amber, location: 0.88), .init(color: Theme.red, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(alignment: .leading) { Rectangle().frame(width: geo.size.width * shown) }
            }
        }
        .accessibilityHidden(true)
    }
}

struct LCD<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .foregroundStyle(Theme.amber)
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(Color(red: 0.09, green: 0.065, blue: 0.03), in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.black, lineWidth: 1.5))
    }
}

extension View {
    func problemAlert(_ problem: Binding<String?>) -> some View {
        alert("Something went wrong", isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK") {}
        } message: { Text(problem.wrappedValue ?? "") }
    }
}

func clock(_ frame: Int64) -> String {
    let total = max(0, Int(seconds(frames: frame)))
    return String(format: "%d:%02d", total / 60, total % 60)
}
