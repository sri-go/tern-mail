import SwiftUI

/// Your signature, shown under the text of an email being written, just as it will go out. It can be
/// left off this one email.
struct SignaturePreview: View {
    @Environment(AppModel.self) private var model
    @Bindable var writer: DraftWriter

    var body: some View {
        if let signature = model.signature, !signature.isBlank {
            if writer.fields.signature {
                HStack(alignment: .top, spacing: 8) {
                    Text(signature.attributed)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { writer.fields.signature = false } label: { LineIcon("xmark", size: 18) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Leave your signature off this email")
                        .accessibilityLabel("Leave your signature off this email")
                }
            } else {
                Button("Add your signature", icon: "signature") { writer.fields.signature = true }
                    .buttonStyle(.borderless)
                    .font(.callout)
            }
        }
    }
}

/// Writing your signature, in Settings on both apps. It saves as you type.
struct SignatureEditor: View {
    static let help = "Goes below every email you send, including drafts your agents write. You can leave it off as you write one."

    @Environment(AppModel.self) private var model
    @State private var content = RichText()
    /// What the server has. Nil until it loads, and until then nothing is saved over it.
    @State private var saved: RichText?
    @State private var problem: String?
    let control: RichTextControl

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if os(macOS)
            // Plain text on the card, like the composer's, with its format controls.
            RichTextEditor(content: $content, control: control, hugs: true)
                .overlay(alignment: .topLeading) {
                    if saved != nil, content.text.isEmpty {
                        Text("Write your signature")
                            .font(.system(size: 14))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                // A text view keeps 5 points clear on each side; the lines around it don't.
                .padding(.horizontal, -5)
                .disabled(saved == nil)
                .frame(minHeight: 64, alignment: .top)
                .background {
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { control.focus() }
                }
            MacFormatBar(control: control)
                .padding(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.05), in: .rect)
                .padding(.horizontal, -11)
            #else
            RichTextEditor(content: $content, control: control, minHeight: 120)
                .disabled(saved == nil)
            #endif
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(Color.problem)
            }
        }
        .task {
            await model.loadWritingHelp()
            guard saved == nil else { return }
            guard let signature = model.signature else {
                problem = "Couldn't load your signature. Close Settings and open it again."
                return
            }
            content = signature
            saved = signature
        }
        .task(id: content) {
            try? await Task.sleep(for: .seconds(0.8))
            if !Task.isCancelled { await save() }
        }
        .onDisappear { Task { await save() } }
    }

    private func save() async {
        guard let before = saved, content != before else { return }
        let now = content
        saved = now
        problem = await model.setSignature(now)
        if problem != nil, saved == now { saved = before }
    }
}

#if os(iOS)
struct SignaturePage: View {
    @State private var control = RichTextControl()

    var body: some View {
        Form {
            Section {
                SignatureEditor(control: control)
            } footer: {
                Text(SignatureEditor.help)
            }
        }
        .formStyle(.paper)
        .paperPage("Signature")
        .phoneFormatBar(control)
    }
}

extension View {
    /// The format buttons above the keyboard, while you're writing in the text they belong to.
    func phoneFormatBar(_ control: RichTextControl) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if control.focused {
                VStack(spacing: 0) {
                    Rule()
                    FormatBar(control: control)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                }
                .background(Color.paper)
            }
        }
    }
}
#endif
