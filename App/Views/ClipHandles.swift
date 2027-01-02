import StudioCore
import SwiftUI

enum ClipPart { case body, start, end, fadeIn, fadeOut }

/// What you can grab on the selected clip: the clip itself, its two ends, and a dot for each fade.
/// It sits inside the scrolling timeline, so touches anywhere else still scroll.
struct ClipHandles: View {
    var clip: Clip
    var pointsPerSecond: CGFloat
    var height: CGFloat
    var active: ClipPart?
    var onTap: (_ x: CGFloat) -> Void
    var onBegin: (ClipPart) -> Void
    /// Distance from where the finger started, and where it is on the screen.
    var onMove: (CGSize, CGPoint) -> Void
    var onEnd: () -> Void
    /// VoiceOver's up and down.
    var onStep: (ClipPart, Int64) -> Void

    private func points(_ frames: Int64) -> CGFloat { CGFloat(seconds(frames: frames)) * pointsPerSecond }

    var body: some View {
        let width = max(points(clip.length), 3)
        // Short clips keep enough of a middle to hold.
        let inside = min(14, width / 4)
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: width, height: height)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { onTap($0.location.x) })
                .gesture(drag(.body))
                .accessibilityElement()
                .accessibilityLabel("Clip \(clip.name)")
                .accessibilityAdjustableAction { onStep(.body, $0 == .increment ? 1 : -1) }
            end(.start, "Clip start", hit: 12 + inside, x: -12, barX: 14)
            end(.end, "Clip end", hit: 12 + inside, x: width - inside, barX: inside - 6)
            if width >= 64 {
                dot(.fadeIn, "Fade in", x: min(max(points(clip.fadeIn), 9), width - 9), length: clip.fadeIn)
                dot(.fadeOut, "Fade out", x: width - min(max(points(clip.fadeOut), 9), width - 9), length: clip.fadeOut)
            }
        }
    }

    private func drag(_ part: ClipPart) -> ClipDrag {
        ClipDrag(onBegin: { onBegin(part) }, onMove: onMove, onEnd: onEnd)
    }

    private func end(_ part: ClipPart, _ name: String, hit: CGFloat, x: CGFloat, barX: CGFloat) -> some View {
        Capsule().fill(.white)
            .frame(width: 4, height: active == part ? 30 : 24)
            .shadow(color: .black.opacity(0.5), radius: 1.5)
            .offset(x: barX)
            .frame(width: hit, height: height - 20, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(drag(part))
            .offset(x: x, y: 20)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(clock(part == .start ? clip.start : clip.end, tenths: true))
            .accessibilityAdjustableAction { onStep(part, $0 == .increment ? 1 : -1) }
    }

    private func dot(_ part: ClipPart, _ name: String, x: CGFloat, length: Int64) -> some View {
        Circle().fill(.white)
            .overlay(Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1))
            .frame(width: active == part ? 13 : 10, height: active == part ? 13 : 10)
            .frame(width: 30, height: 22)
            .contentShape(Rectangle())
            .gesture(drag(part))
            .overlay(alignment: .bottom) {
                if active == part {
                    ValueTag(text: seconds(frames: length).formatted(.number.precision(.fractionLength(2))) + " s").offset(y: 42)
                }
            }
            .offset(x: x - 15, y: -2)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue("\(seconds(frames: length).formatted(.number.precision(.fractionLength(2)))) seconds")
            .accessibilityAdjustableAction { onStep(part, $0 == .increment ? 1 : -1) }
    }
}

/// Dragging part of a clip. Like `ControlDrag`, but it always follows the finger exactly.
struct ClipDrag: UIGestureRecognizerRepresentable {
    var onBegin: () -> Void
    var onMove: (CGSize, CGPoint) -> Void
    var onEnd: () -> Void

    func makeUIGestureRecognizer(context: Context) -> ControlDrag.Recognizer {
        let recognizer = ControlDrag.Recognizer()
        recognizer.leavesPinchesAlone = true
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: ControlDrag.Recognizer, context: Context) {
        switch recognizer.state {
        case .began: onBegin()
        case .changed: onMove(recognizer.total, recognizer.place)
        case .ended, .cancelled: onEnd()
        default: break
        }
    }
}
