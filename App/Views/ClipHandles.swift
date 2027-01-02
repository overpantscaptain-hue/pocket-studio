import StudioCore
import SwiftUI

enum ClipPart {
    case body, start, end, fadeIn, fadeOut

    /// How far outside the clip its ends can still be grabbed.
    static let reach: CGFloat = 12

    /// Where the fade dots sit, measured from the clip's left edge. Short clips have no room for them.
    static func dots(width: CGFloat, fadeIn: CGFloat, fadeOut: CGFloat) -> (fadeIn: CGFloat, fadeOut: CGFloat)? {
        guard width >= 64 else { return nil }
        return (min(max(fadeIn, 9), width - 9), width - min(max(fadeOut, 9), width - 9))
    }

    /// What a finger landing here means to grab. The point is measured from the clip's top left corner.
    init(at point: CGPoint, width: CGFloat, fadeIn: CGFloat, fadeOut: CGFloat) {
        if point.y < 24, let dots = Self.dots(width: width, fadeIn: fadeIn, fadeOut: fadeOut) {
            let a = abs(point.x - dots.fadeIn), b = abs(point.x - dots.fadeOut)
            if min(a, b) <= 17 { self = a <= b ? .fadeIn : .fadeOut; return }
        }
        // Short clips keep enough of a middle to hold.
        let inside = min(16, width / 4)
        self = point.x < inside ? .start : point.x > width - inside ? .end : .body
    }
}

/// The selected clip's handles. One touch area covers the clip and a little past each end;
/// touches anywhere else still scroll the song. Everything drawn on top is only for show.
struct ClipHandles: View {
    var clip: Clip
    var pointsPerSecond: CGFloat
    var height: CGFloat
    var active: ClipPart?
    /// Distance from the clip's left edge.
    var onTap: (CGFloat) -> Void
    /// Where the finger went down on the screen.
    var onBegin: (CGPoint) -> Void
    /// Distance from there, and where the finger is now.
    var onMove: (CGSize, CGPoint) -> Void
    var onEnd: () -> Void
    /// VoiceOver's up and down.
    var onStep: (ClipPart, Int64) -> Void

    private func points(_ frames: Int64) -> CGFloat { CGFloat(seconds(frames: frames)) * pointsPerSecond }

    var body: some View {
        let width = max(points(clip.length), 3), reach = ClipPart.reach
        ZStack(alignment: .topLeading) {
            Color.clear.frame(width: width + reach * 2, height: height)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { onTap($0.location.x - reach) })
                .gesture(ClipDrag(onBegin: onBegin, onMove: onMove, onEnd: onEnd))
                .accessibilityElement()
                .accessibilityLabel("Clip \(clip.name)")
                .accessibilityAdjustableAction { onStep(.body, $0 == .increment ? 1 : -1) }
            Group {
                edge(.start, "Clip start", at: clip.start).offset(x: reach + 1, y: 18)
                edge(.end, "Clip end", at: clip.end).offset(x: reach + width - 15, y: 18)
                if let dots = ClipPart.dots(width: width, fadeIn: points(clip.fadeIn), fadeOut: points(clip.fadeOut)) {
                    dot(.fadeIn, "Fade in", length: clip.fadeIn).offset(x: reach + dots.fadeIn - 10, y: -1)
                    dot(.fadeOut, "Fade out", length: clip.fadeOut).offset(x: reach + dots.fadeOut - 10, y: -1)
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func edge(_ part: ClipPart, _ name: String, at frame: Int64) -> some View {
        Capsule().fill(.white)
            .frame(width: 4, height: active == part ? 30 : 24)
            .shadow(color: .black.opacity(0.5), radius: 1.5)
            .padding(.horizontal, 2)
            .frame(width: 14, height: height - 18, alignment: part == .start ? .leading : .trailing)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(clock(frame, tenths: true))
            .accessibilityAdjustableAction { onStep(part, $0 == .increment ? 1 : -1) }
    }

    private func dot(_ part: ClipPart, _ name: String, length: Int64) -> some View {
        let long = seconds(frames: length).formatted(.number.precision(.fractionLength(2)))
        return Circle().fill(.white)
            .overlay(Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1))
            .frame(width: active == part ? 13 : 10, height: active == part ? 13 : 10)
            .frame(width: 20, height: 20)
            .overlay(alignment: .bottom) { if active == part { ValueTag(text: long + " s").offset(y: 42) } }
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue("\(long) seconds")
            .accessibilityAdjustableAction { onStep(part, $0 == .increment ? 1 : -1) }
    }
}

/// Dragging part of a clip. Like `ControlDrag`, but it always follows the finger exactly.
struct ClipDrag: UIGestureRecognizerRepresentable {
    var onBegin: (CGPoint) -> Void
    var onMove: (CGSize, CGPoint) -> Void
    var onEnd: () -> Void

    func makeUIGestureRecognizer(context: Context) -> ControlDrag.Recognizer {
        let recognizer = ControlDrag.Recognizer()
        recognizer.leavesPinchesAlone = true
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: ControlDrag.Recognizer, context: Context) {
        switch recognizer.state {
        case .began: onBegin(recognizer.start)
        case .changed: onMove(recognizer.total, recognizer.place)
        case .ended, .cancelled: onEnd()
        default: break
        }
    }
}
