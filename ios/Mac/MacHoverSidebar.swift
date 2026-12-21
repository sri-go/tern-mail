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
            HoverArea(sidebarHidden: ui.columns != .all, onChange: hover)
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
        withAnimation(Motion.quick) { shown = visible }
    }
}

/// Reports the pointer coming and going, and lets every click through to what's under it.
///
/// It also turns off macOS's own version of this. That one widens the split view under the pointer
/// after a second, and through `columnVisibility` leaves the sidebar open for good.
private struct HoverArea: NSViewRepresentable {
    let sidebarHidden: Bool
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) {
        view.onChange = onChange
        view.sidebarHidden = sidebarHidden
        // After SwiftUI has finished with the split view in this update.
        Task { view.holdSidebar() }
    }

    final class Area: NSView {
        var onChange: (Bool) -> Void = { _ in }
        var sidebarHidden = false
        private weak var sidebar: NSSplitViewItem?
        private var watch: NSKeyValueObservation?
        private let variant = UserDefaults.standard.string(forKey: "variant") ?? ""

        override init(frame: NSRect) {
            super.init(frame: frame)
            // Not only in the key window: a dialog over the window would hide the pointer leaving.
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) {
            holdSidebar()
            report()
        }
        override func mouseExited(with event: NSEvent) { report() }

        /// macOS opens a hidden sidebar at the edge only if you could collapse it again. ⌘B and the
        /// toolbar button open it either way.
        func holdSidebar() {
            if sidebar == nil, let content = window?.contentView {
                sidebar = Self.sidebar(in: content)
                NSLog("DBG looked, found \(sidebar != nil)")
                if variant.contains("kvo") {
                    watch = sidebar?.observe(\.canCollapse) { [weak self] item, _ in
                        NSLog("DBG canCollapse now \(item.canCollapse)")
                        MainActor.assumeIsolated { self?.holdSidebar() }
                    }
                }
            }
            guard let sidebar, sidebar.canCollapse == sidebarHidden else { return }
            NSLog("DBG set canCollapse \(!sidebarHidden)")
            sidebar.canCollapse = !sidebarHidden
        }

        private static func sidebar(in view: NSView) -> NSSplitViewItem? {
            if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController,
               let item = controller.splitViewItems.first(where: { $0.behavior == .sidebar }) { return item }
            return view.subviews.lazy.compactMap { sidebar(in: $0) }.first
        }

        // Resizing the area sends stray events, so go by where the pointer is.
        private func report() {
            guard let window else { return }
            onChange(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
        }
    }
}
