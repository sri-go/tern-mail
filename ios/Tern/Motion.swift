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

    /// The phone's side menu. Under Reduce Motion it only fades.
    static var menu: Animation { reduced ? fade : .smooth(duration: 0.32) }

    // Packages and Travel (Belt.swift), where the motion is much of the point.

    /// The boxes or passes coming in from the side, one after another.
    static func arrive(_ i: Int) -> Animation? { reduced ? nil : .spring(duration: 0.55, bounce: 0.12).delay(Double(min(i, 3)) * 0.07) }
    /// A slip coming out from under its box or pass.
    static var feed: Animation { reduced ? fade : .smooth(duration: 0.5).delay(0.08) }
    /// The lines of the slip, printed one by one. It moves nothing, so Reduce Motion keeps it.
    static func print(_ i: Int) -> Animation { fade.delay(0.2 + Double(min(i, 8)) * 0.07) }
    /// A stamp coming down, fastest as it lands.
    static var stamp: Animation { reduced ? fade : .timingCurve(0.5, 0, 0.8, 0.4, duration: 0.24) }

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
    /// Off for one that has been picked up, which the pointer or finger still presses.
    var dims = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(shrinks && !reduceMotion && configuration.isPressed ? 0.97 : 1)
            .opacity(dims && configuration.isPressed ? 0.7 : 1)
            .animation(Motion.easeOut(configuration.isPressed ? 0.1 : 0.16), value: configuration.isPressed)
    }
}
