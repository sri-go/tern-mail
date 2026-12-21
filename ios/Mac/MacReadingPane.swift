import SwiftUI

/// One thread, read as plain text, with any agent draft for it waiting on top.
struct MacReadingPane: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let threadId: String
    @State private var detail: ThreadDetail?
    @State private var error: String?
    /// Emails you've opened or closed by hand; the rest follow `startsOpen`.
    @State private var opened: [String: Bool] = [:]

    /// `cached` is the thread as last fetched, shown at once while the fresh copy loads.
    init(threadId: String, cached: ThreadDetail?) {
        self.threadId = threadId
        _detail = State(initialValue: cached)
    }

    var body: some View {
        let summary = ui.summary(threadId, model: model)
        let drafts = model.drafts.filter { $0.threadId == threadId }
        ScrollViewReader { scroller in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // The list already knows the subject, so it's up before the thread arrives.
                let subject = detail?.subject ?? summary?.subject ?? ""
                Text(subject.isEmpty ? "(no subject)" : subject)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                if let detail {
                    let names = detail.labels.compactMap { ui.labelName($0) }
                    if !names.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(names, id: \.self) { MacChip(text: $0) }
                        }
                    }
                    ForEach(drafts) { draft in
                        MacDraftCard(draft: draft)
                    }
                    ForEach(detail.messages) { message in
                        let many = detail.messages.count > 1
                        let open = opened[message.id] ?? startsOpen(message, in: detail)
                        // One card that grows and shrinks, with its two contents crossfading inside.
                        ZStack(alignment: .topLeading) {
                            if open {
                                MacMessageCard(message: message, collapse: many ? { toggle(message, in: detail) } : nil)
                                    .transition(.opacity)
                            } else {
                                MacCollapsedMessage(message: message) { toggle(message, in: detail) }
                                    .transition(.opacity)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .background(.background, in: .rect(cornerRadius: 12))
                        .clipShape(.rect(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
                        .id(message.id)
                    }
                    .transition(.opacity)
                    if ui.inlineReply?.threadId == threadId {
                        MacInlineReply()
                            .id("reply")
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                } else if let error {
                    ContentUnavailableView("Couldn't open this thread", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    LoadingIndicator()
                        .frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(Motion.move, value: ui.inlineReply?.threadId)
            .animation(Motion.move, value: ui.focusedMessage)
        }
        .onChange(of: ui.replyFocus) {
            withAnimation(Motion.move) { scroller.scrollTo("reply", anchor: .bottom) }
        }
        // Picking an email in an open conversation stack opens it here and folds the rest.
        .onChange(of: ui.focusedMessage) {
            opened = [:]
            if let id = ui.focusedMessage {
                withAnimation(Motion.move) { scroller.scrollTo(id, anchor: .top) }
            }
        }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if let summary { ui.done(summary, model: model) }
                } label: {
                    Label(summary?.inInbox == false ? "Move to Inbox" : "Done", systemImage: summary?.inInbox == false ? "tray.and.arrow.down" : "checkmark")
                }
                .help("Mark done (E)")
                .disabled(summary == nil)

                Button {
                    if let summary { ui.toggleStar(summary, model: model) }
                } label: {
                    Label(summary?.starred == true ? "Unstar" : "Star", systemImage: summary?.starred == true ? "star.fill" : "star")
                }
                .help("Star (S)")
                .disabled(summary == nil)

                Menu {
                    ForEach(Snooze.options()) { option in
                        Button(option.label) {
                            if let summary { ui.act(.snooze(option.date), on: summary, model: model) }
                        }
                    }
                } label: {
                    Label("Snooze", systemImage: "clock")
                }
                .help("Snooze (H)")
                .disabled(summary == nil)

                Button {
                    ui.reply(threadId, all: false, model: model)
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
                .help("Reply (R)")

                Button {
                    ui.reply(threadId, all: true, model: model)
                } label: {
                    Label("Reply All", systemImage: "arrowshape.turn.up.left.2")
                }
                .help("Reply all (A)")
            }
        }
        .onChange(of: threadId) { opened = [:] }
        .task(id: threadId) {
            // Marking it read is a round trip of its own; don't make the thread wait for it.
            if let summary, summary.unread {
                Task { await model.perform(.read, on: summary, quiet: true) }
            }
            do {
                let fresh = try await model.detail(threadId)
                if detail == nil {
                    withAnimation(Motion.fade) { detail = fresh }
                } else if detail != fresh {
                    detail = fresh
                }
            } catch {
                if detail == nil { self.error = error.localizedDescription }
            }
        }
    }
}

extension MacReadingPane {
    /// In a conversation, only the newest email starts open, or the one picked in the list;
    /// the rest are a line each.
    fileprivate func startsOpen(_ message: Message, in detail: ThreadDetail) -> Bool {
        if detail.messages.count < 2 { return true }
        if let picked = ui.focusedMessage, detail.messages.contains(where: { $0.id == picked }) { return message.id == picked }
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
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Show this email")
    }
}

struct MacMessageCard: View {
    let message: Message
    /// Folds the card back to one line; nil when it's the thread's only email.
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
                    }
                    Spacer()
                    Text(Fmt.long(message.date))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let collapse {
                        Button(action: collapse) {
                            Image(systemName: "chevron.up")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("Fold this email")
                        .accessibilityLabel("Fold this email")
                    }
                }
                // In a conversation, a click anywhere on the header folds the email, like the chevron.
                .contentShape(.rect)
                .onTapGesture { collapse?() }
                if !message.to.isEmpty {
                    Text("To \(message.to)" + (message.cc.isEmpty ? "" : ", cc \(message.cc)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .onTapGesture { collapse?() }
                }
                if !message.hasHTML {
                    MessageBodyView(message: message)
                }
            }
            .padding(16)
            // HTML mail runs the full width of the card, with no box of its own.
            if message.hasHTML {
                MessageBodyView(message: message, cornerRadius: 0)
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

/// A reply an agent wrote. It waits here until you send it, change it or throw it away.
struct MacDraftCard: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let draft: Draft
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Agent draft, waiting for you", systemImage: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            if !draft.reason.isEmpty {
                Text(draft.reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("To \(draft.to)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(draft.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button {
                    sending = true
                    Task {
                        do {
                            try await model.send(ComposeContext(threadId: draft.threadId, draftId: draft.id, to: draft.to, cc: draft.cc, subject: draft.subject, body: draft.body))
                        } catch {
                            model.show(error.localizedDescription, actionId: nil)
                        }
                        sending = false
                    }
                } label: {
                    if sending { ProgressView().controlSize(.small) } else { Text("Send") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(sending || draft.to.isEmpty)

                Button("Edit") {
                    ui.compose = ComposeContext(threadId: draft.threadId, draftId: draft.id, to: draft.to, cc: draft.cc, subject: draft.subject, body: draft.body)
                }
                Spacer()
                Button("Discard", role: .destructive) {
                    Task { await model.discard(draft) }
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(16)
        .background(Color.accentColor.opacity(0.07), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
    }
}

/// The reply box under a thread: Return (or R, A) opens it, ⌘Return sends, Esc goes back to the list.
struct MacInlineReply: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @FocusState private var focused: Bool
    @State private var sending = false
    @State private var error: String?

    private var context: ComposeContext? { ui.inlineReply }
    private var body_: Binding<String> {
        Binding(get: { ui.inlineReply?.body ?? "" }, set: { ui.inlineReply?.body = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(recipients)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            TextEditor(text: body_)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 110, maxHeight: 360)
                .focused($focused)
                .onExitCommand { ui.leaveReply() }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack(spacing: 12) {
                Button {
                    send()
                } label: {
                    if sending { ProgressView().controlSize(.small) } else { Text("Send") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(sending || (context?.to ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
                .help("Send (⌘Return)")

                Button(ui.inlineReplyAll ? "Reply to sender only" : "Reply all") {
                    if let id = context?.threadId { ui.reply(id, all: !ui.inlineReplyAll, model: model) }
                }
                .buttonStyle(.borderless)

                Button("Open in window") {
                    ui.compose = context
                    ui.inlineReply = nil
                }
                .buttonStyle(.borderless)

                Spacer()
                Text("Esc to go back")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .background(.background, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor)))
        // SwiftUI drops a focus change made while the box is still appearing, so wait a beat.
        .task(id: ui.replyFocus) {
            try? await Task.sleep(for: .milliseconds(60))
            focused = true
        }
    }

    private var recipients: String {
        guard let context else { return "" }
        if context.to.isEmpty { return "Reply" }
        return context.cc.isEmpty ? "To \(context.to)" : "To \(context.to), cc \(context.cc)"
    }

    private func send() {
        guard let context else { return }
        sending = true
        error = nil
        Task {
            do {
                try await model.send(context)
                ui.inlineReply = nil
                ui.listFocus += 1
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }
}
