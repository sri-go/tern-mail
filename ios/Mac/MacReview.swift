import SwiftUI

/// Review: drafts your agents wrote, waiting for you, and what they changed, each with Undo.
struct MacReviewList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        List(selection: $ui.selectedDraft) {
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
            Text(draft.to.isEmpty ? "No recipient yet" : "To \(draft.to)")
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
        if let id = ui.selectedDraft, let draft = model.drafts.first(where: { $0.id == id }) {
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
        VStack(alignment: .leading, spacing: 14) {
            if !draft.reason.isEmpty {
                Label(draft.reason, systemImage: "sparkles")
                    .foregroundStyle(.secondary)
            }
            SendProblem(draft: draft)
            MacDraftForm(writer: writer)
            HStack {
                Button("Discard", role: .destructive) {
                    Task { await writer.discard() }
                }
                MacAttachButton(writer: writer)
                Spacer()
                Text("Nothing is sent until you press Send.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                MacSendButton(writer: writer) {}
            }
            .disabled(writer.sending)
        }
        .padding(24)
        .macFileDrop(writer)
        .task { await writer.start() }
        .onChange(of: writer.unsaved) { ui.draftEdited = writer.unsaved }
        .onDisappear {
            ui.draftEdited = false
            writer.close()
        }
    }
}

/// The parts every full-size composer shares: who it's to, the text, its files and what went wrong.
struct MacDraftForm: View {
    @Bindable var writer: DraftWriter

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MacAddressFields(to: $writer.fields.to, cc: $writer.fields.cc, subject: $writer.fields.subject)
            TextEditor(text: $writer.fields.body)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            if writer.forwardOf != nil {
                Label("The forwarded email goes below this.", systemImage: "arrowshape.turn.up.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !writer.files.isEmpty || !writer.uploads.isEmpty {
                // As tall as its files, up to about four; more scroll, so there's always room to write.
                ScrollView { DraftFiles(writer: writer) }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 100)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = writer.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .disabled(writer.sending)
    }
}

/// Send, with Send Later beside it.
struct MacSendButton: View {
    let writer: DraftWriter
    let sent: () -> Void

    var body: some View {
        SendLaterMenu { date in
            Task { if await writer.send(at: date) { sent() } }
        }
        .menuStyle(.borderlessButton)
        .disabled(!writer.canSend)
        Button {
            Task { if await writer.send() { sent() } }
        } label: {
            BusyLabel(title: "Send", busy: writer.sending)
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!writer.canSend)
        .help("Send (⌘Return)")
    }
}

struct MacAttachButton: View {
    let writer: DraftWriter
    @State private var picking = false

    var body: some View {
        Button { picking = true } label: { Image(systemName: "paperclip") }
            .buttonStyle(.borderless)
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .help("Attach files (⇧⌘A), or drop them here")
            .accessibilityLabel("Attach files")
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): writer.attach(urls)
                case .failure(let error): writer.error = error.localizedDescription
                }
            }
    }
}

extension View {
    /// Attaches files dropped anywhere on a composer.
    func macFileDrop(_ writer: DraftWriter) -> some View {
        dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty { writer.attach(files) }
            return !files.isEmpty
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

/// Writing a new message, a reply or a forward. Closing it keeps what you wrote as a draft.
struct MacComposer: View {
    @Environment(\.dismiss) private var dismiss
    let writer: DraftWriter

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(writer.title)
                .font(.title3.weight(.semibold))
            MacDraftForm(writer: writer)
            HStack {
                Button("Discard", role: .destructive) {
                    Task {
                        await writer.discard()
                        dismiss()
                    }
                }
                MacAttachButton(writer: writer)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .help("Close and keep the draft (Esc)")
                MacSendButton(writer: writer) { dismiss() }
            }
            .disabled(writer.sending)
        }
        .padding(20)
        .frame(width: 640, height: 520)
        .macFileDrop(writer)
        .task { await writer.start() }
        .onDisappear { writer.close() }
    }
}
