import SwiftUI

/// Emails from one sender that arrive close together fold into one row, drawn as a small stack of
/// paper: a run of orders, shipping notices or alerts takes one line instead of five.
enum MailStacks {
    /// How close together, in milliseconds, two threads from one sender must be to stack.
    static let window: Double = 24 * 60 * 60 * 1000

    /// The list as groups, in order: a thread on its own, or a run of threads next to each other
    /// from one sender, each within a day of the one before it.
    ///
    /// The list, its selection and every toolbar button ask for the same list's groups on each click, so the
    /// last answer is kept. Comparing a list with itself takes no time.
    static func group(_ threads: [ThreadSummary]) -> [[ThreadSummary]] {
        if threads == last.threads { return last.groups }
        last = (threads, grouping(threads))
        return last.groups
    }

    private static var last: (threads: [ThreadSummary], groups: [[ThreadSummary]]) = ([], [])

    private static func grouping(_ threads: [ThreadSummary]) -> [[ThreadSummary]] {
        var groups: [[ThreadSummary]] = []
        for thread in threads {
            if let previous = groups.last?.last, let key = key(thread), key == self.key(previous),
               abs(previous.lastMessageAt - thread.lastMessageAt) <= window {
                groups[groups.count - 1].append(thread)
            } else {
                groups.append([thread])
            }
        }
        return groups
    }

    /// A conversation of several emails, all from its one sender (a store's order updates,
    /// say). It can't open into rows of its own, but it draws as a stack like the others.
    static func oneSender(_ thread: ThreadSummary) -> Bool {
        thread.messageCount > 1 && thread.participants.count <= 1
    }

    private static func key(_ thread: ThreadSummary) -> String? {
        let email = thread.fromEmail.trimmingCharacters(in: .whitespaces).lowercased()
        return email.isEmpty ? nil : email
    }
}

extension MacUI {
    /// The folded stack whose row is this thread (the stack's newest email), if there is one.
    func foldedStack(at id: String?, in threads: [ThreadSummary]) -> [ThreadSummary]? {
        guard let id else { return nil }
        return MailStacks.group(threads).first { $0.count > 1 && $0[0].id == id && !openStacks.contains(id) }
    }

    /// The open stack that holds this thread, if there is one.
    func openStack(holding id: String?, in threads: [ThreadSummary]) -> [ThreadSummary]? {
        guard let id else { return nil }
        return MailStacks.group(threads).first { $0.count > 1 && openStacks.contains($0[0].id) && $0.contains { $0.id == id } }
    }

    /// The rows J, K and the arrows move through: a folded stack is one stop, its newest email. In an open
    /// conversation each email is a stop, "thread#message", newest first.
    func stops(_ threads: [ThreadSummary], model: AppModel? = nil) -> [String] {
        MailStacks.group(threads).flatMap { group -> [String] in
            if group.count > 1 { return openStacks.contains(group[0].id) ? group.map(\.id) : [group[0].id] }
            let id = group[0].id
            if MailStacks.oneSender(group[0]), openStacks.contains(id), let detail = model?.cachedDetail(id) {
                return detail.messages.reversed().map { "\(id)#\($0.id)" }
            }
            return [id]
        }
    }

    /// What a key acts on: everything selected, or the whole stack when its folded row is selected,
    /// else the one thread.
    func targets(_ thread: ThreadSummary, model: AppModel) -> [ThreadSummary] {
        if picked.contains(thread.id) { return pickedThreads(model) }
        if sidebar == AppModel.packagesPlace || sidebar == AppModel.todayPlace { return [thread] }
        return foldedStack(at: thread.id, in: visible(model)) ?? [thread]
    }

    /// What the toolbar acts on: the same as a key, so a folded stack goes as a whole.
    func openTargets(model: AppModel) -> [ThreadSummary] {
        openSummary(model: model).map { targets($0, model: model) } ?? []
    }

    /// Applies an action to several threads at once, moving the selection past them first.
    func act(_ action: @escaping (ThreadSummary) -> ThreadAction, on threads: [ThreadSummary], model: AppModel) {
        guard threads.count > 1 else {
            if let thread = threads.first { act(action(thread), on: thread, model: model) }
            return
        }
        let ids = Set(threads.map(\.id))
        let leaving = threads.filter { !model.stays(AppModel.predicted($0, action($0)), after: action($0), in: model.listMailbox) }
        if searchResults == nil, !leaving.isEmpty, let id = selectedThread, ids.contains(id) {
            // The next one down that stays, or the last one above when there's none.
            let all = stops(visible(model))
            let at = all.firstIndex(of: id) ?? 0
            selectedThread = all[at...].first { !ids.contains($0) } ?? all[..<at].last { !ids.contains($0) }
        }
        if searchResults != nil {
            picked = []
        } else if !leaving.isEmpty {
            picked.subtract(ids)
        }
        let bar = model.showPending(threads.first.map { action($0).doneText(for: threads.count) } ?? "Done")
        Task.immediate { await model.perform(action, on: threads, bar: bar) }
    }
}

/// A folded stack: the newest email's row on a card, with the edges of the others showing beneath.
struct MacStackRow: View {
    let threads: [ThreadSummary]

    var body: some View {
        MacThreadRow(thread: threads[0], stack: threads)
            .modifier(PaperStack(on: true))
            .accessibilityElement(children: .combine)
            .accessibilityHint("A stack of \(threads.count) emails. Press Return to open it.")
    }
}

/// Draws a row as the top sheet of a small pile of paper.
struct PaperStack: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on {
            content
                // The card stays white on a selected row, so its text mustn't turn white as other rows' does.
                .foregroundStyle(Color(nsColor: .labelColor))
                .environment(\.backgroundProminence, .standard)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.background, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                .background(alignment: .bottom) {
                    ZStack(alignment: .bottom) {
                        edge.padding(.horizontal, 12).offset(y: 8)
                        edge.padding(.horizontal, 6).offset(y: 4)
                    }
                }
                .padding(.bottom, 9)
        } else {
            content
        }
    }

    private var edge: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(.background)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            .frame(height: 20)
    }
}

/// The top of an open stack: who it's from, and a chevron that folds it back up, as Esc does.
struct MacStackHeader: View {
    @Environment(MacUI.self) private var ui
    let threads: [ThreadSummary]
    /// How many emails it holds, when that isn't one per thread (an open conversation).
    var count: Int? = nil

    var body: some View {
        Button {
            withAnimation(Motion.move) { _ = ui.openStacks.remove(threads[0].id) }
            ui.leaveWriting()
            ui.selectedThread = threads[0].id
            ui.focusedMessage = nil
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(threads[0].sender)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                Text("\(count ?? threads.count) emails")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("Fold")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false))
        .help("Fold this stack (Esc)")
        .selectionDisabled()
    }
}

/// An open conversation stack: its header, then one row per email, newest first. Picking a row
/// opens that email in the reading pane with the others folded.
struct MacConversationRows: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let thread: ThreadSummary
    @State private var detail: ThreadDetail?

    init(thread: ThreadSummary, cached: ThreadDetail?) {
        self.thread = thread
        _detail = State(initialValue: cached)
    }

    var body: some View {
        MacStackHeader(threads: [thread], count: detail?.messages.count ?? thread.messageCount)
            .task(id: thread.id) {
                if detail == nil { detail = await model.keptDetail(thread.id) }
                if let fresh = try? await model.detail(thread.id), fresh != detail {
                    detail = fresh
                }
            }
        if let detail {
            let newest = detail.messages.last?.id
            ForEach(detail.messages.reversed()) { message in
                let here = !ui.writing && ui.selectedThread == thread.id && (ui.focusedMessage ?? newest) == message.id
                // Selecting takes the whole conversation: that's what an action changes.
                let picked = ui.picking ? ui.picked.contains(thread.id) : here
                MacConversationMessageRow(message: message, picked: picked)
                    .onTapGesture {
                        let keys = MacUI.clickModifiers
                        if keys.contains(.shift) { return ui.extendPick(to: thread.id, model: model) }
                        if keys.contains(.command) { return ui.addPick(thread.id, model: model) }
                        ui.leaveWriting()
                        ui.picked = []
                        ui.selectedThread = thread.id
                        ui.focusedMessage = message.id
                    }
                    .selectionDisabled()
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
            }
        } else {
            LoadingIndicator()
                .frame(maxWidth: .infinity)
                .selectionDisabled()
        }
    }
}

/// One email of an open conversation, drawn like a thread row inside its stack.
struct MacConversationMessageRow: View {
    let message: Message
    let picked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(message.sender)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(Fmt.short(message.date))
                    .font(.caption)
                    .fixedSize()
                    .foregroundStyle(.secondary)
            }
            Text(message.subject.isEmpty ? "(no subject)" : message.subject)
                .lineLimit(1)
            Text(message.snippet)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(picked ? Color.accentColor.opacity(0.22) : .clear, in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Capsule().fill(Color(nsColor: .separatorColor)).frame(width: 2)
        }
    }
}
