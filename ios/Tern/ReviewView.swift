import SwiftUI

/// What your agents did and drafted. Shown as the first section of the mail screen.
/// Nothing an agent writes leaves Tern until you press Send here.
struct ReviewView: View {
    @Environment(AppModel.self) private var model
    @State private var compose: DraftWriter?
    @State private var confirmSend: Draft?

    var body: some View {
            List {
                OfflineRow()
                if !model.waitingEmails.isEmpty {
                    Section("Waiting for a connection") {
                        ForEach(model.waitingEmails) { WaitingEmailRow(email: $0) }
                    }
                }
                if !model.agentDrafts.isEmpty {
                    Section("Drafts waiting for you") { rows(model.agentDrafts) }
                }
                if !model.yourDrafts.isEmpty {
                    Section("Your drafts") { rows(model.yourDrafts) }
                }
                if !model.scheduled.isEmpty {
                    Section("Scheduled") {
                        ForEach(model.scheduled) { ScheduledRow(draft: $0) }
                    }
                }
                if !model.agentActions.isEmpty {
                    Section("What your agents did") {
                        ForEach(model.agentActions) { action in
                            AgentActionRow(action: action)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if model.nothingToReview {
                    ContentUnavailableView("Nothing to review", systemImage: "checkmark.seal", description: Text("When an agent drafts a reply or changes your mail, it shows up here."))
                        // The empty list under it can still be pulled down.
                        .allowsHitTesting(false)
                }
            }
            .task { await model.refreshAll(quietly: true) }
            .sheet(item: $compose) { writer in
                ComposerView(writer: writer)
            }
            .asksToSend($confirmSend)
    }

    private func rows(_ drafts: [Draft]) -> some View {
        ForEach(drafts) { draft in
            DraftRow(draft: draft) {
                confirmSend = draft
            } edit: {
                compose = DraftWriter(ComposeContext(draft), model: model)
            } discard: {
                Task { await model.discardDraft(draft.id) }
            }
        }
    }
}

private struct AskToSend: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var draft: Draft?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Send this draft?",
            isPresented: Binding(get: { draft != nil }, set: { if !$0 { draft = nil } }),
            titleVisibility: .visible,
            presenting: draft
        ) { draft in
            Button("Send") {
                Task {
                    do {
                        try await model.sendDraft(draft.id)
                    } catch {
                        model.showProblem(error.localizedDescription)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { draft in
            Text("It goes out from your Gmail. \(draft.recipients)")
        }
    }
}

extension View {
    /// Before a draft goes out from a list: says who it's to, and asks.
    func asksToSend(_ draft: Binding<Draft?>) -> some View { modifier(AskToSend(draft: draft)) }
}

struct DraftRow: View {
    let draft: Draft
    /// On its thread there's room for all of it, and its subject is already there.
    var whole = false
    let send: () -> Void
    let edit: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(draft.isMine ? "Your draft" : "Draft, waiting for you")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Spacer()
                Text(Fmt.relative(draft.updatedAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(draft.recipients)
                .font(.subheadline.weight(.semibold))
                .lineLimit(whole ? nil : 1)
            if !draft.subject.isEmpty, !whole {
                Text(draft.subject)
                    .font(.subheadline)
                    .lineLimit(1)
            }
            Text(draft.content.attributed)
                .font(whole ? .body : .footnote)
                .foregroundStyle(whole ? .primary : .secondary)
                .lineLimit(whole ? nil : 4)
            DraftExtras(draft: draft)
            SendProblem(draft: draft)
            if !draft.reason.isEmpty {
                Text("Why: \(draft.reason)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .italic()
            }
            HStack(spacing: 10) {
                Button("Send", action: send)
                    .buttonStyle(.glassProminent)
                    .disabled(!draft.hasRecipient)
                Button("Edit", action: edit)
                    .buttonStyle(.glass)
                Spacer()
                Button("Discard", role: .destructive, action: discard)
                    .buttonStyle(.borderless)
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 6)
    }
}

struct AgentActionRow: View {
    @Environment(AppModel.self) private var model
    let action: ActionRecord

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(action.verb): \(action.threadSubject ?? "a thread")")
                    .font(.subheadline)
                    .lineLimit(2)
                if !action.reason.isEmpty {
                    Text(action.reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(Fmt.relative(action.createdAt))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            if action.undoneAt != nil {
                Text("Undone")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if action.canUndo {
                Button("Undo") {
                    Task { await model.undo(action.id) }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
    }
}
