import SwiftUI
import WebKit

/// Keeps the single-key shortcuts working while you read. A click in an email's text gives it the
/// keyboard, so you can select and copy, and the list then hears no keys. This passes them on.
/// C, to write a new email, is here alone, since it works in the whole window.
struct MacPaneKeys: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    /// Whether the keyboard is with an email's text, or with nothing at all, as it is once the email
    /// that had it is gone. Never while you're typing somewhere, nor on a button or another list.
    static func reading(in window: NSWindow?) -> Bool {
        guard let window, let responder = window.firstResponder else { return false }
        if responder === window { return true }
        if let text = responder as? NSTextView { return !text.isEditable }
        var view = responder as? NSView
        while let here = view {
            if here is WKWebView { return true }
            view = here.superview
        }
        return false
    }

    /// Whether what you type goes into a text field or an email.
    static func typing(in window: NSWindow) -> Bool {
        (window.firstResponder as? NSText)?.isEditable == true
    }

    func makeNSView(context: Context) -> Listener { Listener() }

    func updateNSView(_ view: Listener, context: Context) {
        view.onKey = { characters, window in
            guard !ui.paletteOpen else { return false }
            if characters == "c", !ui.writing, !Self.typing(in: window) {
                ui.write(model: model)
                return true
            }
            guard ui.showsMail, Self.reading(in: window) else { return false }
            return ui.handleKey(characters, model: model) == .handled
        }
    }

    final class Listener: NSView {
        var onKey: (String, NSWindow) -> Bool = { _, _ in false }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.attachedSheet == nil, !event.isARepeat,
                      event.modifierFlags.isDisjoint(with: [.command, .option, .control]),
                      let characters = event.characters, self.onKey(characters, window) else { return event }
                return nil
            }
        }
    }
}
