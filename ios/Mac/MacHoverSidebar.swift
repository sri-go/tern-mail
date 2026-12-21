import SwiftUI

/// With the sidebar hidden, resting the pointer on the window's left edge slides it out over the
/// mail list, and moving away puts it back. The columns under it don't move. ⌘B still keeps the
/// sidebar open, and then this does nothing.
struct MacHoverSidebar: View {
    @Environment(MacUI.self) private var ui
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var windowActive
    @State private var shown = false
    /// The show or hide that's waiting out its delay.
    @State private var pending: Task<Void, Never>?
    @FocusState private var focused: Bool

    private static let width: CGFloat = 220
    private static let edge: CGFloat = 14

    private var available: Bool {
        windowActive && ui.columns != .all && !ui.paletteOpen && ui.compose == nil && ui.snoozing == nil
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Wider than the panel while it's out, so grazing its border doesn't close it.
            HoverArea(onChange: hover)
                .frame(width: shown ? Self.width + 28 : Self.edge)
            if shown {
                panel.transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
            }
        }
        .onChange(of: available) {
            if !available {
                pending?.cancel()
                show(false)
            }
        }
    }

    private var panel: some View {
        MacSidebar()
            .scrollContentBackground(.hidden)
            .focused($focused)
            // A click here takes the keys; hand them back so E, S, J and K keep working on the mail.
            .onChange(of: focused) { if focused { ui.listFocus += 1 } }
            .frame(width: Self.width)
            .clipShape(.rect(cornerRadius: 12))
            .background(Color(nsColor: .windowBackgroundColor).shadow(.drop(color: .black.opacity(0.25), radius: 14, y: 4)), in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator, lineWidth: 0.5))
            .padding(8)
    }

    /// Waits a moment both ways: passing over the edge shouldn't open it, nor a slip close it.
    private func hover(_ inside: Bool) {
        NSLog("DBG hover inside=\(inside) shown=\(shown) available=\(available) active=\(windowActive) columns=\(ui.columns)")
        pending?.cancel()
        guard inside != shown else { return }
        pending = Task {
            try? await Task.sleep(for: .milliseconds(inside ? 120 : 250))
            guard !Task.isCancelled else { return }
            // A held button means the window is being resized from this edge.
            if inside, !available || NSEvent.pressedMouseButtons != 0 { return }
            show(inside)
        }
    }

    private func show(_ visible: Bool) {
        NSLog("DBG show \(visible)")
        withAnimation(.smooth(duration: 0.2)) { shown = visible }
    }
}

/// Reports the pointer coming and going, and lets every click through to what's under it.
private struct HoverArea: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) { view.onChange = onChange }

    final class Area: NSView {
        var onChange: (Bool) -> Void = { _ in }

        override init(frame: NSRect) {
            super.init(frame: frame)
            // Not only in the key window: a dialog over the window would hide the pointer leaving.
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { report() }
        override func mouseExited(with event: NSEvent) { report() }

        // Resizing the area sends stray events, so go by where the pointer is.
        private func report() {
            guard let window else { return }
            onChange(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
        }
    }
}
