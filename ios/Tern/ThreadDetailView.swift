import SwiftUI
import UIKit

struct ThreadDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let thread: ThreadSummary
    @State private var detail: ThreadDetail?
    @State private var error: String?
    @State private var compose: DraftWriter?
    @State private var confirmSend: Draft?
    @State private var showSnooze = false
    /// The star as you last set it here, ahead of the server.
    @State private var starredNow: Bool?

    /// The category as you last set it here. The list has it too, while the email is still in it.
    @State private var categoryNow: SortCategory?

    private var category: SortCategory {
        if let row = model.threads.first(where: { $0.id == thread.id }) { return model.category(of: row) }
        return categoryNow ?? model.category(of: thread)
    }

    private var starred: Bool { starredNow ?? detail?.starred ?? thread.starred }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .font(.title2.bold())
                    .padding(.horizontal, 20)
                    .padding(.bottom, 4)
                if let detail {
                    ForEach(model.agentDrafts.filter { $0.threadId == thread.id }) { draft in
                        DraftRow(draft: draft, whole: true) {
                            confirmSend = draft
                        } edit: {
                            compose = DraftWriter(ComposeContext(draft), model: model)
                        } discard: {
                            Task { await model.discardDraft(draft.id) }
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 16)
                        .background(Color.accentColor.opacity(0.09), in: .rect(cornerRadius: 24))
                        .padding(.horizontal, 12)
                    }
                    ForEach(detail.messages) { message in
                        MessageCard(message: message) {
                            startReply(all: false, to: message.id)
                        } forward: {
                            Task { await forward(message.id) }
                        }
                    }
                } else if let error {
                    ContentUnavailableView("Couldn't open this thread", systemImage: "exclamationmark.triangle", description: Text(error))
                } else {
                    LoadingIndicator()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                }
            }
            .padding(.vertical, 12)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    let star = !starred
                    withAnimation(Motion.quick) { starredNow = star }
                    Task {
                        await model.perform(star ? .star : .unstar, on: thread)
                        // Back to how it was if the server refused.
                        if let row = model.threads.first(where: { $0.id == thread.id }) { starredNow = row.starred }
                    }
                } label: {
                    Image(systemName: starred ? "star.fill" : "star")
                        .contentTransition(.symbolEffect(.replace))
                }
                .accessibilityLabel(starred ? "Unstar" : "Star")
                Button {
                    showSnooze = true
                } label: {
                    Image(systemName: "clock")
                }
                .accessibilityLabel("Snooze")
                Menu {
                    CategoryChoices(current: category) { action in
                        if case .categorize(let chosen, _, _) = action { categoryNow = chosen }
                        Task { await model.perform(action, on: thread) }
                    }
                } label: {
                    Image(systemName: "tag")
                }
                .accessibilityLabel("Category")
                Button {
                    dismiss()
                    Task { await model.perform(.archive, on: thread) }
                } label: {
                    Image(systemName: "checkmark")
                }
                .accessibilityLabel("Done")
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button {
                    startReply(all: false)
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
                Spacer()
                Button {
                    startReply(all: true)
                } label: {
                    Label("Reply all", systemImage: "arrowshape.turn.up.left.2")
                }
                Spacer()
                Button {
                    Task { await forward(nil) }
                } label: {
                    Label("Forward", systemImage: "arrowshape.turn.up.right")
                }
                Spacer()
                Button {
                    writeReply()
                } label: {
                    Label("Write a reply for me", systemImage: "sparkles")
                }
            }
        }
        .asksToSend($confirmSend)
        .confirmationDialog("Snooze until", isPresented: $showSnooze, titleVisibility: .visible) {
            ForEach(Snooze.options()) { option in
                Button(option.label) {
                    dismiss()
                    Task { await model.perform(.snooze(option.date), on: thread) }
                }
            }
        }
        .sheet(item: $compose) { writer in
            ComposerView(writer: writer)
        }
        .task {
            await load()
            if debugStartScreen() == "write" { writeReply() }
        }
    }

    private func load() async {
        if detail == nil { detail = await model.keptDetail(thread.id) }
        if thread.unread { Task { await model.perform(.read, on: thread, quiet: true) } }
        do {
            let fresh = try await model.detail(thread.id)
            if detail == nil {
                withAnimation(Motion.fade) { detail = fresh }
            } else if detail != fresh {
                detail = fresh
            }
        } catch {
            if detail == nil { self.error = error.localizedDescription }
        }
    }

    /// Opens the reply at once, and fills in the recipients when the server answers. It goes to the newest email
    /// unless you picked one.
    @discardableResult
    private func startReply(all: Bool, to messageId: String? = nil) -> DraftWriter {
        // Carry on with a reply you'd started here.
        if let saved = model.savedReply(in: thread.id) {
            let writer = DraftWriter(saved, model: model)
            compose = writer
            return writer
        }
        let writer = DraftWriter(ComposeContext(threadId: thread.id, answering: messageId), model: model)
        compose = writer
        Task {
            do {
                let reply = try await model.replyContext(for: thread.id, all: all, answering: messageId)
                // Anything typed meanwhile stays.
                let now = writer.fields
                writer.address(to: now.to.isEmpty ? reply.to : now.to, cc: now.cc.isEmpty ? reply.cc : now.cc,
                               subject: now.subject.isEmpty ? reply.subject : now.subject)
            } catch {
                writer.error = error.localizedDescription
            }
        }
        return writer
    }

    /// Opens the reply and has Tern write it, unless one already waits here or you'd started your own.
    private func writeReply() {
        if model.savedReply(in: thread.id) == nil, let waiting = model.waitingReply(in: thread.id) {
            compose = DraftWriter(ComposeContext(waiting), model: model)
            return
        }
        let writer = startReply(all: false)
        if writer.fields.body.isEmpty { writer.writeForYou() }
    }

    private func forward(_ messageId: String?) async {
        do {
            compose = DraftWriter(try await model.forwardContext(for: thread.id, messageId: messageId), model: model)
        } catch {
            model.showProblem(error.localizedDescription)
        }
    }
}

struct MessageCard: View {
    let message: Message
    let reply: () -> Void
    let forward: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.sender)
                        .font(.subheadline.weight(.semibold))
                    Text(message.fromEmail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Text(Fmt.long(message.date))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .contentShape(.rect)
            .contextMenu {
                Button("Reply to this email", systemImage: "arrowshape.turn.up.left", action: reply)
                Button("Forward this email", systemImage: "arrowshape.turn.up.right", action: forward)
            }
            if let recipients = message.recipients {
                Text(recipients)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if message.hasInvitation { InvitationCard(message: message) }
            MessageBodyView(message: message)
            AttachmentList(message: message)
            if let status = message.readStatus {
                Label(status.label, systemImage: status.opens > 0 ? "eye" : "eye.slash")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
        .padding(.horizontal, 12)
        .swipeToAnswer(reply: reply, forward: forward)
    }
}
