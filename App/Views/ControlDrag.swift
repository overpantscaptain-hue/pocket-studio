import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// Dragging a fader or knob. It takes the touch within a few points, before the scrolling list around it
/// can, and reports movement from that moment on, so the control never lags behind and then jumps.
struct ControlDrag: UIGestureRecognizerRepresentable {
    enum Direction { case any, sideways, upAndDown }
    /// A fader leaves movement across it to the list it's in. A knob uses both.
    var direction = Direction.any
    var onBegin: () -> Void
    /// Points moved since the last call. Slow movement counts for less, for fine adjustments.
    var onMove: (CGSize) -> Void
    var onEnd: () -> Void

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        let recognizer = Recognizer()
        recognizer.direction = direction
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: Recognizer, context: Context) {
        switch recognizer.state {
        case .began: onBegin()
        case .changed: onMove(recognizer.step)
        // Also when interrupted, say by a phone call, so the next drag starts clean.
        case .ended, .cancelled: onEnd()
        default: break
        }
    }

    final class Recognizer: UIGestureRecognizer {
        var direction = Direction.any
        /// A second finger means you're zooming, not dragging.
        var leavesPinchesAlone = false
        private(set) var step = CGSize.zero
        /// Exact distance since the drag took hold, and where the finger is now.
        private(set) var total = CGSize.zero
        private(set) var place = CGPoint.zero
        /// Where it first touched.
        private(set) var start = CGPoint.zero
        private var last = CGPoint.zero
        private var lastTime: TimeInterval = 0
        private var speed: CGFloat = 0
        private weak var finger: UITouch?
        private let threshold: CGFloat = 3

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard finger == nil, let touch = touches.first else { touches.forEach { ignore($0, for: event) }; return }
            finger = touch
            last = touch.location(in: nil); start = last; lastTime = touch.timestamp; speed = 0
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let finger, touches.contains(finger) else { return }
            let now = finger.location(in: nil)
            let dx = now.x - last.x, dy = now.y - last.y
            if state == .possible {
                if leavesPinchesAlone, (event.allTouches?.count ?? 1) > 1 { state = .failed; return }
                guard max(abs(dx), abs(dy)) >= threshold else { return }
                if direction == .sideways, abs(dy) > abs(dx) { state = .failed; return }
                if direction == .upAndDown, abs(dx) > abs(dy) { state = .failed; return }
                last = now; lastTime = finger.timestamp; place = now
                state = .began
                return
            }
            let elapsed = max(finger.timestamp - lastTime, 0.001)
            speed += (hypot(dx, dy) / elapsed - speed) * 0.4
            // Half speed when creeping, one to one from a normal drag upward.
            let scale = min(max(0.5 + (speed - 40) / 320, 0.5), 1)
            step = CGSize(width: dx * scale, height: dy * scale)
            total.width += dx; total.height += dy; place = now
            last = now; lastTime = finger.timestamp
            state = .changed
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let finger, touches.contains(finger) else { return }
            state = state == .possible ? .failed : .ended
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let finger, touches.contains(finger) else { return }
            state = state == .possible ? .failed : .cancelled
        }

        override func reset() { super.reset(); finger = nil; step = .zero; total = .zero; speed = 0 }
    }
}

/// Where a control is during a drag, with a notch that catches it on the way past but never holds it at the start.
struct NotchedDrag {
    private(set) var position: CGFloat
    private let notch: CGFloat, width: CGFloat
    private var isArmed: Bool

    init(from position: CGFloat, notch: CGFloat, width: CGFloat) {
        self.position = position; self.notch = notch; self.width = width
        isArmed = abs(position - notch) > width
    }

    /// Everything runs from 0 to 1.
    mutating func move(by amount: CGFloat) -> CGFloat {
        position = min(max(position + amount, 0), 1)
        let isNear = abs(position - notch) <= width
        if !isNear { isArmed = true }
        return isNear && isArmed ? notch : position
    }
}
