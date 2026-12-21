import SwiftUI

/// The app's animations, so everything moves alike. Springs without bounce, as the system's own
/// lists and windows use: they start fast, settle softly, and carry on from wherever they are when
/// interrupted.
enum Motion {
    /// Things that move or change size: rows leaving, stacks opening, cards growing.
    static let move = Animation.smooth(duration: 0.3)
    /// Small, frequent feedback: the tab underline, ⌘K, a star.
    static let quick = Animation.smooth(duration: 0.2)
    /// Content appearing in place.
    static let fade = Animation.easeOut(duration: 0.15)

    /// How the undo bar comes and goes: up from the edge, or only fading under Reduce Motion.
    static func bar(reduced: Bool) -> AnyTransition {
        reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }
}
