import SwiftUI

/// Review: drafts your agents wrote, waiting for you, and what they changed, each with Undo.
struct MacReviewList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        List(selection: $ui.selectedDraft) {
            Section("Waiting for you") {
                if model.drafts.isEmpty {
                    Text("No drafts waiting.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.drafts) { draft in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(draft.subject.isEmpty ? "(no subject)" : draft.subject)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        Text("To \(draft.to)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if !draft.reason.isEmpty {
                            Text(draft.reason)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                    .tag(draft.id)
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
            if ui.selectedDraft == nil { ui.selectedDraft = model.drafts.first?.id }
        }
        .onChange(of: model.drafts.map(\.id)) {
            if let id = ui.selectedDraft, model.drafts.contains(where: { $0.id == id }) { return }
            ui.selectedDraft = model.drafts.first?.id
        }
    }
}

struct MacDraftPane: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        if let id = ui.selectedDraft, let draft = model.drafts.first(where: { $0.id == id }) {
            MacDraftEditor(draft: draft)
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

/// An agent's draft, open for changes before you send it.
struct MacDraftEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let draft: Draft
    @State private var to = ""
    @State private var cc = ""
    @State private var subject = ""
    @State private var text = ""
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !draft.reason.isEmpty {
                Label(draft.reason, systemImage: "sparkles")
                    .foregroundStyle(.secondary)
            }
            MacAddressFields(to: $to, cc: $cc, subject: $subject)
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            HStack {
                Button("Discard", role: .destructive) {
                    Task { await model.discard(draft) }
                }
                Spacer()
                Text("Nothing is sent until you press Send.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    send()
                } label: {
                    if sending { ProgressView().controlSize(.small) } else { Text("Send") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(sending || to.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .onAppear {
            to = draft.to
            cc = draft.cc
            subject = draft.subject
            text = draft.body
        }
        .onChange(of: [to, cc, subject, text]) {
            ui.draftEdited = [to, cc, subject, text] != [draft.to, draft.cc, draft.subject, draft.body]
        }
        .onDisappear { ui.draftEdited = false }
    }

    private func send() {
        sending = true
        Task {
            do {
                try await model.send(ComposeContext(threadId: draft.threadId, draftId: draft.id, to: to, cc: cc, subject: subject, body: text))
            } catch {
                model.show(error.localizedDescription, actionId: nil)
            }
            sending = false
        }
    }
}

struct MacAddressFields: View {
    @Binding var to: String
    @Binding var cc: String
    @Binding var subject: String

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("To").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                TextField("name@example.com", text: $to).textFieldStyle(.roundedBorder)
            }
            GridRow {
                Text("Cc").foregroundStyle(.secondary)
                TextField("", text: $cc).textFieldStyle(.roundedBorder)
            }
            GridRow {
                Text("Subject").foregroundStyle(.secondary)
                TextField("", text: $subject).textFieldStyle(.roundedBorder)
            }
        }
    }
}

/// Writing a new message or a reply. Send is the only way mail leaves Tern.
struct MacComposer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var context: ComposeContext
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(context.draftId != nil ? "Edit draft" : (context.threadId != nil ? "Reply" : "New message"))
                .font(.title3.weight(.semibold))
            MacAddressFields(to: $context.to, cc: $context.cc, subject: $context.subject)
            TextEditor(text: $context.body)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    send()
                } label: {
                    if sending { ProgressView().controlSize(.small) } else { Text("Send") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(sending || context.to.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 640, height: 520)
    }

    private func send() {
        sending = true
        error = nil
        Task {
            do {
                try await model.send(context)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            sending = false
        }
    }
}
