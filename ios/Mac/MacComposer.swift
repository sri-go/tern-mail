import SwiftUI

/// Writing a new message, a reply or a forward, in the right pane. Closing it keeps what you wrote
/// as a draft. MacUI closes the writer, since this view also goes away when you only look elsewhere.
struct MacComposer: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let writer: DraftWriter

    var body: some View {
        MacComposePage(title: writer.title) {
            MacDraftForm(writer: writer, onEscape: close, takesFocus: true, discarded: { ui.finishWriting(writer) },
                         failed: { ui.sendFailed(writer, model: model) }, sent: { ui.finishWriting(writer) })
        } buttons: {
            Button("Pop out", icon: "rectangle.inset.bottomright.filled") { ui.dock() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .help("Write in the corner, to read other emails beside it (⇧⌘P)")
            Button("Close", icon: "xmark", action: close)
                .keyboardShortcut(.cancelAction)
                .help("Close and keep the draft (Esc)")
        }
        .disabled(writer.sending)
        .macFileDrop(writer)
        .task { await writer.start() }
    }

    /// Esc first puts away the people being offered for an address.
    private func close() {
        if writer.completing { writer.completing = false } else { ui.finishWriting(writer) }
    }
}

/// What a composer looks like in the right pane: the buttons for it along the top, and the form under them.
struct MacComposePage<Form: View, Buttons: View>: View {
    let title: String
    @ViewBuilder let form: Form
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(.softer)
                    .lineLimit(1)
                Spacer(minLength: 0)
                buttons
                    .buttonStyle(IconButtonStyle(side: 34))
            }
            .frame(minHeight: 34)
            .padding(.leading, MacReadingPane.side)
            .padding(.trailing, MacReadingPane.side - 7)
            .padding(.top, 24)
            .padding(.bottom, 12)
            form
        }
        .font(.system(size: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.paper)
    }
}

/// What every full-size composer is made of: who it's to, the text, its files, what went wrong, and
/// a row to send it from.
struct MacDraftForm: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Bindable var writer: DraftWriter
    let onEscape: (() -> Void)?
    /// Whether it opens ready to type: in To, or in the text when it already says who it's to.
    var takesFocus = false
    /// Whether it's the popped-out one, which is smaller and holds the buttons to close it and to move it back.
    var docked = false
    /// Said beside Send.
    var note: String?
    let discarded: () -> Void
    var failed: () -> Void = {}
    let sent: () -> Void
    @State private var control = RichTextControl()
    @State private var discarding = false
    /// Whether the cursor is in To, Cc, Bcc or Subject.
    @FocusState private var addressing: Bool
    @AppStorage("formatBarShown") private var formatting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Above the text, so the choices for an address drop down over it.
            RecipientFields(writer: writer, startsInTo: takesFocus && writer.fields.to.isEmpty, subjectSize: docked ? 24 : 38) {
                if docked { MacDockButtons { onEscape?() } }
            }
            .focused($addressing)
            .padding(.horizontal, side)
            .padding(.bottom, 14)
            .zIndex(1)
            Rule()
            RoomyText(spacing: 14) {
                RichTextEditor(content: $writer.fields.content, control: control, onFiles: writer.attach, onEscape: onEscape, hugs: true)
                    .overlay(alignment: .topLeading) {
                        if writer.fields.body.isEmpty {
                            Text("Write your message")
                                .font(.system(size: 14))
                                .foregroundStyle(.softer)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    // A text view keeps 5 points clear on each side; the lines around it don't.
                    .padding(.horizontal, -5)
                SignaturePreview(writer: writer)
            }
            .padding(.horizontal, side)
            .padding(.top, 18)
            .background {
                // The room below the text is for writing too.
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { control.focus() }
            }
            VStack(alignment: .leading, spacing: 12) {
                WriteForMe(writer: writer, keys: hasKeys)
                KeptHereNote(writer: writer)
                if writer.forwardOf != nil {
                    Label("The forwarded email goes below this.", icon: "arrowshape.turn.up.right")
                        .font(.system(size: 12))
                        .foregroundStyle(.softer)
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
                        .font(.system(size: 12))
                        .foregroundStyle(Color.problem)
                }
                if formatting {
                    MacFormatBar(control: control)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, -11)
                }
            }
            .padding(.horizontal, side)
            .padding(.vertical, 12)
            Rule()
            bar
                .padding(.horizontal, side)
        }
        .disabled(writer.sending)
        .task {
            guard takesFocus, !writer.fields.to.isEmpty else { return }
            // SwiftUI drops a focus change made while the text is still appearing, so wait a beat.
            try? await Task.sleep(for: .milliseconds(60))
            control.focus()
        }
        .onChange(of: control.focused || addressing, initial: true) {
            if docked { ui.dockFocused = control.focused || addressing }
        }
        .onChange(of: ui.dockFocus) { if docked { control.focus() } }
    }

    private var side: CGFloat { docked ? 24 : MacReadingPane.side }

    /// Whether ⌘Return, ⇧⌘A and ⌘J are for this email. With one popped out there can be two on screen,
    /// and the wrong one must never go out.
    private var hasKeys: Bool { docked == ui.dockFocused }

    private var bar: some View {
        HStack(spacing: 8) {
            Button { send() } label: { BusyLabel(title: "Send", busy: writer.sending) }
            .buttonStyle(.filled)
            .fixedSize()
            .keyboardShortcut(hasKeys ? .send : nil)
            .disabled(!writer.canSend)
            .help("Send (⌘Return)")
            SendLaterMenu(inWords: true) { send(at: $0) }
                .menuStyle(.button)
                .buttonStyle(.outlined)
                .disabled(!writer.canSend)
            Spacer(minLength: 0)
            if let from = model.sendsFrom.map({ "From \($0)" }) {
                // With several accounts, which one this goes out from. In a narrow window both ends of the
                // address still show, and all of it on hover.
                Text(from)
                    .font(.system(size: 12))
                    .foregroundStyle(.softer)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(from)
                    .padding(.trailing, 8)
            } else if let note {
                // Only where there's room for all of it.
                ViewThatFits(in: .horizontal) {
                    Text(note)
                        .font(.system(size: 12))
                        .foregroundStyle(.softer)
                        .fixedSize()
                        .padding(.trailing, 8)
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            Button { formatting.toggle() } label: {
                Text("Aa")
                    .font(.system(size: 15))
            }
            .buttonStyle(IconButtonStyle(on: formatting))
            .help(formatting ? "Hide the format controls" : "Font, size, color and more")
            .accessibilityLabel("Format controls")
            .accessibilityAddTraits(formatting ? .isSelected : [])
            MacAttachButton(writer: writer, keys: hasKeys)
            Button {
                // Throwing it away can't be undone, and this is a small target beside others.
                if writer.worthKeeping { discarding = true } else { discard() }
            } label: { LineIcon("trash", size: 18) }
                .help("Discard")
                .accessibilityLabel("Discard")
                .confirmationDialog("Discard this draft?", isPresented: $discarding) {
                    Button("Discard", role: .destructive, action: discard)
                } message: {
                    Text("You can't get it back.")
                }
        }
        .buttonStyle(IconButtonStyle())
        .font(.system(size: 14))
        .frame(height: 64)
    }

    private func send(at: Date? = nil) {
        Task { if await writer.send(at: at) { sent() } else { failed() } }
    }

    private func discard() {
        Task {
            await writer.discard()
            discarded()
        }
    }
}

/// The text with the signature right below it. Together they take all the room there is; a long message
/// grows as far as it can, and then the text scrolls.
private struct RoomyText: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let heights = heights(proposal, subviews)
        let used = heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1))
        return CGSize(width: proposal.width ?? 0, height: max(used, proposal.height ?? used))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for (view, height) in zip(subviews, heights(ProposedViewSize(bounds.size), subviews)) {
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height + spacing
        }
    }

    private func heights(_ proposal: ProposedViewSize, _ subviews: Subviews) -> [CGFloat] {
        guard let text = subviews.first else { return [] }
        let rest = subviews.dropFirst().map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).height }
        let left = proposal.height.map { max(60, $0 - rest.reduce(0) { $0 + $1 + spacing }) }
        return [text.sizeThatFits(ProposedViewSize(width: proposal.width, height: left)).height] + rest
    }
}

extension KeyboardShortcut {
    static let send = KeyboardShortcut(.return, modifiers: .command)
}

struct MacAttachButton: View {
    let writer: DraftWriter
    /// Whether ⇧⌘A is for this email.
    var keys = true
    @State private var picking = false

    var body: some View {
        Button { picking = true } label: { LineIcon("paperclip", size: 18) }
            .buttonStyle(IconButtonStyle())
            .keyboardShortcut(keys ? KeyboardShortcut("a", modifiers: [.command, .shift]) : nil)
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

// ---------- popped out ----------

/// The email being written, as a card in the window's bottom right corner. The mail behind it works
/// as ever, so its keys are only for when you're typing in it.
struct MacDockedComposer: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let writer: DraftWriter

    var body: some View {
        GeometryReader { window in
            // Half the window or so, to leave room to read and reply behind it.
            let height = min(max(380, window.size.height * 0.55), 500)
            MacDraftForm(writer: writer, onEscape: close, takesFocus: true, docked: true, discarded: { ui.finishWriting(writer) },
                         failed: { ui.sendFailed(writer, model: model) }, sent: { ui.finishWriting(writer) })
                .padding(.top, 18)
                // The frame runs off the bottom of the window, so it stands on its edge.
                .frame(width: 600, height: height, alignment: .top)
                .background(Color.paper)
                .overlay {
                    Rectangle().strokeBorder(Color.line, lineWidth: Look.line)
                        .padding(.bottom, -Look.line)
                        .allowsHitTesting(false)
                }
                // Clicks between the fields stay here, rather than land on the email behind.
                .contentShape(.rect)
                .onTapGesture {}
                .onExitCommand(perform: close)
                .macFileDrop(writer)
                .task { await writer.start() }
                .onChange(of: height, initial: true) { ui.dockHeight = height }
                .padding(.trailing, 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
    }

    /// Esc first puts away the people being offered for an address.
    private func close() {
        if writer.completing { writer.completing = false } else { ui.finishWriting(writer) }
    }
}

/// At the end of a popped-out email's first line.
private struct MacDockButtons: View {
    @Environment(MacUI.self) private var ui
    let close: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button("Move back", icon: "arrow.up.left.and.arrow.down.right") { ui.resumeWriting() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .help("Move back to the right pane (⇧⌘P)")
            Button("Close", icon: "xmark", action: close)
                .help("Close and keep the draft (Esc)")
        }
        .buttonStyle(IconButtonStyle())
    }
}
