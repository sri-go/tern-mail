import SwiftUI

/// Review: drafts your agents wrote, waiting for you, and what they changed, each with Undo.
struct MacReviewList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        List(selection: Binding(get: { ui.writing ? ui.compose?.draftId : ui.selectedDraft }, set: { ui.review($0) })) {
            if !model.waitingEmails.isEmpty {
                Section("Waiting for a connection") {
                    ForEach(model.waitingEmails) { WaitingEmailRow(email: $0) }
                }
            }
            Section("Waiting for you") {
                if model.agentDrafts.isEmpty {
                    Text("No drafts waiting.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.agentDrafts) { row($0) }
            }
            if !model.yourDrafts.isEmpty {
                Section("Your drafts") {
                    ForEach(model.yourDrafts) { row($0) }
                }
            }
            if !model.scheduled.isEmpty {
                Section("Scheduled") {
                    ForEach(model.scheduled) { ScheduledRow(draft: $0) }
                }
            }
            Section("What agents did") {
                if model.agentActions.isEmpty {
                    Text("Nothing yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.agentActions.prefix(60)) { action in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.verb)
                                .fontWeight(.medium)
                            if let subject = action.threadSubject, !subject.isEmpty {
                                Text(subject)
                                    .lineLimit(1)
                            }
                            if !action.reason.isEmpty {
                                Text(action.reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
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
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
        }
        .listStyle(.inset)
        .onAppear {
            if ui.selectedDraft == nil { ui.selectedDraft = (model.agentDrafts + model.yourDrafts).first?.id }
        }
        .onChange(of: model.drafts.map(\.id)) {
            if let id = ui.selectedDraft, model.drafts.contains(where: { $0.id == id }) { return }
            ui.selectedDraft = (model.agentDrafts + model.yourDrafts).first?.id
        }
    }

    private func row(_ draft: Draft) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(draft.subject.isEmpty ? "(no subject)" : draft.subject)
                .fontWeight(.medium)
                .lineLimit(1)
            Text(draft.recipients)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            let note = draft.isMine ? draft.body : draft.reason
            if !note.isEmpty {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            SendProblem(draft: draft)
        }
        .padding(.vertical, 4)
        .tag(draft.id)
    }
}

struct MacDraftPane: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        if let writer = ui.compose, let id = writer.draftId, id == ui.selectedDraft {
            // Being written already: a second editor would save over it.
            if ui.docked {
                ContentUnavailableView {
                    Label("You're writing this one in the corner", systemImage: "rectangle.inset.bottomright.filled")
                } actions: {
                    Button("Open It Here") { ui.resumeWriting() }
                }
                .padding(.bottom, ui.dockHeight)
            } else {
                MacComposer(writer: writer)
                    .id(writer.id)
            }
        } else if let id = ui.selectedDraft, let draft = model.drafts.first(where: { $0.id == id }) {
            MacDraftEditor(draft: draft, model: model)
                .id(draft.id)
        } else {
            ContentUnavailableView {
                Label("Nothing to review", systemImage: "text.bubble")
            } description: {
                Text("Drafts from your agents wait here. Nothing goes out until you press Send.")
            }
        }
    }
}

/// A draft, open for changes before you send it. Changes save as you make them.
struct MacDraftEditor: View {
    let draft: Draft
    @Environment(MacUI.self) private var ui
    @State private var writer: DraftWriter

    init(draft: Draft, model: AppModel) {
        self.draft = draft
        _writer = State(initialValue: DraftWriter(ComposeContext(draft), model: model))
    }

    var body: some View {
        MacComposePage(title: writer.title) {
            VStack(alignment: .leading, spacing: 12) {
                if !draft.reason.isEmpty {
                    Label(draft.reason, systemImage: "sparkles")
                        .foregroundStyle(.secondary)
                }
                SendProblem(draft: draft)
                MacDraftForm(writer: writer, onEscape: nil, note: "Nothing is sent until you press Send.", discarded: {}, sent: {})
            }
        } buttons: {}
        .macFileDrop(writer)
        .task { await writer.start() }
        .onChange(of: writer.unsaved) { ui.draftEdited = writer.unsaved }
        .onDisappear {
            ui.draftEdited = false
            writer.close()
        }
    }
}
