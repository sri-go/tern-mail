import SwiftUI

/// The right pane: a thread, and the toolbar that acts on it. This view and its toolbar don't read
/// which thread is open, only the views inside them do. Otherwise the window lays its whole toolbar
/// out again for every email, which takes longer than showing the email.
struct MacReadingPane: View {
    var body: some View {
        MacOpenThread()
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    DoneButton()
                    StarButton()
                    SnoozeButton()
                    CategoryButton()
                    ReplyButton(all: false)
                    ReplyButton(all: true)
                    WriteReplyButton()
                    ForwardButton()
                }
            }
    }
}

/// The scroll view stays too, with each thread placed in it at the top: a new one also makes the
/// window rebuild its toolbar.
///
/// The email on screen stays until the next one is drawn, which takes a moment for HTML. Without
/// that, every step through the list flashed an empty pane.
private struct MacOpenThread: View {
    /// A thread on screen, and the email picked in it.
    private struct Shown {
        var id: String
        var focused: String?
    }

    /// How far down the pane is scrolled. Kept outside the view's state, so scrolling redraws nothing.
    private final class Scrolled { var y: CGFloat = 0 }

    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @State private var shown: Shown?
    @State private var scrolled = Scrolled()
    /// How long the next email may take before its pane shows without it.
    private static let patience = Duration.milliseconds(600)

    var body: some View {
        if let id = ui.selectedThread {
            let leaving = shown.flatMap { $0.id == id ? nil : $0 }
            ScrollViewReader { scroller in
                ScrollView {
                    ZStack(alignment: .top) {
                        ForEach([leaving?.id, id].compactMap { $0 }, id: \.self) { thread in
                            let waiting = leaving != nil && thread == id
                            MacThreadPane(
                                threadId: thread, cached: model.cachedDetail(thread), scroller: scroller,
                                focused: thread == id ? ui.focusedMessage : leaving?.focused, waiting: waiting
                            ) {
                                if waiting { show(id) }
                            }
                            .id(thread)
                            // Out of sight but where it will be seen: WebKit only draws what's within view.
                            .offset(y: waiting ? scrolled.y : 0)
                            .opacity(waiting ? 0 : 1)
                            .allowsHitTesting(!waiting)
                            .accessibilityHidden(waiting)
                        }
                    }
                }
                // Room to scroll the end of an email, or the reply box, out from under a popped-out one.
                .contentMargins(.bottom, ui.docked ? ui.dockHeight : 0, for: .scrollContent)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { scrolled.y = $1 }
                .onChange(of: shown?.id) { scroller.scrollTo(id, anchor: .top) }
            }
            .onChange(of: ui.focusedMessage) {
                if leaving == nil { shown?.focused = ui.focusedMessage }
            }
            .task(id: id) {
                guard shown != nil else { return show(id) }
                try? await Task.sleep(for: Self.patience)
                if !Task.isCancelled { show(id) }
            }
            // One color behind the whole pane, the same white as light HTML mail.
            .background(.background)
        }
    }

    private func show(_ id: String) {
        guard ui.selectedThread == id, shown?.id != id else { return }
        shown = Shown(id: id, focused: ui.focusedMessage)
    }
}

private struct DoneButton: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        let threads = ui.openTargets(model: model)
        let away = !threads.isEmpty && !threads.contains(where: \.inInbox)
        Button {
            ui.done(threads, model: model)
        } label: {
            Label(away ? "Move to Inbox" : "Done", systemImage: away ? "tray.and.arrow.down" : "checkmark")
        }
        .help("Mark done (E)")
        .disabled(threads.isEmpty)
    }
}

private struct StarButton: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        let threads = ui.openTargets(model: model)
        let starred = !threads.isEmpty && threads.allSatisfy(\.starred)
        Button {
            ui.toggleStar(threads, model: model)
        } label: {
            Label(starred ? "Unstar" : "Star", systemImage: starred ? "star.fill" : "star")
        }
        .help("Star (S)")
        .disabled(threads.isEmpty)
    }
}

private struct SnoozeButton: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        Menu {
            ForEach(Snooze.options()) { option in
                Button(option.label) {
                    ui.act({ _ in .snooze(option.date) }, on: ui.openTargets(model: model), model: model)
                }
            }
        } label: {
            Label("Snooze", systemImage: "clock")
        }
        .help("Snooze (H)")
        .disabled(ui.openSummary(model: model) == nil)
    }
}

private struct CategoryButton: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        let threads = ui.openTargets(model: model)
        Menu {
            CategoryChoices(current: model.category(of: threads)) { action in
                ui.act({ _ in action }, on: ui.openTargets(model: model), model: model)
            }
        } label: {
            Label("Category", systemImage: "tag")
        }
        .help("Category (L)")
        .disabled(threads.isEmpty)
    }
}

private struct ReplyButton: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let all: Bool

    var body: some View {
        Button {
            if let id = ui.selectedThread { ui.reply(id, all: all, model: model) }
        } label: {
            Label(all ? "Reply All" : "Reply", systemImage: all ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left")
        }
        .help(all ? "Reply all (A)" : "Reply (R)")
    }
}

private struct WriteReplyButton: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        Button {
            if let id = ui.selectedThread { ui.writeReply(id, model: model) }
        } label: {
            Label("Write a Reply for Me", systemImage: "sparkles")
        }
        .help("Write a reply for me (D)")
    }
}

private struct ForwardButton: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        Button {
            if let id = ui.selectedThread { ui.forward(id, model: model) }
        } label: {
            Label("Forward", systemImage: "arrowshape.turn.up.right")
        }
        .help("Forward (F)")
    }
}

/// One thread, read as plain text, with any agent draft for it waiting on top.
private struct MacThreadPane: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let threadId: String
    let scroller: ScrollViewProxy
    /// The email picked in the list, in a conversation.
    let focused: String?
    /// Whether another thread is still on screen until this one is ready.
    let waiting: Bool
    let onReady: () -> Void
    @State private var detail: ThreadDetail?
    @State private var error: String?
    /// Emails you've opened or closed by hand; the rest follow `startsOpen`.
    @State private var opened: [String: Bool] = [:]
    /// The HTML emails that have been drawn.
    @State private var drawn: Set<String> = []

    /// `cached` is the thread as last fetched, shown at once while the fresh copy loads.
    init(threadId: String, cached: ThreadDetail?, scroller: ScrollViewProxy, focused: String?, waiting: Bool, onReady: @escaping () -> Void) {
        self.threadId = threadId
        self.scroller = scroller
        self.focused = focused
        self.waiting = waiting
        self.onReady = onReady
        _detail = State(initialValue: cached)
    }

    var body: some View {
        let summary = ui.summary(threadId, model: model)
        let drafts = model.drafts.filter { $0.threadId == threadId && $0.id != ui.inlineReply?.draftId && $0.id != ui.compose?.draftId }
        VStack(alignment: .leading, spacing: 16) {
            // The list already knows the subject, so it's up before the thread arrives.
            let subject = detail?.subject ?? summary?.subject ?? ""
            Text(subject.isEmpty ? "(no subject)" : subject)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
                .padding(.horizontal, 16)
            // So are its labels, so the email doesn't move down when they come.
            let names = (summary?.labels ?? detail?.labels ?? []).compactMap { ui.labelName($0) }
            if !names.isEmpty {
                LabelChips(names: names, limit: 6)
                    .padding(.horizontal, 16)
            }
            if let detail {
                ForEach(drafts) { draft in
                    MacDraftCard(draft: draft)
                        .padding(.horizontal, 16)
                }
                // Emails run the full width of the pane, with a line above each instead of a box around it.
                VStack(spacing: 0) {
                    ForEach(detail.messages) { message in
                        let many = detail.messages.count > 1
                        let open = opened[message.id] ?? startsOpen(message, in: detail)
                        VStack(spacing: 0) {
                            Divider()
                            // One row that grows and shrinks, with its two contents crossfading inside.
                            ZStack(alignment: .topLeading) {
                                if open {
                                    MacMessageCard(message: message, collapse: many ? { toggle(message, in: detail) } : nil)
                                        .environment(\.mailUnfolds, opened[message.id] == true)
                                        .environment(\.mailWaits, waiting)
                                        .environment(\.mailsDrawn, $drawn)
                                        .transition(.opacity)
                                } else {
                                    MacCollapsedMessage(message: message) { toggle(message, in: detail) }
                                        .transition(.opacity)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .clipped()
                        }
                        .id(message.id)
                    }
                }
                .transition(.opacity)
                if let reply = ui.inlineReply, reply.threadId == threadId {
                    MacInlineReply(writer: reply)
                        .padding(.horizontal, 16)
                        .id("reply")
                }
            } else if let error {
                ContentUnavailableView("Couldn't open this thread", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                LoadingIndicator()
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: ui.replyFocus) {
            scroller.scrollTo("reply", anchor: .bottom)
        }
        // Picking an email in an open conversation stack opens it here and folds the rest.
        .onChange(of: focused) {
            opened = [:]
            if let id = focused, !waiting {
                scroller.scrollTo(id, anchor: .top)
            }
        }
        .onChange(of: ready, initial: true) { if ready { onReady() } }
        .task(id: threadId) {
            // Marking it read is a round trip of its own; don't make the thread wait for it.
            if let summary, summary.unread {
                Task { await model.perform(.read, on: summary, quiet: true) }
            }
            if detail == nil { detail = await model.keptDetail(threadId) }
            do {
                let fresh = try await model.detail(threadId)
                if detail == nil {
                    withAnimation(waiting ? nil : Motion.fade) { detail = fresh }
                } else if detail != fresh {
                    detail = fresh
                }
            } catch {
                if detail == nil { self.error = error.localizedDescription }
            }
        }
    }
}

extension MacThreadPane {
    /// Whether everything that starts open is there to see.
    private var ready: Bool {
        guard let detail else { return error != nil }
        return detail.messages.allSatisfy { !$0.hasHTML || drawn.contains($0.id) || !(opened[$0.id] ?? startsOpen($0, in: detail)) }
    }

    /// In a conversation, only the newest email starts open, or the one picked in the list;
    /// the rest are a line each.
    fileprivate func startsOpen(_ message: Message, in detail: ThreadDetail) -> Bool {
        if detail.messages.count < 2 { return true }
        if let picked = focused, detail.messages.contains(where: { $0.id == picked }) { return message.id == picked }
        return message.id == detail.messages.last?.id
    }

    fileprivate func toggle(_ message: Message, in detail: ThreadDetail) {
        let open = opened[message.id] ?? startsOpen(message, in: detail)
        withAnimation(Motion.move) { opened[message.id] = !open }
    }
}

/// An older email in a conversation, folded to one line. Click it to read it.
struct MacCollapsedMessage: View {
    let message: Message
    let expand: () -> Void

    var body: some View {
        Button(action: expand) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(message.sender)
                    .font(.headline)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(message.snippet)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Fmt.short(message.date))
                    .font(.caption)
                    .fixedSize()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false))
        .help("Show this email")
    }
}

struct MacMessageCard: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let message: Message
    /// Folds the email back to one line; nil when it's the thread's only email.
    var collapse: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(message.sender)
                            .font(.headline)
                        Text(message.fromEmail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(message.fromEmail)
                    }
                    Spacer()
                    Text(Fmt.long(message.date))
                        .font(.caption)
                        .fixedSize()
                        .foregroundStyle(.secondary)
                    if let collapse {
                        Button(action: collapse) {
                            Image(systemName: "chevron.up")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(.rect)
                        }
                        .buttonStyle(PressStyle())
                        .help("Fold this email")
                        .accessibilityLabel("Fold this email")
                    }
                }
                // In a conversation, a click anywhere on the header folds the email, like the chevron.
                .contentShape(.rect)
                .onTapGesture { collapse?() }
                .contextMenu {
                    Button("Forward This Email") { ui.forward(message.threadId, messageId: message.id, model: model) }
                }
                if let recipients = message.recipients {
                    Text(recipients)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .onTapGesture { collapse?() }
                }
                if message.hasInvitation { InvitationCard(message: message) }
                if !message.hasHTML {
                    MessageBodyView(message: message)
                }
            }
            .padding(16)
            // HTML mail runs the full width of the pane, with no box of its own.
            if message.hasHTML {
                MessageBodyView(message: message, cornerRadius: 0)
            }
            if message.attachments?.isEmpty == false {
                AttachmentList(message: message)
                    .padding(16)
            }
            if let status = message.readStatus {
                Label(status.label, systemImage: status.opens > 0 ? "eye" : "eye.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(16)
            }
        }
    }
}

/// A reply Tern or an agent wrote, or one you left unfinished. It waits here until you send it, change it or throw it away.
struct MacDraftCard: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let draft: Draft
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(draft.isMine ? "Your draft" : "Draft, waiting for you", systemImage: draft.isMine ? "pencil" : "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            if !draft.reason.isEmpty {
                Text(draft.reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(draft.recipients)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(draft.content.attributed)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            DraftExtras(draft: draft)
            SendProblem(draft: draft)
            HStack {
                Button {
                    send()
                } label: {
                    BusyLabel(title: "Send", busy: sending)
                }
                .buttonStyle(.borderedProminent)
                .disabled(sending || !draft.hasRecipient)

                SendLaterMenu { send(at: $0) }
                    .menuStyle(.borderlessButton)
                    .disabled(sending || !draft.hasRecipient)

                Button("Edit") {
                    ui.compose = DraftWriter(ComposeContext(draft), model: model)
                }
                Spacer()
                Button("Discard", role: .destructive) {
                    Task { await model.discardDraft(draft.id) }
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(16)
        .background(Color.accentColor.opacity(0.07), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }

    private func send(at: Date? = nil) {
        sending = true
        Task {
            do {
                try await model.sendDraft(draft.id, at: at)
            } catch {
                model.showProblem(error.localizedDescription)
            }
            sending = false
        }
    }
}

/// The reply box under a thread: Return (or R, A) opens it, ⌘Return sends, Esc goes back to the list.
struct MacInlineReply: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Bindable var writer: DraftWriter
    @State private var control = RichTextControl()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(recipients)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            RichTextEditor(content: $writer.fields.content, control: control, onFiles: writer.attach, onEscape: ui.leaveReply)
                // A text view keeps 5 points clear on each side; the lines around it don't.
                .padding(.horizontal, -5)
                .frame(minHeight: 110, maxHeight: 360)
                .disabled(writer.sending)
            SignaturePreview(writer: writer)
            WriteForMe(writer: writer, keys: !ui.dockFocused)
            KeptHereNote(writer: writer)
            DraftFiles(writer: writer)
            if let error = writer.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack(spacing: 12) {
                Button {
                    send()
                } label: {
                    BusyLabel(title: "Send", busy: writer.sending)
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .keyboardShortcut(ui.dockFocused ? nil : .send)
                .disabled(!writer.canSend)
                .help("Send (⌘Return)")

                SendLaterMenu { send(at: $0) }
                    .menuStyle(.borderlessButton)
                    .disabled(!writer.canSend)

                MacAttachButton(writer: writer, keys: !ui.dockFocused)

                FormatMenu(control: control)
                    .menuStyle(.borderlessButton)

                Button(ui.inlineReplyAll ? "Reply to sender only" : "Reply all") {
                    if let id = writer.threadId { ui.reply(id, all: !ui.inlineReplyAll, model: model) }
                }
                .buttonStyle(.borderless)
                .lineLimit(1)

                Button("Open in full", systemImage: "arrow.up.left.and.arrow.down.right") {
                    // The same draft fills the pane, so nothing is saved twice.
                    ui.inlineReply = nil
                    ui.compose = writer
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Open in full, to change who it's to")

                // Only where there's room for it.
                ViewThatFits(in: .horizontal) {
                    Text("Esc to go back")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                    Color.clear.frame(width: 0, height: 1)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(16)
        .background(.background, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(control.focused ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor)))
        .macFileDrop(writer)
        .task(id: writer.id) { await writer.start() }
        // SwiftUI drops a focus change made while the box is still appearing, so wait a beat.
        .task(id: ui.replyFocus) {
            try? await Task.sleep(for: .milliseconds(60))
            if !ui.replyWaits { control.focus() }
        }
    }

    /// Shown in full: Send is right below.
    private var recipients: String {
        Recipients.line(to: writer.fields.to, cc: writer.fields.cc, bcc: writer.fields.bcc) ?? "Reply"
    }

    private func send(at: Date? = nil) {
        Task {
            guard await writer.send(at: at) else { return }
            // You may have moved to another thread, and started a reply there, while it sent.
            guard ui.inlineReply === writer else { return }
            ui.inlineReply = nil
            ui.listFocus += 1
        }
    }
}
