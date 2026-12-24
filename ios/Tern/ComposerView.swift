import PhotosUI
import SwiftUI

/// The measures every line of the phone's composer shares.
enum PhoneCompose {
    static let margin: CGFloat = 20
    /// From the start of a label to the start of what's typed beside it, and of the address up top.
    static let labels: CGFloat = 54
    /// How tall a line is, at least.
    static let line: CGFloat = 52
}

/// Writing on the phone: one plain page, with everything you can do to it in a bar above the
/// keyboard. Closing it keeps what you wrote as a draft in Review.
struct ComposerView: View {
    @Environment(\.dismiss) private var dismiss
    @State var writer: DraftWriter
    @State private var pickFiles = false
    @State private var pickPhotos = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickTime = false
    @State private var discarding = false
    @State private var control = RichTextControl()
    /// How tall the page is, so that all of it takes a tap to write.
    @State private var room: CGFloat = 0

    private var isReply: Bool { writer.threadId != nil && writer.forwardOf == nil }

    var body: some View {
        VStack(spacing: 0) {
            ComposeHeader(title: writer.title) { dismiss() }
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    RecipientFields(writer: writer, startsInTo: !isReply && writer.fields.to.isEmpty, onDone: control.focus)
                    if !writer.files.isEmpty || !writer.uploads.isEmpty {
                        DraftFiles(writer: writer)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 14))
                            .padding(.horizontal, PhoneCompose.margin)
                            .padding(.bottom, 14)
                    }
                    text
                }
                .frame(maxWidth: .infinity, minHeight: room, alignment: .top)
                .background {
                    // The room below the text is for writing too.
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { control.focus() }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { room = $0 }
            .safeAreaBar(edge: .bottom) {
                VStack(spacing: 8) {
                    if let error = writer.error { ComposeProblem(text: error) { writer.error = nil } }
                    if writer.isWritten { WrittenChoices(writer: writer) }
                    ComposeBar(writer: writer, control: control, pickPhotos: $pickPhotos, pickFiles: $pickFiles, pickTime: $pickTime,
                               send: send) {
                        // Throwing it away can't be undone.
                        if writer.worthKeeping { discarding = true } else { discard() }
                    }
                }
                .padding(.horizontal, PhoneCompose.margin)
                .padding(.vertical, 8)
            }
        }
        .disabled(writer.sending)
        .confirmationDialog("Discard this draft?", isPresented: $discarding, titleVisibility: .visible) {
            Button("Discard", role: .destructive, action: discard)
        } message: {
            Text("You can't get it back.")
        }
        .sendLaterPicker($pickTime) { send($0) }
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
            // Straight to what's next to fill in: the words of a reply. Otherwise `To` takes the cursor.
            if isReply && writer.fields.body.isEmpty && !writer.drafting { control.focus() }
        }
        .interactiveDismissDisabled(writer.sending)
        .task { await writer.start() }
        .onDisappear { writer.close() }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 14) {
            RichTextEditor(content: $writer.fields.content, control: control, minHeight: 66)
                .overlay(alignment: .topLeading) {
                    if writer.fields.body.isEmpty {
                        placeholder
                            .foregroundStyle(.tertiary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            SignaturePreview(writer: writer)
            KeptHereNote(writer: writer)
            if writer.forwardOf != nil {
                Label("The forwarded email goes below this.", systemImage: "arrowshape.turn.up.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PhoneCompose.margin)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }

    private var placeholder: Text {
        if writer.drafting { return Text("Writing…") }
        guard writer.canBeWritten else { return Text("Write your message") }
        return Text("Write your reply, or a few words and tap \(Image(systemName: "sparkles"))")
    }

    private func send(_ date: Date? = nil) {
        Task { if await writer.send(at: date) { dismiss() } }
    }

    private func discard() {
        Task {
            await writer.discard()
            dismiss()
        }
    }
}

/// Which address it goes out from, what it is, and the way out.
private struct ComposeHeader: View {
    @Environment(AppModel.self) private var model
    let title: String
    let close: () -> Void

    var body: some View {
        let email = model.account?.email ?? ""
        HStack(spacing: 0) {
            Group {
                if let letter = email.first { Text(letter.uppercased()) } else { Image(systemName: "person.fill") }
            }
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(Color(.systemBackground))
            .frame(width: 40, height: 40)
            .background(Color.accentColor, in: .circle)
            .accessibilityHidden(true)
            .frame(minWidth: PhoneCompose.labels, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                if !email.isEmpty {
                    Text(email)
                        .font(.subheadline)
                        .truncationMode(.middle)
                        .accessibilityLabel("From \(email)")
                }
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 12)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Close")
            .accessibilityHint("Keeps the draft in Review")
        }
        .padding(.horizontal, PhoneCompose.margin)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }
}

/// Floats above the keyboard: adding things and formatting on one side, Send on the other. Hold
/// Send to send it later.
private struct ComposeBar: View {
    let writer: DraftWriter
    let control: RichTextControl
    @Binding var pickPhotos: Bool
    @Binding var pickFiles: Bool
    @Binding var pickTime: Bool
    let send: (Date?) -> Void
    let discard: () -> Void
    @State private var formatting = false

    private static let height: CGFloat = 52
    private static let button: CGFloat = 44

    var body: some View {
        GlassEffectContainer {
            HStack(spacing: 12) {
                HStack(spacing: 0) {
                    if formatting {
                        icon("chevron.left", "Hide format controls", width: 36) { formatting = false }
                        ViewThatFits(in: .horizontal) {
                            FormatBar(control: control, tight: true)
                            ScrollView(.horizontal) { FormatBar(control: control, tight: true) }
                                .scrollIndicators(.hidden)
                        }
                    } else {
                        more
                        icon("textformat", "Format") {
                            formatting = true
                            control.focus()
                        }
                        if writer.canBeWritten { write }
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: Self.height)
                .glassEffect(.regular.interactive(), in: .capsule)
                Spacer(minLength: 0)
                sendButton
            }
        }
        .animation(Motion.quick, value: formatting)
    }

    private var more: some View {
        Menu {
            Button("Photos", systemImage: "photo") { pickPhotos = true }
            Button("Files", systemImage: "folder") { pickFiles = true }
            Divider()
            Menu("Send later", systemImage: "clock") { SendLaterChoices(picking: $pickTime) { send($0) } }
                .disabled(!writer.canSend)
            Divider()
            Button("Discard draft", systemImage: "trash", role: .destructive, action: discard)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(width: Self.button, height: Self.button)
                .background(Color.primary.opacity(0.1), in: .circle)
                .contentShape(.circle)
        }
        .accessibilityLabel("Attach and more")
    }

    /// Has Tern write the reply, from what you've typed if there's anything.
    private var write: some View {
        Button { writer.writeForYou() } label: {
            Group {
                if writer.drafting { ProgressView() } else { Image(systemName: "sparkles") }
            }
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .frame(width: Self.button, height: Self.button)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut("j", modifiers: .command)
        .disabled(writer.drafting)
        .accessibilityLabel(writer.drafting ? "Writing" : writer.isWritten ? "Try again" : "Write it for me")
    }

    private var sendButton: some View {
        Menu {
            SendLaterChoices(picking: $pickTime) { send($0) }
        } label: {
            Group {
                if writer.sending { ProgressView() } else { Image(systemName: "paperplane.fill") }
            }
            .font(.system(size: 19, weight: .medium))
            // Dark on the lighter accent of dark mode.
            .foregroundStyle(writer.canSend ? Color(.systemBackground) : Color(.tertiaryLabel))
            .frame(width: Self.height, height: Self.height)
            .contentShape(.circle)
        } primaryAction: {
            send(nil)
        }
        .glassEffect(writer.canSend ? .regular.tint(.accentColor).interactive() : .regular, in: .circle)
        .disabled(!writer.canSend)
        .accessibilityLabel("Send")
        .accessibilityHint("Hold to send later")
    }

    private func icon(_ name: String, _ label: String, width: CGFloat = button, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 18, weight: .medium))
                .frame(width: width, height: Self.button)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Above the bar while the text is what Tern wrote, untouched: another go, or back to your own.
private struct WrittenChoices: View {
    let writer: DraftWriter

    var body: some View {
        HStack(spacing: 0) {
            choice("Try again") { writer.writeForYou() }
                .disabled(writer.drafting)
            Divider().frame(height: 16)
            choice("Put back") { writer.putBack() }
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func choice(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name)
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .contentShape(.rect)
        }
    }
}

/// What went wrong, above the bar, where it shows however far down you've written.
private struct ComposeProblem: View {
    let text: String
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }
}
