import SwiftUI

/// Review: drafts your agents wrote, waiting for you, and what they changed, each with Undo.
struct MacReviewList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !model.waitingEmails.isEmpty {
                    part("Waiting for a connection") {
                        ForEach(model.waitingEmails) { WaitingEmailRow(email: $0).padding(.horizontal, Look.margin) }
                    }
                    Rule()
                }
                part("Waiting for you") {
                    if model.agentDrafts.isEmpty { note("No drafts waiting.") }
                    ForEach(model.agentDrafts) { row($0) }
                }
                if !model.yourDrafts.isEmpty {
                    Rule()
                    part("Your drafts") {
                        ForEach(model.yourDrafts) { row($0) }
                    }
                }
                if !model.scheduled.isEmpty {
                    Rule()
                    part("Scheduled") {
                        ForEach(model.scheduled) { ScheduledRow(draft: $0).padding(.horizontal, Look.margin) }
                    }
                }
                Rule()
                part("What agents did") {
                    if model.agentActions.isEmpty { note("Nothing yet.") }
                    ForEach(model.agentActions.prefix(60)) { did($0) }
                }
            }
            .font(.system(size: 14))
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            step(press.key == .downArrow ? 1 : -1)
            return .handled
        }
        .onAppear {
            if ui.selectedDraft == nil { ui.selectedDraft = drafts.first?.id }
        }
        .onChange(of: model.drafts.map(\.id)) {
            if let id = ui.selectedDraft, model.drafts.contains(where: { $0.id == id }) { return }
            ui.selectedDraft = drafts.first?.id
        }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            if !ui.writing { focused = true }
        }
    }

    private var drafts: [Draft] { model.agentDrafts + model.yourDrafts }
    private var open: Int? { ui.writing ? ui.compose?.draftId : ui.selectedDraft }

    private func step(_ delta: Int) {
        guard !drafts.isEmpty else { return }
        let i = drafts.firstIndex { $0.id == open } ?? -delta
        ui.review(drafts[min(max(i + delta, 0), drafts.count - 1)].id)
    }

    private func part<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .smallHeading()
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Look.margin)
                .padding(.bottom, 8)
            rows()
        }
        .padding(.top, 20)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Look.margin)
            .padding(.vertical, 6)
    }

    private func row(_ draft: Draft) -> some View {
        let on = draft.id == open
        return Button {
            focused = true
            ui.review(draft.id)
        } label: {
            HStack(alignment: .top, spacing: 0) {
                MailMark(needsYou: !draft.isMine, unread: false, size: 16)
                    .frame(width: MacThreadRow.mark, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(draft.subject.isEmpty ? "(no subject)" : draft.subject)
                        .lineLimit(1)
                    Text(draft.recipients)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    let note = draft.isMine ? draft.body : draft.reason
                    if !note.isEmpty {
                        Text(note)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    SendProblem(draft: draft)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Look.margin)
            .padding(.vertical, 11)
            .chosenRow(on)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func did(_ action: ActionRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(action.verb)
                if let subject = action.threadSubject, !subject.isEmpty {
                    Text(subject)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !action.reason.isEmpty {
                    Text(action.reason)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if action.undoneAt != nil {
                Text("Undone")
                    .foregroundStyle(.secondary)
            } else if action.canUndo {
                Button("Undo") {
                    Task { await model.undo(action.id) }
                }
                .buttonStyle(.square(small: true))
            }
        }
        .padding(.horizontal, Look.margin)
        .padding(.vertical, 8)
    }
}

struct MacDraftPane: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        if let writer = ui.compose, let id = writer.draftId, id == ui.selectedDraft {
            // Being written already: a second editor would save over it.
            if ui.docked {
                EmptyNote("You're writing this one in the corner") {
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
            EmptyNote("Nothing to review", "Drafts from your agents wait here. Nothing goes out until you press Send.")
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
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if !draft.reason.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            LineIcon("needs", size: 16).foregroundStyle(Color.needsYou)
                            Text(draft.reason)
                        }
                    }
                    SendProblem(draft: draft)
                }
                .padding(.horizontal, MacReadingPane.side)
                .padding(.bottom, draft.reason.isEmpty && draft.sendError == nil ? 0 : 16)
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
