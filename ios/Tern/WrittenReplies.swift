import SwiftUI

// Replies Tern writes for you with AI, in both apps. The words land in the composer, or wait as a
// draft. Either way nothing goes out until you press Send.

#if os(macOS)
/// In every composer for a reply on the Mac; the phone has it in the bar. Has Tern write it, and puts back what was there.
struct WriteForMe: View {
    let writer: DraftWriter
    /// Whether ⌘J is for this email.
    var keys = true

    var body: some View {
        if writer.canBeWritten {
            HStack(spacing: 14) {
                Button { writer.writeForYou() } label: {
                    HStack(spacing: 6) {
                        if writer.drafting { ProgressView().controlSize(.small) } else { Image(systemName: "sparkles") }
                        Text(writer.drafting ? "Writing…" : writer.isWritten ? "Try again" : "Write it for me")
                    }
                }
                .keyboardShortcut(keys ? KeyboardShortcut("j", modifiers: .command) : nil)
                .disabled(writer.drafting || writer.sending)
                .help("Write this reply in your own style (⌘J)")
                .fixedSize()
                if writer.isWritten {
                    Button("Put back") { writer.putBack() }
                        .foregroundStyle(.secondary)
                        .help("Go back to what was here before")
                        .fixedSize()
                } else if !writer.drafting {
                    Text(writer.fields.body.isEmpty ? "Or first type what it should say, in a few words." : "From what you've typed.")
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
    }
}
#endif

/// Which AI model writes replies.
struct ReplyModelPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let replies = model.replies {
            AIModelPicker(title: "Write with", chosen: replies.model, providers: replies.providers) { id in
                Task { await model.setReplies(model: id) }
            }
        }
    }
}

extension RepliesStatus {
    /// What drafting ahead does, for the text beside its switch.
    static let aheadNote = "When an email needs an answer and you usually answer that person, a draft waits for you. Tern learns from the ones you send and the ones you throw away. Nothing goes out until you press Send."

    /// Who writes, and what they're shown.
    var modelNote: String {
        let provider = providers.first { $0.models.contains { $0.id == model } }
        let name = provider?.name ?? "the AI"
        switch ai {
        case "demo": return "In the demo, a made-up reply stands in for the AI's."
        case "connected": return "To write a reply in your style, \(name) gets the conversation, your signature and up to 8 emails you've sent."
        default: return "To have \(name) write replies, add its API key to the server as \(provider?.secret ?? "ANTHROPIC_API_KEY")."
        }
    }
}
