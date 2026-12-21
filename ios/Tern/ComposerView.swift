import SwiftUI

struct ComposerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var context: ComposeContext
    @State private var sending = false
    @State private var error: String?
    @FocusState private var bodyFocused: Bool

    private var canSend: Bool {
        !context.to.trimmingCharacters(in: .whitespaces).isEmpty && !context.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !sending
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("To", text: $context.to)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Cc", text: $context.cc)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Subject", text: $context.subject)
                }
                Section {
                    TextEditor(text: $context.body)
                        .frame(minHeight: 260)
                        .focused($bodyFocused)
                }
                if let error {
                    Section {
                        Text(error)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(context.draftId != nil ? "Edit draft" : context.threadId != nil ? "Reply" : "New message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await send() }
                    } label: {
                        if sending { ProgressView() } else { Label("Send", systemImage: "arrow.up") }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!canSend)
                }
            }
            .onAppear {
                if context.threadId != nil && context.body.isEmpty { bodyFocused = true }
            }
        }
        .interactiveDismissDisabled(sending)
        .task { await fillRecipients() }
    }

    /// A reply opens before its recipients are known. Anything typed meanwhile stays.
    private func fillRecipients() async {
        guard let threadId = context.threadId, context.draftId == nil, context.to.isEmpty else { return }
        do {
            let reply = try await model.replyContext(for: threadId, all: context.replyAll)
            if context.to.isEmpty { context.to = reply.to }
            if context.cc.isEmpty { context.cc = reply.cc }
            if context.subject.isEmpty { context.subject = reply.subject }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func send() async {
        sending = true
        error = nil
        do {
            try await model.send(context)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
        sending = false
    }
}
