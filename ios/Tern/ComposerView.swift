import PhotosUI
import SwiftUI

/// Writing on the phone. Closing it keeps what you wrote as a draft in Review.
struct ComposerView: View {
    @Environment(\.dismiss) private var dismiss
    @State var writer: DraftWriter
    @State private var pickFiles = false
    @State private var pickPhotos = false
    @State private var photos: [PhotosPickerItem] = []
<<<<<<< HEAD
    @State private var control = RichTextControl()
=======
    private enum Field { case to, body }
    @FocusState private var focus: Field?
>>>>>>> origin/main

    var body: some View {
        NavigationStack {
            Form {
<<<<<<< HEAD
                Section { RecipientFields(writer: writer) }
=======
                Section {
                    TextField("To", text: $writer.fields.to)
                        .focused($focus, equals: .to)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Cc", text: $writer.fields.cc)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Subject", text: $writer.fields.subject)
                }
>>>>>>> origin/main
                if !writer.files.isEmpty || !writer.uploads.isEmpty {
                    Section { DraftFiles(writer: writer) }
                }
                if let error = writer.error {
                    Section {
                        Text(error)
                            .foregroundStyle(.red)
                    }
                }
                Section {
<<<<<<< HEAD
                    RichTextEditor(content: $writer.fields.content, control: control, minHeight: 220)
                    SignaturePreview(writer: writer)
=======
                    TextEditor(text: $writer.fields.body)
                        .frame(minHeight: 260)
                        .focused($focus, equals: .body)
>>>>>>> origin/main
                } footer: {
                    if writer.forwardOf != nil { Text("The forwarded email goes below this.") }
                }
            }
            .disabled(writer.sending)
            .phoneFormatBar(control)
            .navigationTitle(writer.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", role: .cancel) { dismiss() }
                        .disabled(writer.sending)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Photos", systemImage: "photo") { pickPhotos = true }
                        Button("Files", systemImage: "folder") { pickFiles = true }
                        Divider()
                        Button("Discard draft", systemImage: "trash", role: .destructive) {
                            Task {
                                await writer.discard()
                                dismiss()
                            }
                        }
                    } label: {
                        Image(systemName: "paperclip")
                    }
                    .accessibilityLabel("Attach or discard")
                    .disabled(writer.sending)
                }
                ToolbarItem(placement: .primaryAction) {
                    SendLaterMenu { date in
                        Task { if await writer.send(at: date) { dismiss() } }
                    }
                    .disabled(!writer.canSend)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { if await writer.send() { dismiss() } }
                    } label: {
                        if writer.sending { ProgressView() } else { Label("Send", systemImage: "arrow.up") }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!writer.canSend)
                }
            }
            .fileImporter(isPresented: $pickFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): writer.attach(urls)
                case .failure(let error): writer.error = error.localizedDescription
                }
            }
            .photosPicker(isPresented: $pickPhotos, selection: $photos)
            .onChange(of: photos) {
                for (i, photo) in photos.enumerated() {
                    let type = photo.supportedContentTypes.first
                    let name = "Photo \(writer.files.count + i + 1).\(type?.preferredFilenameExtension ?? "jpg")"
                    writer.attach(name: name, type: type?.preferredMIMEType ?? "image/jpeg") { try await photo.loadTransferable(type: Data.self) }
                }
                if !photos.isEmpty { photos = [] }
            }
            .onAppear {
<<<<<<< HEAD
                if writer.threadId != nil && writer.forwardOf == nil && writer.fields.body.isEmpty { control.focus() }
=======
                // Straight to what's next to fill in: who it's to, or the words of a reply.
                if writer.threadId != nil && writer.forwardOf == nil {
                    if writer.fields.body.isEmpty { focus = .body }
                } else if writer.fields.to.isEmpty {
                    focus = .to
                }
>>>>>>> origin/main
            }
        }
        .interactiveDismissDisabled(writer.sending)
        .task { await writer.start() }
        .onDisappear { writer.close() }
    }
}
