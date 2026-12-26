import SwiftUI

/// The right pane: a thread, under the row of icons that act on it. This view and its row don't read
/// which thread is open, only the views inside them do, so going to the next email redraws little.
struct MacReadingPane: View {
    /// How far everything in it is from its edges.
    static let side: CGFloat = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                DoneButton()
                StarButton()
                SnoozeButton()
                CategoryButton()
                Color.clear.frame(width: 16, height: 1)
                ReplyButton(all: false)
                ReplyButton(all: true)
                WriteReplyButton()
                ForwardButton()
                Spacer(minLength: 0)
                DraftButton()
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(IconButtonStyle(side: 34))
            .padding(.horizontal, Self.side - 7)
            .padding(.top, 24)
            .padding(.bottom, 6)
            MacOpenThread()
        }
        .background(Color.paper)
    }
}

/// Goes down to the reply that waits for you under the email, which a long email hides.
private struct DraftButton: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        if let id = ui.selectedThread, ui.waitingDrafts(in: id, model: model).contains(where: { !$0.isMine }) {
            Button { ui.draftFocus += 1 } label: {
                // Without the word where there's no room for it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        LineIcon("needs", size: 16).foregroundStyle(Color.needsYou)
                        Text("Draft").fixedSize()
                    }
                    LineIcon("needs", size: 16).foregroundStyle(Color.needsYou)
                }
            }
            .buttonStyle(.quiet)
            .accessibilityLabel("Draft")
            .help("Go to the draft reply under the email")
        }
    }
}

private extension MacUI {
    /// The drafts shown under a thread: all but the ones being written.
    func waitingDrafts(in thread: String, model: AppModel) -> [Draft] {
        model.drafts.filter { $0.threadId == thread && $0.id != inlineReply?.draftId && $0.id != compose?.draftId }
    }
}

/// The scroll view stays too, with each thread placed in it at the top.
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
            .scrollEdgeEffectHidden(true, for: .all)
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
            Label(away ? "Move to Inbox" : "Done", icon: away ? "tray.and.arrow.down" : "checkmark")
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
            Label(starred ? "Unstar" : "Star", icon: starred ? "star.fill" : "star")
                .foregroundStyle(starred ? Color.sand : Color.ink)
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
            Label("Snooze", icon: "clock")
        }
        .fixedSize()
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
            Label("Category", icon: "tag")
        }
        .fixedSize()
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
            Label(all ? "Reply All" : "Reply", icon: all ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left")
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
            Label("Write a Reply for Me", icon: "sparkles")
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
            Label("Forward", icon: "arrowshape.turn.up.right")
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
        let drafts = ui.waitingDrafts(in: threadId, model: model)
        VStack(alignment: .leading, spacing: 14) {
            // The list already knows the subject, so it's up before the thread arrives.
            let subject = detail?.subject ?? summary?.subject ?? ""
            Text(subject.isEmpty ? "(no subject)" : subject)
                .bigTitle(TypeSize.subject)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, MacReadingPane.side)
            // So are its labels, so the email doesn't move down when they come.
            let names = (summary?.labels ?? detail?.labels ?? []).compactMap { ui.labelName($0) }
            if !names.isEmpty {
                LabelChips(names: names, limit: 6)
                    .padding(.horizontal, MacReadingPane.side)
            }
            if let detail {
                // Emails run the full width of the pane, with a line between them.
                VStack(spacing: 0) {
                    ForEach(detail.messages) { message in
                        let many = detail.messages.count > 1
                        let open = opened[message.id] ?? startsOpen(message, in: detail)
                        VStack(spacing: 0) {
                            if message.id != detail.messages.first?.id { Rule() }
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
                VStack(spacing: 0) {
                    ForEach(drafts) { draft in
                        Rule()
                        MacDraftCard(draft: draft)
                            .id("draft \(draft.id)")
                    }
                }
                if let reply = ui.inlineReply, reply.threadId == threadId {
                    MacInlineReply(writer: reply)
                        .padding(.horizontal, MacReadingPane.side)
                        .id("reply")
                }
            } else if let error {
                EmptyNote("Couldn't open this thread", error)
            } else {
                LoadingIndicator()
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: ui.draftFocus) {
            guard !waiting, let draft = drafts.first(where: { !$0.isMine }) else { return }
            withAnimation(Motion.move) { scroller.scrollTo("draft \(draft.id)", anchor: .center) }
        }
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
            HStack(spacing: 10) {
                Text(message.sender)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(message.snippet)
                    .foregroundStyle(.softer)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(Fmt.short(message.date))
                    .fixedSize()
                    .foregroundStyle(.softer)
                LineIcon("chevron.down", size: 16)
            }
            .font(.tern(size: 14))
            .padding(.horizontal, MacReadingPane.side)
            .padding(.vertical, 16)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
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
                        Text(message.fromEmail)
                            .font(.tern(size: 12))
                            .foregroundStyle(.softer)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(message.fromEmail)
                    }
                    Spacer()
                    Text(Fmt.long(message.date))
                        .fixedSize()
                        .foregroundStyle(.softer)
                    if let collapse {
                        Button(action: collapse) {
                            LineIcon("chevron.up", size: 16)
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
                        .font(.tern(size: 12))
                        .foregroundStyle(.softer)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .onTapGesture { collapse?() }
                }
                if message.hasInvitation { InvitationCard(message: message) }
                if !message.hasHTML {
                    MessageBodyView(message: message)
                        .padding(.top, 14)
                }
            }
            .font(.tern(size: 14))
            .padding(.horizontal, MacReadingPane.side)
            .padding(.vertical, 18)
            // HTML mail runs the full width of the pane, with no box of its own.
            if message.hasHTML {
                MessageBodyView(message: message)
            }
            if message.attachments?.isEmpty == false {
                AttachmentList(message: message)
                    .padding(.horizontal, MacReadingPane.side)
                    .padding(.vertical, 16)
            }
            if let status = message.readStatus {
                Label(status.label, icon: status.opens > 0 ? "eye" : "eye.slash")
                    .font(.tern(size: 12))
                    .foregroundStyle(.softer)
                    .padding(.horizontal, MacReadingPane.side)
                    .padding(.vertical, 16)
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
            HStack(spacing: 12) {
                // Only what an agent wrote waits for you to check it.
                if draft.isMine {
                    LineIcon("pencil", size: 18)
                } else {
                    LineIcon("needs", size: 18).foregroundStyle(Color.needsYou)
                }
                Text(draft.isMine ? "Your draft" : "Draft")
                    .heading()
            }
            Text(draft.recipients)
                .font(.tern(size: 12))
                .foregroundStyle(.softer)
            Text(draft.content.attributed)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            if !draft.reason.isEmpty {
                Text(draft.reason)
                    .font(.tern(size: 12))
                    .foregroundStyle(.softer)
            }
            DraftExtras(draft: draft)
            SendProblem(draft: draft)
            HStack(spacing: 10) {
                Button {
                    send()
                } label: {
                    BusyLabel(title: "Send", busy: sending)
                }
                .buttonStyle(.filled)
                .disabled(sending || !draft.hasRecipient)

                Button("Edit") {
                    ui.compose = DraftWriter(ComposeContext(draft), model: model)
                }
                .buttonStyle(.outlined)
                SendLaterMenu { send(at: $0) }
                    .menuStyle(.button)
                    .buttonStyle(IconButtonStyle(side: 34))
                    .disabled(sending || !draft.hasRecipient)
                Spacer()
                Button("Discard", role: .destructive) {
                    Task { await model.discardDraft(draft.id) }
                }
                .buttonStyle(.quiet)
            }
            .padding(.top, 8)
        }
        .font(.tern(size: 14))
        .padding(.horizontal, MacReadingPane.side)
        .padding(.vertical, 24)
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
                .font(.tern(size: 12))
                .foregroundStyle(.softer)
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
                    .font(.tern(.caption))
                    .foregroundStyle(Color.problem)
            }
            HStack(spacing: 8) {
                Button {
                    send()
                } label: {
                    BusyLabel(title: "Send", busy: writer.sending)
                }
                .buttonStyle(.filled)
                .fixedSize()
                .keyboardShortcut(ui.dockFocused ? nil : .send)
                .disabled(!writer.canSend)
                .help("Send (⌘Return)")

                SendLaterMenu { send(at: $0) }
                    .menuStyle(.button)
                    .buttonStyle(IconButtonStyle())
                    .disabled(!writer.canSend)

                MacAttachButton(writer: writer, keys: !ui.dockFocused)

                FormatMenu(control: control)
                    .menuStyle(.button)
                    .buttonStyle(IconButtonStyle())

                Button(ui.inlineReplyAll ? "Reply to sender only" : "Reply all") {
                    if let id = writer.threadId { ui.reply(id, all: !ui.inlineReplyAll, model: model) }
                }
                .buttonStyle(.quiet)

                Button("Open in full", icon: "arrow.up.left.and.arrow.down.right") {
                    // The same draft fills the pane, so nothing is saved twice.
                    ui.inlineReply = nil
                    ui.compose = writer
                }
                .buttonStyle(IconButtonStyle())
                .help("Open in full, to change who it's to")

                // Only where there's room for it.
                ViewThatFits(in: .horizontal) {
                    Text("Esc to go back")
                        .font(.tern(size: 12))
                        .foregroundStyle(.softer)
                        .fixedSize()
                    Color.clear.frame(width: 0, height: 1)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(18)
        .overlay { Rectangle().strokeBorder(control.focused ? Color.brightPine : Color.line, lineWidth: Look.line) }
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
