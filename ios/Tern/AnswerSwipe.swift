#if os(iOS)
import SwiftUI

extension View {
    /// Swiping an open email to the right replies to it, and to the left forwards it.
    func swipeToAnswer(reply: @escaping () -> Void, forward: @escaping () -> Void) -> some View {
        modifier(AnswerSwipe(reply: reply, forward: forward))
    }
}

/// The email follows the finger, over an arrow that lights up once letting go will do it.
private struct AnswerSwipe: ViewModifier {
    let reply: () -> Void
    let forward: () -> Void
    /// How far the email is moved. More than zero is to the right.
    @State private var pull: CGFloat = 0
    @State private var ready = false
    /// Where the finger came down. The arrow goes there, as a long email's middle can be off the screen.
    @State private var touch: CGFloat = 0

    /// How far to pull it.
    private static let enough: CGFloat = 72
    private static let arrow: CGFloat = 40

    func body(content: Content) -> some View {
        content
            .offset(x: pull)
            .background { if pull != 0 { arrow } }
            .background(SwipeListener(began: { touch = $0 }, moved: move, ended: end))
            .sensoryFeedback(.impact(weight: .light), trigger: ready) { $1 }
    }

    private var arrow: some View {
        GeometryReader { area in
            let far = min(1, abs(pull) / Self.enough)
            // In the middle of the room the email leaves, which has its margin in it too.
            let middle = max(Self.arrow / 2 + 4, (abs(pull) + 12) / 2)
            Image(systemName: pull > 0 ? "arrowshape.turn.up.left.fill" : "arrowshape.turn.up.right.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(ready ? Color.white : .secondary)
                .frame(width: Self.arrow, height: Self.arrow)
                .background(ready ? Color.accentColor : Color(.tertiarySystemFill), in: .circle)
                .animation(Motion.quick, value: ready)
                .scaleEffect(0.6 + 0.4 * far)
                .opacity(far)
                .position(x: pull > 0 ? middle : area.size.width - middle,
                          y: min(max(touch, Self.arrow / 2), max(Self.arrow / 2, area.size.height - Self.arrow / 2)))
        }
        .accessibilityHidden(true)
    }

    private func move(_ x: CGFloat) {
        // Past the point where it counts, it gives less and less.
        let more = max(0, abs(x) - Self.enough)
        pull = (min(abs(x), Self.enough) + more * 0.3) * (x < 0 ? -1 : 1)
        if ready != (more > 0) { ready = more > 0 }
    }

    /// `speed` is how fast the finger was going when it let go.
    private func end(_ x: CGFloat, speed: CGFloat) {
        let onward = x < 0 ? -speed : speed
        // Far enough and not on its way back, or a quick flick that was heading well past there.
        let does = abs(x) > Self.enough ? onward > -200 : abs(x) > 30 && abs(x) + onward * 0.2 > Self.enough * 2
        let right = x > 0
        withAnimation(Motion.move) { pull = 0 }
        ready = false
        if does { right ? reply() : forward() }
    }
}

/// A sideways finger on the view this is behind. It listens on the scroll view around it, since a
/// gesture of SwiftUI's own would hold up scrolling and gets no touches that land on an HTML email.
private struct SwipeListener: UIViewRepresentable {
    /// How far down the view the finger is.
    let began: (CGFloat) -> Void
    /// How far it has gone, only ever the way it started.
    let moved: (CGFloat) -> Void
    /// The same, and how fast it was going.
    let ended: (CGFloat, _ speed: CGFloat) -> Void

    func makeUIView(context _: Context) -> Listener { Listener(self) }
    func updateUIView(_ view: Listener, context _: Context) { view.swipe = self }

    final class Listener: UIView, UIGestureRecognizerDelegate {
        var swipe: SwipeListener
        private let pan = UIPanGestureRecognizer()
        private var toRight = false

        init(_ swipe: SwipeListener) {
            self.swipe = swipe
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            pan.addTarget(self, action: #selector(panned))
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("Not from a storyboard") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            pan.view?.removeGestureRecognizer(pan)
            guard window != nil else { return }
            var above = superview
            while let view = above, !(view is UIScrollView) { above = view.superview }
            above?.addGestureRecognizer(pan)
        }

        @objc private func panned() {
            let x = pan.translation(in: nil).x
            let way = toRight ? max(0, x) : min(0, x)
            switch pan.state {
            case .began:
                toRight = pan.velocity(in: nil).x > 0
                // From here, so it doesn't jump by what it took to tell a swipe from a tap.
                pan.setTranslation(.zero, in: nil)
                swipe.began(pan.location(in: self).y)
            case .changed: swipe.moved(way)
            case .ended: swipe.ended(way, pan.velocity(in: nil).x)
            case .cancelled, .failed: swipe.ended(0, 0)
            default: break
            }
        }

        /// Only on this email, and not from the left edge, which goes back.
        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            bounds.contains(touch.location(in: self)) && touch.location(in: nil).x >= 24
        }

        override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard gesture === pan else { return super.gestureRecognizerShouldBegin(gesture) }
            let speed = pan.velocity(in: nil)
            return abs(speed.x) > abs(speed.y) * 1.5 && !onSomethingThatScrolls
        }

        /// The finger is on a part of the email that scrolls sideways itself, such as a wide table.
        private var onSomethingThatScrolls: Bool {
            guard let list = pan.view else { return false }
            var view = list.hitTest(pan.location(in: list), with: nil)
            while let part = view, part !== list {
                if let part = part as? UIScrollView, part.isScrollEnabled, part.contentSize.width > part.bounds.width + 1 { return true }
                view = part.superview
            }
            return false
        }

        /// iOS also goes back on a swipe that starts anywhere on the screen. On an email that one waits for this one.
        func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let list = pan.view, let above = other.view, above !== list, other is UIPanGestureRecognizer else { return false }
            return list.isDescendant(of: above)
        }
    }
}
#endif
