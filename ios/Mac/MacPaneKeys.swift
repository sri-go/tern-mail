import SwiftUI
import WebKit

/// Keeps the single-key shortcuts working wherever you last clicked. A click in an email's text gives
/// it the keyboard, so you can select and copy, and the list or the calendar then hears no keys. This
/// passes them on. C, Z and / work in the whole window, Review and the sidebar too.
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
        view.onKey = { event, window in
            guard !ui.paletteOpen, !Self.typing(in: window), let characters = event.characters else { return false }
            if !event.isARepeat, !ui.writing {
                if characters == "c" {
                    ui.write(model: model)
                    return true
                }
                // As ⌘F does.
                if characters == "/" {
                    ui.searchFocus += 1
                    return true
                }
                // Undoes whatever the undo bar is offering, as long as it's showing.
                if characters == "z", model.toast?.canUndo == true {
                    Task { await model.undoToast() }
                    return true
                }
                // Or the reply Today still offers to take back.
                if characters == "z", ui.sidebar == AppModel.todayPlace, let thread = model.lastHeldAnswer {
                    Task { await model.undoAnswer(to: thread) }
                    return true
                }
            }
            if ui.sidebar == "calendar" {
                return !ui.writing && !event.isARepeat && calendarKey(event, characters, reading: Self.reading(in: window))
            }
            return ui.takesMailKeys && Self.reading(in: window) && mailKey(event, characters)
        }
    }

    private func mailKey(_ event: NSEvent, _ characters: String) -> Bool {
        if event.specialKey == .upArrow || event.specialKey == .downArrow {
            // With ⇧ they select text.
            guard !event.modifierFlags.contains(.shift) else { return false }
            ui.step(event.specialKey == .downArrow ? 1 : -1, model: model)
            return true
        }
        return !event.isARepeat && ui.handleKey(characters, model: model) == .handled
    }

    /// The calendar's own keys, for after a click beside the week. The arrows only
    /// while nothing else that uses them, such as the sidebar, has the keyboard.
    private func calendarKey(_ event: NSEvent, _ characters: String, reading: Bool) -> Bool {
        guard !event.modifierFlags.contains(.shift) else { return false }
        let calendar = model.calendar
        if reading, event.specialKey == .leftArrow {
            calendar.move(weeks: -1)
        } else if reading, event.specialKey == .rightArrow {
            calendar.move(weeks: 1)
        } else if characters == "t" {
            calendar.pick(.now)
        } else if characters == "n", calendar.canAdd {
            calendar.plan()
        } else if characters == "\u{1B}" {
            calendar.selected = nil
        } else {
            return false
        }
        return true
    }

    final class Listener: NSView {
        var onKey: (NSEvent, NSWindow) -> Bool = { _, _ in false }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window, window.attachedSheet == nil,
                      event.modifierFlags.isDisjoint(with: [.command, .option, .control]),
                      self.onKey(event, window) else { return event }
                return nil
            }
        }
    }
}
