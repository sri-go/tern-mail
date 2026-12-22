import CryptoKit
import Foundation

// What Tern keeps on this device, so it opens at once and works without a connection: the lists as last
// seen, every email from the last 30 days, the images of emails you've opened, and whatever you did
// that hasn't reached the server yet. The server stays the truth; all but the last can be fetched again.

/// Everything the window shows before an email is opened.
nonisolated struct SavedMail: Codable {
    var server: String
    var account: AccountStatus?
    var sections: [MailSection]
    var splits: [SplitTab]
    var labels: [MailLabel]
    /// Each mailbox's list as the server last had it.
    var lists: [String: [ThreadSummary]]
    var drafts: [Draft]
    var scheduled: [Draft]
    var agentActions: [ActionRecord]
    var contacts: [Contact]
    var signature: RichText?
}

/// The mail on this device's disk. It's all under one folder that signing out deletes.
actor OfflineStore {
    static let shared = OfflineStore()

    nonisolated static let days = 30.0
    private nonisolated static let imageBytes = 200 << 20

    private nonisolated static let root = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "dev.tern.mail", directoryHint: .isDirectory)
    private nonisolated static let folder = root.appending(path: "Mail", directoryHint: .isDirectory)
    private nonisolated static let savedFile = folder.appending(path: "lists.json")
    private nonisolated static let indexFile = folder.appending(path: "index.json")
    private nonisolated static let threads = folder.appending(path: "threads", directoryHint: .isDirectory)
    private nonisolated static let images = folder.appending(path: "images", directoryHint: .isDirectory)
    /// Apart from the mail, so it outlives a sign-in that has expired: nothing you wrote is thrown away for that.
    private nonisolated static let waitingFile = root.appending(path: "waiting.json")

    /// A thread on disk: its row in a list, and how much of it was saved.
    private struct Entry: Codable {
        var row: ThreadSummary
        var messages: Int
        var newest: Double
        var savedAt: Date
    }

    private var index: [String: Entry] = OfflineStore.read(OfflineStore.indexFile) ?? [:]
    /// Each thread's words, read from disk by the first search.
    private var words: [String: String] = [:]
    private var indexSave: Task<Void, Never>?
    /// Off once signed out, so a download that was still running can't bring mail back.
    private var open = true

    // ---------- files ----------

    private nonisolated static func read<T: Decodable>(_ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private nonisolated static func write<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        write(data, to: url)
    }

    private nonisolated static func write(_ data: Data, to url: URL) {
        let parent = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // A copy of what's on the server has no place in a backup.
            var mail = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mail.setResourceValues(values)
        }
        try? data.write(to: url, options: .atomic)
    }

    private nonisolated static func file(_ id: String) -> URL {
        threads.appending(path: name(id) + ".json", directoryHint: .notDirectory)
    }

    /// A file name for anything, however long or odd.
    private nonisolated static func name(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // ---------- the lists ----------

    /// Read while the app starts, before its first frame, so that frame already has your mail.
    nonisolated static func savedMail() -> SavedMail? { read(savedFile) }

    func save(_ mail: SavedMail) {
        if open { Self.write(mail, to: Self.savedFile) }
    }

    // ---------- what hasn't reached the server ----------

    nonisolated static func waiting() -> Waiting? { read(waitingFile) }

    /// At once rather than in the background: it's the only copy.
    nonisolated static func save(_ waiting: Waiting) { write(waiting, to: waitingFile) }

    // ---------- signing in and out ----------

    /// Deletes the mail, and saves nothing more until the next sign-in.
    func wipe() {
        open = false
        indexSave?.cancel()
        index = [:]
        words = [:]
        try? FileManager.default.removeItem(at: Self.folder)
    }

    func start() { open = true }

    // ---------- emails ----------

    func keep(_ detail: ThreadDetail, row: ThreadSummary?) {
        guard open else { return }
        let row = row ?? index[detail.id]?.row ?? ThreadSummary(detail)
        Self.write(detail, to: Self.file(detail.id))
        index[detail.id] = Entry(row: row, messages: detail.messages.count, newest: detail.messages.last?.date ?? 0, savedAt: .now)
        words[detail.id] = nil
        saveIndex()
    }

    func detail(_ id: String) -> ThreadDetail? {
        index[id] == nil ? nil : Self.read(Self.file(id))
    }

    /// The threads that aren't here yet, or have had mail since. Brings the rows of the rest up to date.
    func missing(from rows: [ThreadSummary]) -> [ThreadSummary] {
        guard open else { return [] }
        var changed = false
        let missing = rows.filter { row in
            guard var entry = index[row.id], entry.messages == row.messageCount, entry.newest >= row.lastMessageAt else { return true }
            if entry.row != row {
                entry.row = row
                index[row.id] = entry
                changed = true
            }
            return false
        }
        if changed { saveIndex() }
        return missing
    }

    /// Lets go of what's no longer recent, unless you opened it in the last 30 days.
    func prune(keeping ids: Set<String>) {
        guard open else { return }
        let cutoff = Date.now.addingTimeInterval(-Self.days * 86400)
        index = index.filter { ids.contains($0.key) || $0.value.savedAt > cutoff }
        words = words.filter { index[$0.key] != nil }
        let used = Set(index.keys.map { Self.file($0).lastPathComponent })
        for url in Self.contents(of: Self.threads) where !used.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
        saveIndex()
        pruneImages()
    }

    private nonisolated static func contents(of folder: URL, _ keys: [URLResourceKey] = []) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
    }

    /// The index is one file, so a run of new emails writes it once.
    private func saveIndex() {
        indexSave?.cancel()
        indexSave = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, open else { return }
            Self.write(index, to: Self.indexFile)
        }
    }

    // ---------- looking through them ----------

    /// The saved threads a mailbox would hold, for one that wasn't opened while there was a connection.
    func rows(in mailbox: String) -> [ThreadSummary] {
        newestFirst(index.values.map(\.row).filter { AppModel.belongs($0, in: mailbox) })
    }

    /// Like the server's own search: each word has to be in the subject, the sender or an email's text.
    func search(_ query: String, limit: Int = 100) -> [ThreadSummary] {
        let wanted = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !wanted.isEmpty else { return [] }
        let found = index.values.map(\.row).filter { row in
            let text = text(of: row)
            return wanted.allSatisfy(text.contains)
        }
        return Array(newestFirst(found).prefix(limit))
    }

    private func text(of row: ThreadSummary) -> String {
        if let known = words[row.id] { return known }
        let messages = detail(row.id)?.messages ?? []
        let parts = [row.subject, row.fromName, row.fromEmail, row.snippet] + messages.flatMap { [$0.fromName, $0.fromEmail, $0.to, $0.bodyText] }
        let text = parts.joined(separator: "\n").lowercased()
        words[row.id] = text
        return text
    }

    private func newestFirst(_ rows: [ThreadSummary]) -> [ThreadSummary] {
        rows.sorted { $0.lastMessageAt > $1.lastMessageAt }
    }

    // ---------- images ----------

    // Only those of emails you've opened. Fetching the rest ahead of time would tell their senders you'd read them.

    func keepImage(_ data: Data, type: String, from address: String) {
        guard open else { return }
        Self.write(Data(type.utf8) + Data([10]) + data, to: Self.images.appending(path: Self.name(address)))
    }

    func image(from address: String) -> (data: Data, type: String)? {
        guard let file = try? Data(contentsOf: Self.images.appending(path: Self.name(address))), let line = file.firstIndex(of: 10) else { return nil }
        return (Data(file[(line + 1)...]), String(decoding: file[..<line], as: UTF8.self))
    }

    /// Past the limit, the images saved longest ago go first.
    private func pruneImages() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = Self.contents(of: Self.images, Array(keys)).map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url: url, saved: values?.contentModificationDate ?? .distantPast, size: values?.fileSize ?? 0)
        }.sorted { $0.saved > $1.saved }
        var total = 0
        for file in files {
            total += file.size
            if total > Self.imageBytes { try? FileManager.default.removeItem(at: file.url) }
        }
    }
}
