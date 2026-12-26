import SwiftUI

/// What your agents did and drafted. Shown as the first section of the mail screen.
/// Nothing an agent writes leaves Tern until you press Send here.
struct ReviewView: View {
    @Environment(AppModel.self) private var model
    @State private var compose: DraftWriter?
    @State private var confirmSend: Draft?

    var body: some View {
        ScrollView {
            // The rule goes between two parts, never above the first.
            LazyVStack(alignment: .leading, spacing: 0) {
                OfflineNote()
                if !model.waitingEmails.isEmpty {
                    part("Waiting for a connection") {
                        ForEach(model.waitingEmails) { WaitingEmailRow(email: $0) }
                    }
                }
                rows(model.agentDrafts)
                rows(model.yourDrafts)
                if !model.scheduled.isEmpty {
                    part("Scheduled") {
                        ForEach(model.scheduled) { ScheduledRow(draft: $0) }
                    }
                }
                if !model.agentActions.isEmpty {
                    part("What agents did") {
                        ForEach(model.agentActions) { AgentActionRow(action: $0) }
                    }
                }
            }
            .padding(.bottom, 24)
            .animation(Motion.move, value: (model.agentDrafts + model.yourDrafts).map(\.id))
        }
        .scrollEdgeEffectHidden(true, for: .all)
        .overlay {
            if model.nothingToReview {
                EmptyNote("Nothing to review", "When an agent drafts a reply or changes your mail, it shows up here.")
                    .padding(.top, Header.title)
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

    private func part<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .smallHeading()
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.horizontal, Look.margin)
        .padding(.vertical, 24)
    }

    private func rows(_ drafts: [Draft]) -> some View {
        ForEach(drafts) { draft in
            VStack(spacing: 0) {
                DraftRow(draft: draft) {
                    confirmSend = draft
                } edit: {
                    compose = DraftWriter(ComposeContext(draft), model: model)
                } discard: {
                    Task { await model.discardDraft(draft.id) }
                }
                .padding(.horizontal, Look.margin)
                .padding(.vertical, 24)
                Rule()
            }
            .transition(.opacity)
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

    private var title: String {
        if !whole, !draft.subject.isEmpty { return draft.subject }
        return draft.isMine ? "Your draft" : "Draft"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                LineIcon("needs", size: 20)
                    .foregroundStyle(Color.needsYou)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                    .accessibilityHidden(true)
                Text(title)
                    .smallHeading()
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text(Fmt.short(draft.updatedAt))
                    .font(.tern(.footnote))
                    .foregroundStyle(.softer)
                    .fixedSize()
            }
            // Everyone it goes to, in full: Send is right below.
            Text(draft.recipients)
                .font(.tern(.footnote))
                .foregroundStyle(.softer)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            Text(draft.content.attributed)
                .lineSpacing(3)
                .lineLimit(whole ? nil : 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 18)
            VStack(alignment: .leading, spacing: 6) {
                DraftExtras(draft: draft)
                SendProblem(draft: draft)
                if !draft.reason.isEmpty {
                    Text(draft.reason)
                        .font(.tern(.footnote))
                        .foregroundStyle(.softer)
                }
            }
            .padding(.top, 12)
            HStack(spacing: 12) {
                Button("Send", action: send)
                    .buttonStyle(.filled)
                    .disabled(!draft.hasRecipient)
                Button("Edit", action: edit)
                    .buttonStyle(.outlined)
                Spacer()
                Button("Discard", role: .destructive, action: discard)
                    .buttonStyle(.quiet)
            }
            .padding(.top, 20)
        }
    }
}

struct AgentActionRow: View {
    @Environment(AppModel.self) private var model
    let action: ActionRecord

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.verb)
                Text(action.threadSubject ?? "A thread")
                    .foregroundStyle(.softer)
                    .lineLimit(1)
                Text([action.reason, Fmt.relative(action.createdAt)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.tern(.footnote))
                    .foregroundStyle(.softer)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if action.undoneAt != nil {
                Text("Undone")
                    .font(.tern(.footnote))
                    .foregroundStyle(.softer)
            } else if action.canUndo {
                Button("Undo") {
                    Task { await model.undo(action.id) }
                }
                .buttonStyle(.square(small: true))
            }
        }
    }
}
