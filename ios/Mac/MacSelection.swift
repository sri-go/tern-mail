import SwiftUI

/// Selecting several emails and acting on them together. ⌘-click, ⇧-click, ⇧ with the arrows and
/// ⌘A work as in any Mac list; X selects the email you're on and ⇧J and ⇧K extend from it.
/// `picked` holds every selected thread, and is empty while you're just on one email.
extension MacUI {
    var picking: Bool { !picked.isEmpty }

    /// The keys held during the click being handled.
    static var clickModifiers: NSEvent.ModifierFlags { NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags }

    func pickedThreads(_ model: AppModel) -> [ThreadSummary] {
        picking ? visible(model).filter { picked.contains($0.id) } : []
    }

    /// One row of the list and the threads it stands for: all of them for a folded stack.
    private struct Row {
        let id: String
        let members: [String]
        /// An open conversation: rows of its own, which the list can't select.
        var custom = false
    }

    private func rows(_ threads: [ThreadSummary]) -> [Row] {
        MailStacks.group(threads).flatMap { group -> [Row] in
            guard openStacks.contains(group[0].id) else { return [Row(id: group[0].id, members: group.map(\.id))] }
            let conversation = group.count == 1 && MailStacks.oneSender(group[0])
            return group.map { Row(id: $0.id, members: [$0.id], custom: conversation) }
        }
    }

    /// The rows the list highlights: the ones a key would act on.
    func highlighted(in threads: [ThreadSummary]) -> Set<String> {
        // None while you're writing, so a click on the email you came from goes back to it.
        guard !writing else { return [] }
        guard picking else { return selectedThread.map { [$0] } ?? [] }
        return Set(rows(threads).filter { !picked.isDisjoint(with: $0.members) }.map(\.id))
    }

    /// Takes a new selection from the list, after a click or ⌘A.
    func highlight(_ new: Set<String>, in threads: [ThreadSummary]) {
        if writing, new.isEmpty { return }
        leaveWriting()
        guard new.count > 1 else {
            // Letting go of the last selected email keeps the one you're on open.
            if !new.isEmpty || !picking { selectedThread = new.first }
            picked = []
            return
        }
        let rows = rows(threads)
        let old = highlighted(in: threads)
        let wasPicking = picking
        let added = new.subtracting(old)
        let shift = MacUI.clickModifiers.contains(.shift)

        if rows.allSatisfy({ $0.custom || new.contains($0.id) }) {
            picked = Set(threads.map(\.id))
        } else {
            for row in rows {
                if !new.contains(row.id) {
                    picked.subtract(row.members)
                } else if !wasPicking || added.contains(row.id) {
                    picked.formUnion(row.members)
                }
            }
        }

        if shift {
            // The clicked end of the range is the one farthest from where it started.
            if !wasPicking || pickAnchor == nil { pickAnchor = selectedThread }
            let from = rows.firstIndex { $0.id == pickAnchor } ?? 0
            let end = rows.indices.filter { new.contains(rows[$0].id) }.max { abs($0 - from) < abs($1 - from) }
            if let end { selectedThread = rows[end].id }
        } else {
            if added.count == 1 {
                selectedThread = added.first
            } else if !(selectedThread.map(new.contains) ?? false) {
                selectedThread = rows.first { new.contains($0.id) }?.id
            }
            pickAnchor = selectedThread
        }
    }

    /// X: selects the email you're on along with the rest, or lets go of it.
    func togglePick(_ id: String? = nil, model: AppModel) {
        leaveWriting()
        guard let id = id ?? selectedThread, let row = rows(visible(model)).first(where: { $0.members.contains(id) }) else { return }
        if picked.isSuperset(of: row.members) {
            picked.subtract(row.members)
        } else {
            picked.formUnion(row.members)
        }
        pickAnchor = row.id
    }

    /// ⌘-click on a row the list can't select itself: adds it to the email you're on, or lets go of it.
    func addPick(_ id: String, model: AppModel) {
        if !picking, let here = selectedThread, here != id { togglePick(here, model: model) }
        togglePick(id, model: model)
        selectedThread = id
    }

    /// ⇧ with the arrows, J or K: grows the selection a row at a time, or shrinks it on the way back.
    func extendPick(_ delta: Int, model: AppModel) {
        let rows = rows(visible(model))
        guard let id = selectedThread, let at = rows.firstIndex(where: { $0.members.contains(id) }) else { return }
        extendPick(to: min(max(at + delta, 0), rows.count - 1), from: at, in: rows)
    }

    /// ⇧-click on a row the list can't select itself.
    func extendPick(to id: String, model: AppModel) {
        let rows = rows(visible(model))
        guard let to = rows.firstIndex(where: { $0.members.contains(id) }) else { return }
        extendPick(to: to, from: rows.firstIndex { $0.members.contains(selectedThread ?? "") } ?? to, in: rows)
    }

    private func extendPick(to: Int, from at: Int, in rows: [Row]) {
        leaveWriting()
        if picked.isDisjoint(with: rows[at].members) { pickAnchor = rows[at].id }
        let anchor = rows.firstIndex { $0.id == pickAnchor } ?? at
        var next = picked
        for row in rows[min(anchor, at)...max(anchor, at)] { next.subtract(row.members) }
        for row in rows[min(anchor, to)...max(anchor, to)] { next.formUnion(row.members) }
        picked = next
        selectedThread = rows[to].id
        steps += 1
    }

    func pickAll(model: AppModel) {
        leaveWriting()
        picked = Set(visible(model).map(\.id))
        pickAnchor = selectedThread
    }

    /// Lets go of threads that have left the list, so nothing out of sight is ever acted on.
    func keepPicked(in threads: [ThreadSummary]) {
        guard picking else { return }
        let left = picked.intersection(threads.map(\.id))
        if left != picked { picked = left }
    }

    // ---------- acting on them ----------

    func done(_ threads: [ThreadSummary], model: AppModel) { act(threads.doneChange, model: model) }
    func toggleStar(_ threads: [ThreadSummary], model: AppModel) { act(threads.starChange, model: model) }
    func toggleRead(_ threads: [ThreadSummary], model: AppModel) { act(threads.readChange, model: model) }

    private func act(_ change: ThreadChange, model: AppModel) {
        act({ _ in change.action }, on: change.threads, model: model)
    }
}

/// Takes the reading pane's place while several emails are selected: how many, and what you can
/// do with them all.
struct MacPickedPane: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        let threads = ui.pickedThreads(model)
        let inInbox = threads.contains(where: \.inInbox)
        let starred = threads.allSatisfy(\.starred)
        let unread = threads.contains(where: \.unread)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(threads.count) selected")
                    .bigTitle()
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(threads.count)))
                Text(senders(threads))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(.horizontal, MacReadingPane.side)
            .padding(.top, 58)
            .padding(.bottom, 22)
            Rule()
            VStack(spacing: 0) {
                button(inInbox ? "Mark Done" : "Move to Inbox", icon: inInbox ? "checkmark" : "tray.and.arrow.down", key: "E") {
                    ui.done(threads, model: model)
                }
                button(starred ? "Unstar" : "Star", icon: starred ? "star.slash" : "star", key: "S") {
                    ui.toggleStar(threads, model: model)
                }
                button("Snooze…", icon: "clock", key: "H") { ui.snoozing = threads.first }
                button("Category…", icon: "tag", key: "L") { ui.filing = threads.first }
                button(unread ? "Mark Read" : "Mark Unread", icon: unread ? "envelope.open" : "envelope.badge", key: "U") {
                    ui.toggleRead(threads, model: model)
                }
                Rule().padding(.vertical, 8)
                button("Clear Selection", icon: "xmark", key: "Esc") { ui.picked = [] }
            }
            .padding(.vertical, 8)
        }
        .font(.system(size: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.paper)
    }

    private func button(_ title: String, icon: String, key: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            ui.listFocus += 1
        } label: {
            HStack(spacing: 10) {
                LineIcon(icon)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                Text(title)
                Spacer(minLength: 8)
                Text(key)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(.rect)
        }
        .buttonStyle(MacPickedButtonStyle())
    }

    /// "Maya Brooks, Skyway Air and 3 others", so a look is enough to check the selection.
    private func senders(_ threads: [ThreadSummary]) -> String {
        var names: [String] = []
        for thread in threads where !names.contains(thread.sender) { names.append(thread.sender) }
        guard names.count > 3 else { return names.formatted(.list(type: .and)) }
        return "\(names[0]), \(names[1]) and \(names.count - 2) others"
    }
}

/// A row that lights up under the pointer, like a menu's.
private struct MacPickedButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.07 : 0), in: .rect)
            .onHover { hovering = $0 }
    }
}
