#if os(iOS)
import SwiftUI

extension View {
    /// Swiping a row to the right is Done, and to the left asks until when to snooze it. The rest of what you can do
    /// is in the menu that holding it opens.
    func swipeRow(enabled: Bool, leaves: Bool, done: @escaping () async -> Void, snooze: @escaping () -> Void) -> some View {
        modifier(RowSwipe(enabled: enabled, leaves: leaves, done: done, snooze: snooze))
    }
}

/// The row follows the finger, over a slab with what letting go will do. The slab fills once it counts, and the
/// check or the clock draws itself as you pull.
private struct RowSwipe: ViewModifier {
    let enabled: Bool
    /// Done takes it off this list, so it carries on off the edge instead of coming back.
    let leaves: Bool
    let done: () async -> Void
    let snooze: () -> Void
    @State private var pull: CGFloat = 0
    @State private var width: CGFloat = 390
    @State private var gone = false

    private static let enough: CGFloat = 88
    private var counts: Bool { abs(pull) >= Self.enough }

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.paper)
            .overlay(alignment: pull > 0 ? .leading : .trailing) {
                if pull != 0 {
                    // The edge of the row, once it's off the edge of the screen.
                    Rectangle().fill(Color.line).frame(width: Look.line).offset(x: pull > 0 ? -Look.line : Look.line)
                }
            }
            .offset(x: pull)
            .background { if pull != 0 { slab } }
            .background { if enabled { SwipeListener(began: { _ in }, moved: move, ended: end) } }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .clipped()
            .sensoryFeedback(.impact(weight: .light), trigger: counts) { $1 && !gone }
            .accessibilityAction(named: "Done") { Task { await done() } }
            .accessibilityAction(named: "Snooze", snooze)
    }

    private var slab: some View {
        let far = min(1, abs(pull) / Self.enough)
        let drawn = min(max((far - 0.2) / 0.8, 0), 1)
        return Rectangle()
            .fill(counts ? Color.block : Color.paper)
            .overlay(alignment: pull > 0 ? .leading : .trailing) {
                Group {
                    if pull > 0 {
                        Check()
                            .trim(from: 0, to: drawn)
                            .stroke(style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
                    } else {
                        ZStack {
                            Circle().inset(by: 5.3).stroke(style: StrokeStyle(lineWidth: 2.6))
                            Hands(turn: 1 - drawn).stroke(style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                        }
                        .opacity(drawn)
                    }
                }
                .frame(width: 32, height: 32)
                .foregroundStyle(counts ? Color.onBlock : Color.ink)
                .padding(.horizontal, 28)
            }
            .accessibilityHidden(true)
    }

    private func move(_ x: CGFloat) {
        guard !gone else { return }
        pull = x
    }

    private func end(_ x: CGFloat, speed: CGFloat) {
        guard !gone else { return }
        let onward = x < 0 ? -speed : speed
        // Far enough and not on its way back, or a quick flick that was heading well past there.
        let does = abs(x) >= Self.enough ? onward > -200 : abs(x) > 30 && abs(x) + onward * 0.2 > Self.enough * 1.8
        guard does, x > 0, leaves else {
            withAnimation(Motion.move) { pull = 0 }
            if does { if x > 0 { Task { await done() } } else { snooze() } }
            return
        }
        gone = true
        withAnimation(Motion.move) { pull = width + 8 }
        Task {
            // Off the edge first, and then the rows close over where it was.
            try? await Task.sleep(for: .milliseconds(130))
            await done()
            // Still here if the server refused, or it came back.
            try? await Task.sleep(for: .milliseconds(500))
            gone = false
            withAnimation(Motion.move) { pull = 0 }
        }
    }
}

private struct Check: Shape {
    func path(in rect: CGRect) -> Path {
        let u = rect.width / 24
        return Path { $0.addLines([CGPoint(x: 5 * u, y: 12.7 * u), CGPoint(x: 9.7 * u, y: 17.3 * u), CGPoint(x: 19 * u, y: 7.3 * u)]) }
    }
}

/// The clock's hands. The long one stands still while the other turns to its place.
private struct Hands: Shape {
    let turn: CGFloat

    func path(in rect: CGRect) -> Path {
        let u = rect.width / 24, middle = CGPoint(x: rect.midX, y: rect.midY)
        let at = atan2(2.0, 3.0) - turn * 5.2
        return Path {
            $0.move(to: CGPoint(x: middle.x, y: 7.6 * u))
            $0.addLine(to: middle)
            $0.addLine(to: CGPoint(x: middle.x + cos(at) * 3.6 * u, y: middle.y + sin(at) * 3.6 * u))
        }
    }
}
#endif
