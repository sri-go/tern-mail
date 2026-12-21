import QuickLook
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// A file from an email, saved where Quick Look can read it.
enum AttachmentFile {
    /// Downloads the file into a folder of its own, under its own name.
    static func download(_ file: MailAttachment, from messageId: String, api: API) async throws -> URL {
        let data = try await api.attachment(messageId, file.partId)
        let folder = FileManager.default.temporaryDirectory.appending(path: "Attachments/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: safeName(file.filename), directoryHint: .notDirectory)
        try data.write(to: url)
        try quarantine(url)
        return url
    }

    /// The sender picks the name, so it can't be allowed to point at another folder or hide itself.
    static func safeName(_ name: String) -> String {
        var clean = name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-")
        while clean.hasPrefix(".") { clean.removeFirst() }
        clean = String(clean.prefix(200))
        return clean.isEmpty ? "Untitled" : clean
    }

    /// Marks the file as having come by email, so macOS checks it before anything in it can run.
    static func quarantine(_ url: URL) throws {
        #if os(macOS)
        var url = url
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment as String,
            kLSQuarantineAgentNameKey as String: "Tern",
        ]
        try url.setResourceValues(values)
        #endif
    }

    static func icon(_ mimeType: String, _ filename: String) -> String {
        let type = UTType(mimeType: mimeType) ?? UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .audiovisualContent) { return "play.rectangle" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .spreadsheet) { return "tablecells" }
        if type.conforms(to: .calendarEvent) { return "calendar" }
        if type.conforms(to: .emailMessage) { return "envelope" }
        return "doc"
    }

    static func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }
}

/// The files on an email. Click one to look at it; images already shown in the email's body are
/// tucked into a menu.
struct AttachmentList: View {
    @Environment(AppModel.self) private var model
    let message: Message
    @State private var loading: Set<String> = []
    @State private var preview: URL?

    var body: some View {
        let all = message.attachments ?? []
        let files = all.filter { !$0.inline }
        let embedded = all.filter(\.inline)
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !files.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 320), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(files) { chip($0) }
                    }
                }
                if !embedded.isEmpty {
                    Menu(embedded.count == 1 ? "1 image in the email" : "\(embedded.count) images in the email") {
                        ForEach(embedded) { file in
                            Button(file.filename) { open(file) }
                        }
                    }
                    .font(.caption)
                    .fixedSize()
                }
            }
            .quickLookPreview($preview)
        }
    }

    private func chip(_ file: MailAttachment) -> some View {
        HStack(spacing: 10) {
            Button { open(file) } label: {
                HStack(spacing: 10) {
                    Image(systemName: AttachmentFile.icon(file.mimeType, file.filename))
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.filename)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(AttachmentFile.size(file.size))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle(shrinks: false))
            .accessibilityLabel("Open \(file.filename)")
            if loading.contains(file.partId) {
                ProgressView().controlSize(.small)
            } else {
                #if os(macOS)
                Button { save(file) } label: { Image(systemName: "arrow.down.circle") }
                    .buttonStyle(.borderless)
                    .help("Save \(file.filename)…")
                    .accessibilityLabel("Save \(file.filename)")
                #endif
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 8))
        .help(file.filename)
    }

    private func open(_ file: MailAttachment) {
        fetch(file) { preview = $0 }
    }

    private func fetch(_ file: MailAttachment, then use: @escaping (URL) throws -> Void) {
        guard loading.insert(file.partId).inserted else { return }
        Task {
            do {
                try use(try await AttachmentFile.download(file, from: message.id, api: model.api))
            } catch {
                model.showProblem("Couldn't open \(file.filename): \(error.localizedDescription)")
            }
            loading.remove(file.partId)
        }
    }

    #if os(macOS)
    private func save(_ file: MailAttachment) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = AttachmentFile.safeName(file.filename)
        guard panel.runModal() == .OK, let target = panel.url else { return }
        fetch(file) { downloaded in
            // The panel has already asked about replacing a file that's there.
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: downloaded, to: target)
            model.show("Saved \(target.lastPathComponent)", actionId: nil)
        }
    }
    #endif
}

/// The files on an email being written, with the ones still uploading.
struct DraftFiles: View {
    let writer: DraftWriter

    var body: some View {
        if !writer.files.isEmpty || !writer.uploads.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(writer.files) { file in
                    row(file.filename, icon: AttachmentFile.icon(file.mimeType, file.filename),
                        detail: file.uploaded ? AttachmentFile.size(file.size) : "Didn't finish uploading. Remove it and attach it again.",
                        bad: !file.uploaded) {
                        Task { await writer.remove(file) }
                    }
                }
                ForEach(writer.uploads) { upload in
                    row(upload.filename, icon: "arrow.up.circle", detail: "Uploading, \(Int(upload.progress * 100))%", bad: false) {
                        writer.cancel(upload)
                    }
                }
            }
        }
    }

    private func row(_ name: String, icon: String, detail: String, bad: Bool, remove: @escaping () -> Void) -> some View {
        // A problem is a sentence, so it goes under the name instead of squeezing it out.
        let words = bad ? AnyLayout(VStackLayout(alignment: .leading, spacing: 1)) : AnyLayout(HStackLayout(spacing: 8))
        return HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            words {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(bad ? Color.red : Color.secondary)
                    .layoutPriority(1)
            }
            Spacer(minLength: 4)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    #if os(iOS)
                    .frame(width: 44, height: 44, alignment: .trailing)
                    .contentShape(.rect)
                    #endif
            }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Remove \(name)")
        }
        .font(.callout)
    }
}

/// Says that a draft carries more than its text shows.
struct DraftExtras: View {
    @Environment(AppModel.self) private var model
    let draft: Draft

    var body: some View {
        if draft.signature == true, model.signature?.isBlank == false {
            Label("Your signature goes below this", systemImage: "signature")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if draft.forwardOfMessageId != nil {
            Label("The forwarded email goes below this", systemImage: "arrowshape.turn.up.right")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let files = draft.attachments, !files.isEmpty {
            Label(files.map(\.filename).joined(separator: ", "), systemImage: "paperclip")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}
