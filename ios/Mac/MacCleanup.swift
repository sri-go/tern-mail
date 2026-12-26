import SwiftUI

// Clean Up in the window: the senders in the middle column, and the one you're on beside it with their
// emails and what to do about them.

struct MacCleanupList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @FocusState private var focused: Bool

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                CleanupList(desk: ui.cleanupDesk, selected: ui.writing ? nil : ui.openSender(model)?.id) { sender in
                    focused = true
                    ui.show(sender)
                }
                .padding(.bottom, 20)
            }
            .onChange(of: ui.steps) {
                if let id = ui.openSender(model)?.id { withAnimation(Motion.move) { scroller.scrollTo(id) } }
            }
        }
        .background(Color.paper)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            ui.step(press.key == .downArrow ? 1 : -1, model: model)
            return .handled
        }
        // Only these two: nothing typed may decide about a sender.
        .onKeyPress(keys: ["j", "k"], phases: [.down, .repeat]) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            ui.step(press.key == "j" ? 1 : -1, model: model)
            return .handled
        }
        .onChange(of: ui.listFocus) { focused = true }
        .modifier(CleanupLoading(desk: ui.cleanupDesk) { ui.show($0) })
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            if !ui.writing, !ui.paletteOpen { focused = true }
        }
    }
}

/// The sender you're on, or one of their emails.
struct MacCleanupPane: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        if let sender = ui.openSender(model) {
            if let thread = ui.senderEmail {
                CleanupEmailView(thread: thread)
                    .padding(.horizontal, MacReadingPane.side - Look.margin)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        HStack {
                            IconButton("chevron.left", "Back") { ui.senderEmail = nil }
                                .keyboardShortcut(.cancelAction)
                                .help("Back to \(sender.title) (Esc)")
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, MacReadingPane.side - 5)
                        .padding(.top, 20)
                        .background(Color.paper)
                    }
                    .id(thread.id)
            } else {
                CleanupMailView(opened: sender, desk: ui.cleanupDesk) { ui.senderEmail = $0 }
                    .safeAreaInset(edge: .top, spacing: 0) { Color.paper.frame(height: 34) }
                    .id(sender.id)
            }
        } else {
            Color.clear
        }
    }
}

extension MacUI {
    /// The sender beside the list: the one you picked, or the first until you do.
    func openSender(_ model: AppModel) -> CleanupSender? {
        guard let cleanup = model.cleanup else { return nil }
        return (cleanup.suggestions + cleanup.decided).first { $0.id == selectedSender } ?? cleanupDesk.listed(cleanup).first
    }

    func show(_ sender: CleanupSender) {
        leaveWriting()
        senderEmail = nil
        selectedSender = sender.id
    }

    func stepSender(_ delta: Int, model: AppModel) {
        guard let cleanup = model.cleanup else { return }
        let list = cleanupDesk.listed(cleanup)
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.id == openSender(model)?.id } ?? -delta
        show(list[min(max(i + delta, 0), list.count - 1)])
        steps += 1
    }
}
