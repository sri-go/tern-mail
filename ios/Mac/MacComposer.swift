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
            Button("Open in its own window", systemImage: "macwindow.on.rectangle") { ui.popOut(writer) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .help("Write in a window of its own, to read other emails beside it (⇧⌘P)")
            Button("Close", systemImage: "xmark", action: close)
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

/// What a composer looks like in the right pane: a card under its title, as tall as what's in it.
struct MacComposePage<Card: View, Buttons: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    @ViewBuilder let card: Card
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 18) {
                Text(title)
                    .font(.system(size: 26))
                    .lineLimit(1)
                Spacer(minLength: 0)
                buttons
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.system(size: 15))
            }
            .padding(.horizontal, 32)
            card
                .padding(.horizontal, 32)
                .padding(.top, 24)
                .background {
                    MacComposeColors.card(scheme)
                        .clipShape(.rect(cornerRadius: 10))
                        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.12), radius: 12, y: 4)
                }
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
        }
        .frame(maxWidth: 800)
        .padding(EdgeInsets(top: 24, leading: 28, bottom: 28, trailing: 28))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(MacComposeColors.page(scheme))
    }
}

/// The card stands out from the page behind it: white on a faint gray, or lighter in the dark.
enum MacComposeColors {
    static func page(_ scheme: ColorScheme) -> some View {
        Color(nsColor: .textBackgroundColor)
            .overlay(Color.black.opacity(scheme == .dark ? 0 : 0.035))
            .ignoresSafeArea()
    }

    static func card(_ scheme: ColorScheme) -> some View {
        Color(nsColor: .textBackgroundColor)
            .overlay(Color.white.opacity(scheme == .dark ? 0.055 : 0))
    }
}

/// What every full-size composer is made of: who it's to, the text, its files, what went wrong, and
/// a row to send it from.
struct MacDraftForm: View {
    @Bindable var writer: DraftWriter
    let onEscape: (() -> Void)?
    /// Whether it opens ready to type: in To, or in the text when it already says who it's to.
    var takesFocus = false
    /// Whether it takes all the height there is, as in a window of its own, rather than as much as the text needs.
    var fills = false
    /// Said beside Send.
    var note: String?
    let discarded: () -> Void
    var failed: () -> Void = {}
    let sent: () -> Void
    @State private var control = RichTextControl()
    @State private var discarding = false
    @AppStorage("formatBarShown") private var formatting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Above the text, so the choices for an address drop down over it.
            RecipientFields(writer: writer, startsInTo: takesFocus && writer.fields.to.isEmpty)
                .padding(.bottom, 18)
                .zIndex(1)
            RoomyText(roomy: fills ? .infinity : 250, spacing: 14) {
                RichTextEditor(content: $writer.fields.content, control: control, onFiles: writer.attach, onEscape: onEscape, hugs: true)
                    .overlay(alignment: .topLeading) {
                        if writer.fields.body.isEmpty {
                            Text("Write your message")
                                .font(.system(size: 14))
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    // A text view keeps 5 points clear on each side; the lines around it don't.
                    .padding(.horizontal, -5)
                SignaturePreview(writer: writer)
            }
            .background {
                // The room below the text is for writing too.
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { control.focus() }
            }
            VStack(alignment: .leading, spacing: 12) {
                KeptHereNote(writer: writer)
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
                if formatting {
                    MacFormatBar(control: control)
                        .padding(5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 8))
                        .padding(.horizontal, -11)
                }
            }
            .padding(.vertical, 12)
            Divider()
            bar
        }
        .disabled(writer.sending)
        .task {
            guard takesFocus, !writer.fields.to.isEmpty else { return }
            // SwiftUI drops a focus change made while the text is still appearing, so wait a beat.
            try? await Task.sleep(for: .milliseconds(60))
            control.focus()
        }
    }

    private var bar: some View {
        HStack(spacing: 22) {
            Button { send() } label: {
                BusyLabel(title: "Send", busy: writer.sending)
                    .fontWeight(.semibold)
                    .foregroundStyle(writer.canSend ? .primary : .tertiary)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!writer.canSend)
            .help("Send (⌘Return)")
            SendLaterMenu(inWords: true) { send(at: $0) }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .foregroundStyle(writer.canSend ? .secondary : .tertiary)
                .disabled(!writer.canSend)
            Spacer(minLength: 0)
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Button { formatting.toggle() } label: {
                Text("Aa")
                    .font(.system(size: 16))
                    .foregroundStyle(formatting ? Color.accentColor : Color.secondary)
            }
            .help(formatting ? "Hide the format controls" : "Font, size, color and more")
            .accessibilityLabel("Format controls")
            .accessibilityAddTraits(formatting ? .isSelected : [])
            MacAttachButton(writer: writer)
            Button {
                // Throwing it away can't be undone, and this is a small target beside others.
                if writer.worthKeeping { discarding = true } else { discard() }
            } label: { Image(systemName: "trash") }
                .help("Discard")
                .accessibilityLabel("Discard")
                .confirmationDialog("Discard this draft?", isPresented: $discarding) {
                    Button("Discard", role: .destructive, action: discard)
                } message: {
                    Text("You can't get it back.")
                }
        }
        .buttonStyle(.borderless)
        .font(.system(size: 14))
        .frame(height: 54)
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

/// The text with the signature right below it. Together they take at least `roomy` where there is
/// that much, so a short message still has room around it; a long one grows as far as it can, and
/// then the text scrolls.
private struct RoomyText: Layout {
    let roomy: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let heights = heights(proposal, subviews)
        let used = heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1))
        return CGSize(width: proposal.width ?? 0, height: max(used, min(roomy, proposal.height ?? used)))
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

// ---------- a window of its own ----------

/// An email being written beside the main window rather than in it. MacUI holds the writer; closing
/// the window keeps the draft, as closing the composer does.
struct MacComposeWindow: View {
    static let id = "compose"

    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismissWindow) private var dismissWindow
    let writerId: UUID?

    var body: some View {
        if let writer = ui.windows.first(where: { $0.id == writerId }) {
            MacDraftForm(writer: writer, onEscape: { close(writer) }, takesFocus: true, fills: true, discarded: { ui.finishWriting(writer) },
                         failed: { ui.sendFailed(writer, model: model) }, sent: { ui.finishWriting(writer) })
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(MacComposeColors.card(scheme).ignoresSafeArea())
                .macFileDrop(writer)
                .task { await writer.start() }
                .navigationTitle(writer.fields.subject.isEmpty ? writer.title : writer.fields.subject)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Move to the main window", systemImage: "arrow.down.right.and.arrow.up.left") { ui.popIn(writer) }
                            .keyboardShortcut("p", modifiers: [.command, .shift])
                            .help("Move back to the main window (⇧⌘P)")
                            .disabled(writer.sending)
                    }
                }
                .background {
                    Button("Close") { close(writer) }
                        .keyboardShortcut(.cancelAction)
                        .opacity(0)
                        .accessibilityHidden(true)
                    ComposeWindowSetup { ui.windowClosed(writer) }
                }
        } else {
            // Sent, closed or moved back.
            Color.clear.onAppear { dismissWindow() }
        }
    }

    private func close(_ writer: DraftWriter) {
        if writer.completing { writer.completing = false } else { ui.finishWriting(writer) }
    }
}

/// Keeps the window above Tern's main one, so clicking an email there doesn't cover what you're
/// writing, but not above other apps. Says when it's closed.
private struct ComposeWindowSetup: NSViewRepresentable {
    let closed: () -> Void

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.closed = closed
        return view
    }

    func updateNSView(_ view: Probe, context: Context) { view.closed = closed }

    final class Probe: NSView {
        var closed: () -> Void = {}

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            window.level = NSApp.isActive ? .floating : .normal
            window.tabbingMode = .disallowed
            // With the main window in full screen, it opens over it rather than on another desktop.
            window.collectionBehavior.remove(.fullScreenPrimary)
            window.collectionBehavior.insert(.fullScreenAuxiliary)
            center.addObserver(self, selector: #selector(float), name: NSApplication.didBecomeActiveNotification, object: nil)
            center.addObserver(self, selector: #selector(sink), name: NSApplication.didResignActiveNotification, object: nil)
            center.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: window)
        }

        @objc private func float() { window?.level = .floating }
        @objc private func sink() { window?.level = .normal }
        @objc private func closing() { closed() }
    }
}
