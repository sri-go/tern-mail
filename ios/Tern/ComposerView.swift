import PhotosUI
import SwiftUI

/// The measures every line of the phone's composer shares.
enum PhoneCompose {
    static let margin = Look.margin
    /// From the start of a label to the start of what's typed beside it, and of the address up top.
    static let labels: CGFloat = 48
    /// How tall a line is, at least.
    static let line: CGFloat = 48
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
            ComposeHeader(writer: writer, pickTime: $pickTime, close: { dismiss() }, send: send)
            ScrollView {
                VStack(spacing: 0) {
                    RecipientFields(writer: writer, startsInTo: !isReply && writer.fields.to.isEmpty, onDone: control.focus)
                    if !writer.files.isEmpty || !writer.uploads.isEmpty {
                        DraftFiles(writer: writer)
                            .padding(.horizontal, PhoneCompose.margin)
                            .padding(.top, 14)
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
            .scrollEdgeEffectHidden(true, for: .all)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if let error = writer.error { ComposeProblem(text: error) { writer.error = nil } }
                    if writer.isWritten { WrittenChoices(writer: writer) }
                    Rule()
                    ComposeBar(writer: writer, control: control, pickPhotos: $pickPhotos, pickFiles: $pickFiles, pickTime: $pickTime, send: send) {
                        // Throwing it away can't be undone.
                        if writer.worthKeeping { discarding = true } else { discard() }
                    }
                }
                .background(Color.paper)
            }
        }
        .paperSheet()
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
                Label("The forwarded email goes below this.", icon: "arrowshape.turn.up.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PhoneCompose.margin)
        .padding(.top, 20)
        .padding(.bottom, 24)
    }

    private var placeholder: Text {
        if writer.drafting { return Text("Writing…") }
        guard writer.canBeWritten else { return Text("Write your message") }
        return Text("Write your reply, or a few words and tap \(LineIcon.image("sparkles", size: 18))")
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

/// The way out, and Send. Hold Send to send it later. Under them, which address it goes out from when you have several.
private struct ComposeHeader: View {
    @Environment(AppModel.self) private var model
    let writer: DraftWriter
    @Binding var pickTime: Bool
    let close: () -> Void
    let send: (Date?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                IconButton("xmark", "Close", action: close)
                    .accessibilityHint("Keeps the draft in Review")
                Text(writer.title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Menu {
                    SendLaterChoices(picking: $pickTime) { send($0) }
                } label: {
                    BusyLabel(title: "Send", busy: writer.sending)
                } primaryAction: {
                    send(nil)
                }
                .buttonStyle(.square(.filled, small: true))
                .menuIndicator(.hidden)
                .disabled(!writer.canSend)
                .accessibilityHint("Hold to send later")
                .padding(.trailing, 9)
            }
            .padding(.horizontal, Look.margin - 9)
            .padding(.top, 10)
            if let from = model.sendsFrom {
                HStack(spacing: 0) {
                    Text("From")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: PhoneCompose.labels, alignment: .leading)
                    Text(from)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(minHeight: PhoneCompose.line)
                .padding(.horizontal, PhoneCompose.margin)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.bottom, 4)
    }
}

/// Along the top of the keyboard, under a thick line: the ways to format, writing it for you, and what to add.
private struct ComposeBar: View {
    let writer: DraftWriter
    let control: RichTextControl
    @Binding var pickPhotos: Bool
    @Binding var pickFiles: Bool
    @Binding var pickTime: Bool
    let send: (Date?) -> Void
    let discard: () -> Void

    private static let height: CGFloat = 52

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                Button("Photos", icon: "photo") { pickPhotos = true }
                Button("Files", icon: "folder") { pickFiles = true }
                Divider()
                Menu("Send later", icon: "clock") { SendLaterChoices(picking: $pickTime) { send($0) } }
                    .disabled(!writer.canSend)
                Divider()
                Button("Discard draft", icon: "trash", role: .destructive, action: discard)
            } label: {
                LineIcon("plus", size: 26)
            }
            .buttonStyle(IconButtonStyle(side: Self.height))
            .accessibilityLabel("Attach and more")
            if writer.canBeWritten { write }
            ScrollView(.horizontal) { FormatBar(control: control, side: Self.height - 6) }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .padding(.horizontal, 6)
        .frame(height: Self.height)
    }

    /// Has Tern write the reply, from what you've typed if there's anything.
    private var write: some View {
        Button { writer.writeForYou() } label: {
            if writer.drafting { ProgressView() } else { LineIcon("sparkles", size: 26) }
        }
        .buttonStyle(IconButtonStyle(side: Self.height))
        .keyboardShortcut("j", modifiers: .command)
        .disabled(writer.drafting)
        .accessibilityLabel(writer.drafting ? "Writing" : writer.isWritten ? "Try again" : "Write it for me")
    }
}

/// Above the bar while the text is what Tern wrote, untouched: another go, or back to your own.
private struct WrittenChoices: View {
    let writer: DraftWriter

    var body: some View {
        HStack(spacing: 8) {
            Button("Try again") { writer.writeForYou() }
                .disabled(writer.drafting)
            Button("Put back") { writer.putBack() }
            Spacer(minLength: 0)
        }
        .buttonStyle(.square(small: true))
        .padding(.horizontal, PhoneCompose.margin)
        .padding(.vertical, 12)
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
                .foregroundStyle(Color.problem)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Dismiss", icon: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
        }
        .padding(.horizontal, PhoneCompose.margin)
        .padding(.vertical, 12)
    }
}
