import CryptoKit
import Foundation
import Synchronization

// What Tern keeps on this device, so it opens at once and works without a connection: the lists as last
// seen, every email from the last 30 days, the images of emails you've opened, and whatever you did
// that hasn't reached the server yet. The server stays the truth; all but the last can be fetched again.

/// Everything the window shows before an email is opened.
nonisolated struct SavedMail: Codable, Sendable {
    var server: String
    var account: AccountStatus?
    var sections: [MailSection]
    var splits: [SplitTab]
    var labels: [MailLabel]
    /// Each mailbox's list as the server last had it.
    var lists: SavedLists
    var drafts: [Draft]
    var scheduled: [Draft]
    var agentActions: [ActionRecord]
    var signature: RichText?
    var packages: [Package]?
    var bookings: [Booking]?
    var cleanup: Int?
    /// The build of the app that saved it.
    var build: String?
    var version: HomeVersion?
    var recentVersion: String?
}

/// Lists of threads, with each thread written once however many lists it's in.
nonisolated struct SavedLists: Codable, Sendable {
    var rows: [String: [ThreadSummary]]

    private enum Key: CodingKey { case threads, lists }

    init(rows: [String: [ThreadSummary]]) { self.rows = rows }

    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: Key.self)
        let threads = try saved.decode([ThreadSummary].self, forKey: .threads)
        rows = try saved.decode([String: [Int]].self, forKey: .lists).mapValues { $0.compactMap { threads.indices.contains($0) ? threads[$0] : nil } }
    }

    func encode(to encoder: any Encoder) throws {
        var threads: [ThreadSummary] = []
        /// By id. A thread that isn't quite the same in two lists is written for each.
        var places: [String: Int] = [:]
        let lists = rows.mapValues { list in
            list.map { row in
                if let place = places[row.id], threads[place] == row { return place }
                threads.append(row)
                places[row.id] = threads.count - 1
                return threads.count - 1
            }
        }
        var saved = encoder.container(keyedBy: Key.self)
        try saved.encode(threads, forKey: .threads)
        try saved.encode(lists, forKey: .lists)
    }
}

/// One account's mail on this device's disk. It's all under one folder that signing out deletes.
actor OfflineStore {
    /// Each account's, made when it's first asked for.
    private nonisolated static let stores = Mutex<[Int: OfflineStore]>([:])

    nonisolated static func of(_ account: Int) -> OfflineStore {
        stores.withLock { stores in
            if let store = stores[account] { return store }
            let store = OfflineStore(account)
            stores[account] = store
            return store
        }
    }

    nonisolated static let days = 30.0
    /// Tells one build of the app from another. Its number stays the same between builds, but its file's date doesn't.
    nonisolated static let build = {
        let file = try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey])
        return "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") ?? "") \(file?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }()
    private nonisolated static let imageBytes = 200 << 20

    private nonisolated static let root = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "dev.tern.mail", directoryHint: .isDirectory)
    private let folder: URL
    private nonisolated var accountsFile: URL { folder.appending(path: "accounts.json") }
    private nonisolated var savedFile: URL { folder.appending(path: "lists.json") }
    private nonisolated var contactsFile: URL { folder.appending(path: "contacts.json") }
    private nonisolated var searchesFile: URL { folder.appending(path: "searches.json") }
    private nonisolated var indexFile: URL { folder.appending(path: "index.json") }
    private nonisolated var threads: URL { folder.appending(path: "threads", directoryHint: .isDirectory) }
    private nonisolated var images: URL { folder.appending(path: "images", directoryHint: .isDirectory) }
    /// Apart from the mail, so it outlives a sign-in that has expired: nothing you wrote is thrown away for that.
    private let waitingFile: URL

    private init(_ account: Int) {
        // The first account's keep the names from when there was only one.
        let suffix = account == Accounts.first ? "" : " \(account)"
        folder = Self.root.appending(path: "Mail\(suffix)", directoryHint: .isDirectory)
        waitingFile = Self.root.appending(path: "waiting\(suffix).json")
    }

    /// A thread on disk: its row in a list, and how much of it was saved.
    private struct Entry: Codable {
        var row: ThreadSummary
        var messages: Int
        var newest: Double
        var savedAt: Date
        /// The build that saved it, and the version it saved. Another build may read more from an email.
        var build: String?
        var version: String?
    }

    /// Read when it's first needed, off the main thread: launching doesn't need it.
    private lazy var index: [String: Entry] = Self.read(indexFile) ?? [:]
    /// What a search looks at in each thread, read from disk by the first one.
    private var words: [String: MailQuery.Thread] = [:]
    private var indexSave: Task<Void, Never>?
    /// Off once signed out, so a download that was still running can't bring mail back.
    private var open = true

    // ---------- files ----------

    private nonisolated static func read<T: Decodable>(_ url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private nonisolated func write<T: Encodable>(_ value: T, to url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        write(data, to: url)
    }

    private nonisolated func write(_ data: Data, to url: URL) {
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

    private nonisolated func file(_ id: String) -> URL {
        threads.appending(path: Self.name(id) + ".json", directoryHint: .notDirectory)
    }

    /// A file name for anything, however long or odd.
    private nonisolated static func name(_ text: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: Data(text.utf8)).flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }

    // ---------- the lists ----------

    /// Read while the app starts, before its first frame, so that frame already has your mail.
    nonisolated func savedMail() -> SavedMail? { Self.read(savedFile) }

    func save(_ mail: SavedMail) {
        if open { write(mail, to: savedFile) }
    }

    /// The accounts there are, kept with the first one's mail.
    nonisolated func accounts() -> SavedAccounts? { Self.read(accountsFile) }

    func save(_ accounts: SavedAccounts) {
        if open { write(accounts, to: accountsFile) }
    }

    /// Apart from the rest, as only writing an email needs them.
    func contacts() -> [Contact] { Self.read(contactsFile) ?? [] }

    func save(contacts: [Contact]) {
        if open { write(contacts, to: contactsFile) }
    }

    // ---------- what hasn't reached the server ----------

    nonisolated func waiting() -> Waiting? { Self.read(waitingFile) }

    /// At once rather than in the background: it's the only copy.
    nonisolated func save(_ waiting: Waiting) { write(waiting, to: waitingFile) }

    // ---------- signing in and out ----------

    /// Deletes the mail, and saves nothing more until the next sign-in. `withWaiting` is for an account
    /// that's gone for good.
    func wipe(withWaiting: Bool = false) {
        open = false
        indexSave?.cancel()
        index = [:]
        words = [:]
        try? FileManager.default.removeItem(at: folder)
        if withWaiting { try? FileManager.default.removeItem(at: waitingFile) }
    }

    private func start() { open = true }

    /// Every account's, also of those that weren't on screen since Tern opened.
    static func wipeAll() async {
        for store in stores.withLock({ Array($0.values) }) { await store.wipe() }
        for url in contents(of: root) where url.lastPathComponent.hasPrefix("Mail ") { try? FileManager.default.removeItem(at: url) }
    }

    static func startAll() async {
        for store in stores.withLock({ Array($0.values) }) { await store.start() }
    }

    /// What you did in any account that hasn't reached the server, once you've said it may go.
    nonisolated static func deleteWaiting() {
        for url in contents(of: root) where url.lastPathComponent.hasPrefix("waiting") { try? FileManager.default.removeItem(at: url) }
    }

    // ---------- emails ----------

    func keep(_ detail: ThreadDetail, row: ThreadSummary?) {
        guard open else { return }
        let old = index[detail.id]
        let entry = Entry(row: row ?? old?.row ?? ThreadSummary(detail), messages: detail.messages.count, newest: detail.messages.last?.date ?? 0,
                          savedAt: .now, build: Self.build, version: detail.version)
        if let old, let version = old.version, version == entry.version, old.build == entry.build {
            // The email is here already. Only its place in the lists may be new, or that you opened it today.
            if old.row == entry.row, entry.savedAt.timeIntervalSince(old.savedAt) < 86400 { return }
        } else {
            write(detail, to: file(detail.id))
            words[detail.id] = nil
        }
        index[detail.id] = entry
        saveIndex()
    }

    func detail(_ id: String) -> ThreadDetail? {
        guard let entry = index[id], var kept: ThreadDetail = Self.read(file(id)) else { return nil }
        // Asked for in full once after an update of the app.
        if entry.build != Self.build { kept.version = nil }
        return kept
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
        let used = Set(index.keys.map { file($0).lastPathComponent })
        for url in Self.contents(of: threads) where !used.contains(url.lastPathComponent) {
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
            write(index, to: indexFile)
        }
    }

    // ---------- looking through them ----------

    /// The saved threads a mailbox would hold, for one that wasn't opened while there was a connection.
    func rows(in mailbox: String) -> [ThreadSummary] {
        newestFirst(index.values.map(\.row).filter { AppModel.belongs($0, in: mailbox) })
    }

    /// Like the server's own search, filters such as from: included. `latest` are rows as they
    /// are now, `labels` gives each label's name by its id, and `me` is your address.
    func search(_ text: String, latest: [ThreadSummary], labels: [String: String], me: String?, limit: Int = 100) -> [ThreadSummary] {
        let query = MailQuery(text), now = Date.now
        guard !MailQuery.ready(text).isEmpty, query.unsupported.isEmpty else { return [] }
        let latest = Dictionary(latest.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let found = index.values.map { latest[$0.row.id] ?? $0.row }.filter { row in
            var thread = words(of: row, me: me)
            thread.unread = row.unread
            thread.starred = row.starred
            thread.inInbox = row.inInbox
            thread.snoozed = row.snoozedUntil != nil
            thread.labels = Set(row.labels)
            return query.matches(thread, labelNames: labels, now: now)
        }
        return Array(newestFirst(found).prefix(limit))
    }

    private func words(of row: ThreadSummary, me: String?) -> MailQuery.Thread {
        if let known = words[row.id] { return known }
        let messages = detail(row.id)?.messages ?? []
        let parts = [row.subject, row.fromName, row.fromEmail, row.snippet] + messages.flatMap { [$0.subject, $0.fromName, $0.fromEmail, $0.to, $0.bodyText] }
        let emails = messages.map { email in
            MailQuery.Email(
                from: "\(email.fromName) \(email.fromEmail)".lowercased(), to: email.to.lowercased(), cc: email.cc.lowercased(),
                bcc: (email.bcc ?? "").lowercased(), subject: email.subject.lowercased(),
                files: (email.attachments ?? []).filter { !$0.inline }.map { $0.filename.lowercased() },
                date: Date(timeIntervalSince1970: email.date / 1000), isMine: me != nil && email.fromEmail.lowercased() == me?.lowercased()
            )
        }
        let thread = MailQuery.Thread(text: parts.joined(separator: "\n").lowercased(), emails: emails)
        words[row.id] = thread
        return thread
    }

    // ---------- your last searches ----------

    // With the mail, so they never leave this device and signing out deletes them.

    func searches() -> [String] { Self.read(searchesFile) ?? [] }

    /// Puts it first, once. Returns them all.
    func keep(search text: String) -> [String] {
        save(searches: [text] + searches().filter { $0.caseInsensitiveCompare(text) != .orderedSame })
    }

    /// Without `text`, or without any.
    func forget(search text: String?) -> [String] {
        save(searches: text == nil ? [] : searches().filter { $0 != text })
    }

    private func save(searches: [String]) -> [String] {
        guard open else { return [] }
        let kept = Array(searches.prefix(20))
        write(kept, to: searchesFile)
        return kept
    }

    private func newestFirst(_ rows: [ThreadSummary]) -> [ThreadSummary] {
        rows.sorted { $0.lastMessageAt > $1.lastMessageAt }
    }

    // ---------- images ----------

    // Only those of emails you've opened. Fetching the rest ahead of time would tell their senders you'd read them.

    func keepImage(_ data: Data, type: String, from address: String) {
        guard open else { return }
        write(Data(type.utf8) + Data([10]) + data, to: images.appending(path: Self.name(address)))
    }

    /// Without waiting for whatever else is being saved or searched. `age` is the oldest that will do, in seconds.
    @concurrent nonisolated func image(from address: String, newerThan age: TimeInterval? = nil) async -> (data: Data, type: String)? {
        let url = images.appending(path: Self.name(address))
        if let age {
            guard let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, saved.timeIntervalSinceNow > -age else { return nil }
        }
        guard let file = try? Data(contentsOf: url), let line = file.firstIndex(of: 10) else { return nil }
        return (Data(file[(line + 1)...]), String(decoding: file[..<line], as: UTF8.self))
    }

    /// Past the limit, the images saved longest ago go first.
    private func pruneImages() {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let files = Self.contents(of: images, Array(keys)).map { url in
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
