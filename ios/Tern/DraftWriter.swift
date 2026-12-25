import Foundation
import Observation
import UniformTypeIdentifiers

/// What a composer opens on: a new message, a reply, a forward, or a draft to carry on with.
struct ComposeContext {
    var threadId: String?
    var draftId: Int?
    /// The email being passed on, for a forward.
    var forwardOf: String?
    /// The email a reply answers, when you picked one. Otherwise it's the thread's newest.
    var answering: String?
    var to = ""
    var cc = ""
    var bcc = ""
    var subject = ""
    var body = ""
    var marks: [Mark] = []
    var signature = true
    var files: [DraftAttachment] = []
    /// Files to copy over from the email being forwarded. Nil when Tern couldn't list them.
    var filesToCopy: [MailAttachment]? = []
    /// Its composer's id, the same each time an email that waits on this device is opened.
    var id = UUID()
    /// It has words the server doesn't.
    var unsaved = false
}

extension ComposeContext {
    init(_ draft: Draft) {
        self.init(threadId: draft.threadId, draftId: draft.id, forwardOf: draft.forwardOfMessageId, to: draft.to, cc: draft.cc, bcc: draft.bcc ?? "",
                  subject: draft.subject, body: draft.body, marks: draft.marks ?? [], signature: draft.signature ?? true, files: draft.attachments ?? [])
    }

    init(forwarding message: Message) {
        let subject = message.subject.trimmingCharacters(in: .whitespaces)
        let lower = subject.lowercased()
        self.init(threadId: message.threadId, forwardOf: message.id,
                  subject: lower.hasPrefix("fwd:") || lower.hasPrefix("fw:") ? subject : "Fwd: \(subject)", filesToCopy: message.attachments)
    }
}

/// One email being written, behind every composer on the Mac and the phone. It saves to the
/// server about a second after you stop typing, puts files on the draft, and sends it.
@Observable
final class DraftWriter: Identifiable {
    struct Fields: Equatable {
        var to = ""
        var cc = ""
        var bcc = ""
        var subject = ""
        var body = ""
        /// The body's formatting.
        var marks: [Mark] = []
        /// Whether your signature goes below it.
        var signature = true

        var content: RichText {
            get { RichText(text: body, marks: marks) }
            set { (body, marks) = (newValue.text, newValue.marks) }
        }

        var hasRecipient: Bool { [to, cc, bcc].contains { !Addresses.trimmed($0).isEmpty } }

        var json: [String: Any] {
            ["to": Addresses.trimmed(to), "cc": Addresses.trimmed(cc), "bcc": Addresses.trimmed(bcc), "subject": subject, "body": body,
             "marks": marks.map(\.json), "signature": signature]
        }
    }

    /// A file on its way up. It joins `files` once the server has all of it.
    struct Upload: Identifiable {
        let id = UUID()
        let filename: String
        var progress = 0.0
    }

    /// Gmail takes 25 MB; the server stops a little short of that.
    static let maxBytes = 20 * 1024 * 1024
    /// The size of one piece of a file. Divisible by three, so the pieces' base64 joins up.
    private static let chunkBytes = 1_026_000

    let id: UUID
    let threadId: String?
    let forwardOf: String?
    private let answering: String?
    private(set) var draftId: Int?
    var fields: Fields {
        didSet {
            guard fields != oldValue else { return }
            // What you type wins over what Tern was about to put there.
            if fields.body != oldValue.body { stopWriting() }
            changed()
        }
    }
    private(set) var files: [DraftAttachment]
    private(set) var uploads: [Upload] = []
    private(set) var sending = false
    var error: String?
    /// There's no connection, so what you've written is saved on this device for now.
    private(set) var keptHere = false
    /// Whether an address field is offering people to pick from.
    var completing = false

    /// A reply Tern wrote: its text, what it was asked to say, and what was here before.
    private struct Written {
        let text: String
        let note: String
        let before: RichText
    }
    private var written: Written?
    private var writing: Task<Void, Never>?

    @ObservationIgnored private let model: AppModel
    /// The forwarded email's files that aren't on the draft yet. Nil when Tern couldn't list them.
    @ObservationIgnored private var filesToCopy: [MailAttachment]?
    /// The fields as this composer opened, to tell whether you've added anything.
    @ObservationIgnored private let initial: Fields
    /// The fields as the server has them.
    private var saved: Fields
    /// Whether the draft was there before this composer, so closing it never throws it away.
    @ObservationIgnored private let resumed: Bool
    /// Files that came along with a forward, rather than ones you added.
    @ObservationIgnored private var copied: Set<Int> = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var finished = false
    @ObservationIgnored private var typingPause: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Error>?
    /// The last saves of composers that have closed, by draft.
    private static var closing: [Int: Task<Void, Never>] = [:]
    private var jobs = 0
    @ObservationIgnored private var copying = false

    init(_ context: ComposeContext, model: AppModel) {
        let start = Fields(to: context.to, cc: context.cc, bcc: context.bcc, subject: context.subject, body: context.body,
                           marks: context.marks, signature: context.signature)
        self.model = model
        id = context.id
        threadId = context.threadId
        forwardOf = context.forwardOf
        answering = context.answering
        draftId = context.draftId
        filesToCopy = context.filesToCopy
        resumed = context.draftId != nil || context.unsaved
        initial = start
        saved = context.unsaved ? Fields() : start
        files = context.files
        fields = start
    }

    var title: String {
        if forwardOf != nil { return "Forward" }
        if threadId != nil { return "Reply" }
        return resumed ? "Edit draft" : "New message"
    }

    /// Files are still being read or uploaded, so sending would leave them behind.
    var busy: Bool { jobs > 0 }

    /// Something here isn't on the server yet, so quitting now would lose it.
    var unsaved: Bool { fields != saved || busy }

    var canSend: Bool {
        let something = !Self.blank(fields.body) || forwardOf != nil || !files.isEmpty || (threadId == nil && !Self.blank(fields.subject))
        return !sending && !busy && !drafting && fields.hasRecipient && something
    }

    private static func blank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Whether you've put anything in worth saving. A reply opened and left alone isn't a draft.
    var worthKeeping: Bool {
        // A file you're adding counts before it's up; a forward's own files don't.
        if busy, forwardOf == nil { return true }
        // Nobody but you puts people in Bcc.
        if resumed || !Self.blank(fields.body) || !Self.blank(fields.bcc) || files.contains(where: { !copied.contains($0.id) }) { return true }
        // A reply fills in its own recipients and subject, so those alone don't count.
        let addressed = threadId == nil || forwardOf != nil
        return addressed && (fields.to != initial.to || fields.cc != initial.cc || fields.subject != initial.subject)
    }

    // ---------- opening ----------

    /// Run when the composer appears: brings a saved draft up to date, or copies a forward's files.
    func start() async {
        guard !started else { return }
        started = true
        Task { await model.loadWritingHelp() }
        if let draftId {
            // Another device may have carried on with it since this list was loaded.
            // A composer that just closed on it may still be saving.
            await Self.closing[draftId]?.value
            if let fresh = try? await model.api.draft(draftId), fields == saved {
                let context = ComposeContext(fresh)
                let latest = Fields(to: context.to, cc: context.cc, bcc: context.bcc, subject: context.subject, body: context.body,
                                    marks: context.marks, signature: context.signature)
                saved = latest
                fields = latest
                if jobs == 0 { files = fresh.attachments ?? [] }
            }
        }
        await copyFiles()
    }

    /// Fills in who a reply goes to, once the server has worked it out.
    func address(to: String, cc: String, subject: String) {
        fields.to = to
        fields.cc = cc
        fields.subject = subject
    }

    /// People who fit what's being typed in one address field, leaving out those already on the email.
    func suggestions(for text: String, from contacts: [Contact], limit: Int) -> [Contact] {
        let used = Set([fields.to, fields.cc, fields.bcc].flatMap(Addresses.emails))
        return Addresses.matches(Addresses.typing(text), in: contacts, without: used, limit: limit)
    }

    // ---------- written for you ----------

    /// Tern can write replies, not new emails or forwards.
    var canBeWritten: Bool { threadId != nil && forwardOf == nil }
    /// Tern is writing the reply. Typing meanwhile stops it.
    var drafting: Bool { writing != nil }
    /// What's here is what Tern wrote, and you haven't changed it.
    var isWritten: Bool { written.map { $0.text == fields.body } ?? false }

    /// Has Tern write the reply in your style, saying what you've typed so far, if anything.
    /// Asked again on its own words, it has another go at the same.
    func writeForYou() {
        guard canBeWritten, let threadId, !drafting, !sending, !finished else { return }
        let last = isWritten ? written : nil
        let note = last?.note ?? fields.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let before = last?.before ?? fields.content
        error = nil
        writing = Task {
            do {
                let text = try await model.api.writeReply(threadId, note: note)
                guard !Task.isCancelled else { return }
                writing = nil
                fields.content = RichText(text: text)
                written = Written(text: text, note: note, before: before)
            } catch {
                guard !Task.isCancelled else { return }
                writing = nil
                self.error = error.localizedDescription
            }
        }
    }

    /// Swaps what Tern wrote for what was here before.
    func putBack() {
        guard isWritten, let written else { return }
        self.written = nil
        fields.content = written.before
    }

    private func stopWriting() {
        writing?.cancel()
        writing = nil
    }

    // ---------- saving ----------

    private func changed() {
        guard !finished else { return }
        typingPause?.cancel()
        typingPause = Task {
            try? await Task.sleep(for: .seconds(1))
            while !Task.isCancelled, worthKeeping, fields != saved {
                do {
                    return try await save()
                } catch let error as APIError where error.unreachable {
                    guard !Task.isCancelled else { return }
                    keepHere()
                    try? await Task.sleep(for: .seconds(10))
                } catch {
                    if !finished { self.error = "Not saved yet: \(error.localizedDescription)" }
                    return
                }
            }
        }
    }

    /// Saves what you've written on this device, until the server can have it.
    private func keepHere() {
        guard !finished else { return }
        keptHere = true
        model.writing.insert(id)
        model.wait(for: waiting())
    }

    private func waiting(sending: Bool = false, at: Date? = nil) -> WaitingEmail {
        WaitingEmail(id: id, threadId: threadId, forwardOf: forwardOf, answering: answering, draftId: draftId, to: Addresses.trimmed(fields.to), cc: Addresses.trimmed(fields.cc),
                     bcc: Addresses.trimmed(fields.bcc), subject: fields.subject, content: fields.content, signature: fields.signature, files: files,
                     filesToCopy: filesToCopy ?? [], sending: sending, sendAt: at)
    }

    /// Puts an email that waited for a connection on the server, with its files. Throws if it has to wait longer.
    func upload() async throws {
        try await save()
        await copyFiles()
        model.filed(id, files: files, left: filesToCopy ?? [])
        if let error { throw APIError(message: error, status: 400) }
        if filesToCopy?.isEmpty == false { throw APIError.unreachable }
    }

    /// Writes the draft to the server, making it first if need be. One save runs at a time.
    private func save() async throws {
        while let running = saveTask { _ = try? await running.value }
        guard !finished, draftId == nil || fields != saved else { return }
        let task = Task {
            defer { saveTask = nil }
            let now = fields
            let draft: Draft
            if let draftId {
                draft = try await model.api.updateDraft(draftId, now)
            } else {
                draft = try await model.api.createDraft(threadId: threadId, forwardOf: forwardOf, answering: answering, now)
                draftId = draft.id
            }
            saved = now
            keptHere = false
            model.saved(id, as: draft.id)
            if error?.hasPrefix("Not saved yet") == true { error = nil }
            await model.savedDraft(draft)
        }
        saveTask = task
        try await task.value
    }

    /// Called when the composer goes away. Keeps what you wrote as a draft, trying again for a
    /// while if the server can't be reached, or clears up a draft with nothing in it.
    func close(quietly: Bool = false) {
        typingPause?.cancel()
        stopWriting()
        guard !finished, !sending else { return }
        guard worthKeeping else {
            // Only a forward gets this far with a draft: the one made to hold its files.
            if draftId != nil || jobs > 0 || saveTask != nil { Task { await discard() } }
            model.dropWaiting(id)
            return
        }
        let news = !quietly && (!resumed || fields != saved)
        let last = Task {
            for attempt in 0..<60 {
                do {
                    if fields != saved || draftId == nil { try await save() }
                    if news { model.show("Draft saved in Review", actionId: nil) }
                    if filesToCopy?.isEmpty == false {
                        // The forwarded email's files still wait for a connection.
                        model.wait(for: waiting())
                        model.writing.remove(id)
                    } else {
                        model.dropWaiting(id)
                    }
                    return
                } catch let error as APIError where error.unreachable {
                    keepHere()
                    model.writing.remove(id)
                    if news { model.show("Draft saved on this device", actionId: nil) }
                    return
                } catch let error as APIError where (400..<500).contains(error.status) {
                    model.showProblem("Couldn't save your draft: \(error.message)")
                    model.writing.remove(id)
                    return
                } catch {
                    if attempt == 0 { model.showProblem("Couldn't save your draft yet. Tern will keep trying while it's open.") }
                    try? await Task.sleep(for: .seconds(10))
                }
            }
        }
        if let draftId { Self.closing[draftId] = last }
    }

    func discard() async {
        typingPause?.cancel()
        stopWriting()
        finished = true
        uploads = []
        model.dropWaiting(id)
        while let running = saveTask { _ = try? await running.value }
        if let draftId { await model.discardDraft(draftId) }
    }

    // ---------- sending ----------

    /// Sends it, now or at `at`. Returns whether it's on its way, so the composer can close; if not, `error` says why.
    func send(at: Date? = nil) async -> Bool {
        guard canSend else { return false }
        sending = true
        error = nil
        typingPause?.cancel()
        defer { sending = false }
        do {
            if Connection.shared.offline { throw APIError.unreachable }
            // Twice at most: what was typed while the first save ran goes in the second.
            try await save()
            if fields != saved { try await save() }
            // The forwarded email's files, if there was no connection to copy them.
            await copyFiles()
            // One that couldn't come along: say so, rather than send the email without it.
            if error != nil { return false }
            if filesToCopy?.isEmpty == false { throw APIError.unreachable }
            guard let draftId else { return false }
            try await model.sendDraft(draftId, at: at)
            finished = true
            model.dropWaiting(id)
            return true
        } catch let error as APIError where error.unreachable {
            model.queue(waiting(sending: true, at: at))
            finished = true
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    // ---------- files ----------

    func attach(_ urls: [URL]) {
        job {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let name = url.lastPathComponent
                let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
                if info?.isDirectory == true {
                    self.complain("\(name) is a folder. Compress it first, then attach the zip.")
                    continue
                }
                guard self.fits(info?.fileSize ?? 0, name) else { continue }
                do {
                    let data = try await Task.detached { try Data(contentsOf: url) }.value
                    let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                    _ = await self.upload(name, type: type ?? "application/octet-stream", data: data)
                } catch {
                    self.complain("Couldn't read \(name): \(error.localizedDescription)")
                }
            }
        }
    }

    /// Attaches something that isn't a file yet, such as a photo from the library.
    func attach(name: String, type: String, load: @escaping () async throws -> Data?) {
        job {
            do {
                guard let data = try await load() else { return self.complain("Couldn't read \(name).") }
                _ = await self.upload(name, type: type, data: data)
            } catch {
                self.complain("Couldn't read \(name): \(error.localizedDescription)")
            }
        }
    }

    func remove(_ file: DraftAttachment) async {
        guard let draftId else { return }
        do {
            try await model.api.removeAttachment(draftId, file.id)
            files.removeAll { $0.id == file.id }
        } catch {
            complain("Couldn't remove \(file.filename): \(error.localizedDescription)")
        }
    }

    /// The upload notices it's gone after its current piece, and takes the file off the draft.
    func cancel(_ upload: Upload) {
        uploads.removeAll { $0.id == upload.id }
    }

    private func job(_ work: @escaping () async -> Void) {
        jobs += 1
        Task {
            await work()
            jobs -= 1
        }
    }

    private func complain(_ text: String) {
        error = [error, text].compactMap { $0 }.joined(separator: "\n")
    }

    private func fits(_ size: Int, _ name: String) -> Bool {
        if files.reduce(size, { $0 + $1.size }) <= Self.maxBytes { return true }
        complain("\(name) is too big. Attachments can add up to 20 MB on one email.")
        return false
    }

    /// Copies what's left of a forwarded email's files. Those there's no connection for stay for next time.
    private func copyFiles() async {
        guard let messageId = forwardOf else { return }
        guard let files = filesToCopy else {
            filesToCopy = []
            complain("Tern couldn't check whether that email has files. If it does, they won't be forwarded.")
            return
        }
        guard !files.isEmpty, !copying else { return }
        copying = true
        jobs += 1
        defer {
            jobs -= 1
            copying = false
        }
        for file in files {
            guard !finished else { return }
            guard fits(file.size, file.filename) else {
                filesToCopy?.removeAll { $0.id == file.id }
                continue
            }
            do {
                let data = try await model.api.attachment(messageId, file.partId)
                if let added = await upload(file.filename, type: file.mimeType, data: data, contentId: file.inline ? file.contentId : nil) {
                    copied.insert(added.id)
                } else if Connection.shared.offline {
                    return
                }
                filesToCopy?.removeAll { $0.id == file.id }
            } catch let error as APIError where error.unreachable {
                return
            } catch {
                filesToCopy?.removeAll { $0.id == file.id }
                complain("Couldn't bring \(file.filename) along: \(error.localizedDescription)")
            }
        }
    }

    private func upload(_ name: String, type: String, data: Data, contentId: String? = nil) async -> DraftAttachment? {
        guard !finished, fits(data.count, name) else { return nil }
        let item = Upload(filename: name)
        uploads.append(item)
        defer { uploads.removeAll { $0.id == item.id } }
        var started: (draft: Int, file: Int)?
        do {
            if draftId == nil { try await save() }
            guard let draftId else { return nil }
            var file = try await model.api.addAttachment(draftId, filename: name, mimeType: type, size: data.count, contentId: contentId)
            started = (draftId, file.id)
            var seq = 0
            for offset in stride(from: 0, to: data.count, by: Self.chunkBytes) {
                guard uploads.contains(where: { $0.id == item.id }) else { throw CancellationError() }
                let piece = data.subdata(in: offset..<min(offset + Self.chunkBytes, data.count))
                try await model.api.putChunk(draftId, file.id, seq, base64: piece.base64EncodedString())
                seq += 1
                if let i = uploads.firstIndex(where: { $0.id == item.id }) {
                    uploads[i].progress = Double(offset + piece.count) / Double(data.count)
                }
            }
            guard uploads.contains(where: { $0.id == item.id }) else { throw CancellationError() }
            file.uploaded = true
            files.append(file)
            return file
        } catch {
            if let started { try? await model.api.removeAttachment(started.draft, started.file) }
            // A forwarded email's file is tried again by itself.
            if !(error is CancellationError), !(copying && Connection.shared.offline) { complain("Couldn't attach \(name): \(error.localizedDescription)") }
            return nil
        }
    }
}
