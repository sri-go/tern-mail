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
            MacComposer(writer: writer)
                .id(writer.id)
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
        VStack(alignment: .leading, spacing: 14) {
            if !draft.reason.isEmpty {
                Label(draft.reason, systemImage: "sparkles")
                    .foregroundStyle(.secondary)
            }
            SendProblem(draft: draft)
            MacDraftForm(writer: writer, onEscape: nil)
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
    let onEscape: (() -> Void)?
    /// Whether it opens ready to type: in To, or in the text when it already says who it's to.
    var takesFocus = false
    @State private var control = RichTextControl()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Above the text, so the choices for an address drop down over it.
            RecipientFields(writer: writer, startsInTo: takesFocus && writer.fields.to.isEmpty).zIndex(1)
            VStack(alignment: .leading, spacing: 8) {
                RichTextEditor(content: $writer.fields.content, control: control, onFiles: writer.attach, onEscape: onEscape)
                    .frame(minHeight: 80)
                SignaturePreview(writer: writer)
                    .padding(.horizontal, 5)
                KeptHereNote(writer: writer)
                    .padding(.horizontal, 5)
                Divider()
                FormatBar(control: control)
            }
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
        .task {
            guard takesFocus, !writer.fields.to.isEmpty else { return }
            // SwiftUI drops a focus change made while the text is still appearing, so wait a beat.
            try? await Task.sleep(for: .milliseconds(60))
            control.focus()
        }
    }
}

/// Send, with Send Later beside it.
struct MacSendButton: View {
    let writer: DraftWriter
    var failed: () -> Void = {}
    let sent: () -> Void

    var body: some View {
        SendLaterMenu { send(at: $0) }
        .menuStyle(.borderlessButton)
        .disabled(!writer.canSend)
        Button { send() } label: {
            BusyLabel(title: "Send", busy: writer.sending)
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!writer.canSend)
        .help("Send (⌘Return)")
    }

    private func send(at: Date? = nil) {
        Task { if await writer.send(at: at) { sent() } else { failed() } }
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

/// Writing a new message, a reply or a forward, in the right pane. Closing it keeps what you wrote
/// as a draft. MacUI closes the writer, since this view also goes away when you only look elsewhere.
struct MacComposer: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let writer: DraftWriter

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(writer.title)
                .font(.title2.weight(.semibold))
            MacDraftForm(writer: writer, onEscape: close, takesFocus: true)
            HStack {
                Button("Discard", role: .destructive) {
                    Task {
                        await writer.discard()
                        ui.finishWriting(writer)
                    }
                }
                MacAttachButton(writer: writer)
                Spacer()
                Button("Close") { close() }
                    .keyboardShortcut(.cancelAction)
                    .help("Close and keep the draft (Esc)")
                MacSendButton(writer: writer, failed: { ui.sendFailed(writer, model: model) }) { ui.finishWriting(writer) }
            }
            .disabled(writer.sending)
        }
        .padding(24)
        .background(.background)
        .macFileDrop(writer)
        .task { await writer.start() }
    }

    /// Esc first puts away the people being offered for an address.
    private func close() {
        if writer.completing { writer.completing = false } else { ui.finishWriting(writer) }
    }
}
