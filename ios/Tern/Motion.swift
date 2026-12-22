import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The app's animations, so everything moves alike: short springs without bounce, which start
/// fast and carry on from wherever they are when interrupted.
///
/// Moves made from the keyboard don't animate: opening ⌘K, a stack or the reply box, and stepping
/// through emails. They're made hundreds of times a day, where any motion reads as lag.
enum Motion {
    /// Things that move or change size: rows leaving, stacks opening, emails unfolding. Nil under
    /// Reduce Motion, so they change in place.
    static var move: Animation? { reduced ? nil : .smooth(duration: 0.25) }
    /// Small feedback: the tab underline, a star.
    static var quick: Animation? { reduced ? nil : .smooth(duration: 0.2) }
    /// Content appearing in place. It moves nothing, so Reduce Motion keeps it.
    static let fade = easeOut(0.2)
    /// One list turning to the next on the phone. Under Reduce Motion they only crossfade.
    static var page: Animation { reduced ? fade : .smooth(duration: 0.32) }
    /// The undo bar: a little slower than the rest, as it comes from off the edge.
    static var bar: Animation { reduced ? fade : .smooth(duration: 0.3) }

    /// How the undo bar comes and goes: up from the edge, or only fading under Reduce Motion.
    static func barTransition(reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    /// The one curve for anything that isn't a spring: most of the change comes at the start.
    static func easeOut(_ duration: Double) -> Animation { .timingCurve(0.23, 1, 0.32, 1, duration: duration) }

    private static var reduced: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }
}

/// A plain button that answers the press itself: it gives a little under the pointer or finger
/// and springs back on release. Wide rows only dim, since shrinking them shifts their text.
struct PressStyle: ButtonStyle {
    var shrinks = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(shrinks && !reduceMotion && configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(Motion.easeOut(configuration.isPressed ? 0.1 : 0.16), value: configuration.isPressed)
    }
}
