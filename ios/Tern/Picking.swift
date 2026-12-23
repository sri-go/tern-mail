#if os(iOS)
import SwiftUI

/// Selecting several emails on the phone and acting on them together. It starts from the toolbar's
/// Select or by holding a row, and ends with an action, Cancel or another list.
@Observable
final class Picking {
    private(set) var on = false
    private(set) var ids: Set<String> = []

    /// The list's own edit mode, which draws the circles and takes the taps.
    var mode: Binding<EditMode> {
        Binding(get: { self.on ? .active : .inactive }, set: { $0.isEditing ? self.start() : self.stop() })
    }

    /// Only while selecting: a tap that opens an email mustn't select it too.
    var selection: Binding<Set<String>> {
        Binding(get: { self.ids }, set: { if self.on { self.ids = $0 } })
    }

    func start(with ids: Set<String> = []) {
        guard !on else { return }
        withAnimation(Motion.move) {
            self.ids = ids
            on = true
        }
    }

    func stop() {
        guard on else { return }
        withAnimation(Motion.move) {
            on = false
            ids = []
        }
    }

    func threads(in list: [ThreadSummary]) -> [ThreadSummary] { list.filter { ids.contains($0.id) } }

    func hasAll(of list: [ThreadSummary]) -> Bool { !list.isEmpty && list.allSatisfy { ids.contains($0.id) } }

    func toggleAll(_ list: [ThreadSummary]) { ids = hasAll(of: list) ? [] : Set(list.map(\.id)) }

    /// Lets go of emails that have left the list, so nothing out of sight is ever acted on.
    func keep(in list: [ThreadSummary]) {
        guard on else { return }
        if list.isEmpty { return stop() }
        let left = ids.intersection(list.map(\.id))
        if left != ids { ids = left }
    }

    var title: String { ids.isEmpty ? "Select Emails" : "\(ids.count) Selected" }
}

/// What the top of the screen holds while you select.
struct PickToolbar: ToolbarContent {
    let picking: Picking
    let threads: [ThreadSummary]

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(picking.hasAll(of: threads) ? "Deselect All" : "Select All") { picking.toggleAll(threads) }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                picking.stop()
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("Cancel")
        }
    }
}

/// What you can do with the selected emails, along the bottom while you select. The same choices as
/// the swipes, and as the Mac has for several emails.
struct PickBar: View {
    @Environment(AppModel.self) private var model
    let picking: Picking
    @State private var snoozing = false

    var body: some View {
        let threads = picking.threads(in: model.threads)
        let done = threads.doneChange, star = threads.starChange, read = threads.readChange
        HStack(spacing: 0) {
            button(done.action == .archive ? "Done" : "Inbox", icon: done.action == .archive ? "checkmark" : "tray.and.arrow.down") { act(done) }
            button(star.action == .star ? "Star" : "Unstar", icon: star.action == .star ? "star" : "star.slash") { act(star) }
            button("Snooze", icon: "clock") { snoozing = true }
                .confirmationDialog("Snooze until", isPresented: $snoozing, titleVisibility: .visible) {
                    ForEach(Snooze.options()) { option in
                        Button(option.label) { act(ThreadChange(action: .snooze(option.date), threads: threads)) }
                    }
                }
            Menu {
                CategoryChoices(current: model.category(of: threads)) { act(ThreadChange(action: $0, threads: threads)) }
            } label: {
                face("Category", icon: "tag")
            }
            .buttonStyle(PickBarButtonStyle())
            button(read.action == .read ? "Read" : "Unread", icon: read.action == .read ? "envelope.open" : "envelope.badge") { act(read) }
        }
        .padding(.horizontal, 8)
        .glassEffect(.regular, in: .capsule)
        .disabled(threads.isEmpty)
    }

    private func act(_ change: ThreadChange) {
        picking.stop()
        Task.immediate { await model.perform(change) }
    }

    private func button(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { face(title, icon: icon) }
            .buttonStyle(PickBarButtonStyle())
    }

    private func face(_ title: String, icon: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .frame(height: 20)
            Text(title)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .contentShape(.rect)
    }
}

/// Dims under the finger, and stays dim while nothing is selected.
private struct PickBarButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!enabled ? 0.35 : configuration.isPressed ? 0.5 : 1)
            .animation(Motion.easeOut(0.15), value: configuration.isPressed)
    }
}
#endif
