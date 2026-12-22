import Foundation

nonisolated struct APIError: LocalizedError {
    let message: String
    let status: Int
    var errorDescription: String? { message }

    /// Nobody answered, so what was asked can wait for a connection.
    static let unreachable = APIError(message: "Can't reach Tern's server. Check your connection.", status: -1)
    var unreachable: Bool { status == -1 }
}

private nonisolated struct ErrorBody: Decodable { let error: String? }
/// For replies whose content the app doesn't need, such as {"ok": true}.
nonisolated struct Empty: Decodable {}

nonisolated enum ThreadAction: Codable, Equatable {
    case archive, unarchive, read, unread, star, unstar, unsnooze
    case snooze(Date)

    var payload: [String: Any] {
        switch self {
        case .archive: ["action": "archive"]
        case .unarchive: ["action": "unarchive"]
        case .read: ["action": "read"]
        case .unread: ["action": "unread"]
        case .star: ["action": "star"]
        case .unstar: ["action": "unstar"]
        case .unsnooze: ["action": "unsnooze"]
        case .snooze(let until): ["action": "snooze", "until": until.serverMillis]
        }
    }

    /// What the undo bar says once it's done.
    var doneText: String {
        switch self {
        case .archive: "Marked as done"
        case .unarchive: "Moved to inbox"
        case .read: "Marked read"
        case .unread: "Marked unread"
        case .star: "Starred"
        case .unstar: "Unstarred"
        case .unsnooze: "Back in inbox"
        case .snooze(let until): "Snoozed until \(until.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"
        }
    }

    func doneText(for count: Int) -> String { count > 1 ? "\(doneText) · \(count) emails" : doneText }
}

/// One change for several emails, and which of them it's for.
nonisolated struct ThreadChange {
    let action: ThreadAction
    let threads: [ThreadSummary]
}

nonisolated extension [ThreadSummary] {
    /// Done for all that are in the inbox; if none are, back to the inbox with them.
    var doneChange: ThreadChange { change(.archive, for: \.inInbox, else: .unarchive) }
    var starChange: ThreadChange { change(.star, for: { !$0.starred }, else: .unstar) }
    var readChange: ThreadChange { change(.read, for: \.unread, else: .unread) }

    /// The change for those that need it, or its opposite for all when none do.
    private func change(_ action: ThreadAction, for needsIt: (ThreadSummary) -> Bool, else opposite: ThreadAction) -> ThreadChange {
        let some = filter(needsIt)
        return some.isEmpty && !isEmpty ? ThreadChange(action: opposite, threads: self) : ThreadChange(action: action, threads: some)
    }
}

/// Talks to Tern's server: the same API the web app uses, signed in with a bearer token.
struct API {
    let base: String
    let token: String?

    private static let session = URLSession(configuration: .ephemeral)

    init(base: String, token: String?) {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        self.base = b
        self.token = token
    }

    private func call<T: Decodable & Sendable>(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json: [String: Any]? = nil, text: String? = nil) async throws -> T {
        try await Self.decode(await data(path, method: method, query: query, json: json, text: text))
    }

    /// Off the main thread: a list or a long thread takes long enough to decode to drop frames.
    @concurrent private nonisolated static func decode<T: Decodable & Sendable>(_ data: Data) async throws -> T {
        try JSONDecoder().decode(T.self, from: data)
    }

    private func data(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json: [String: Any]? = nil, text: String? = nil) async throws -> Data {
        guard var comps = URLComponents(string: base + path), comps.scheme == "https" || comps.host == "localhost" else {
            throw APIError(message: "That server address doesn't look right. It should start with https://", status: 0)
        }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw APIError(message: "That server address doesn't look right.", status: 0) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("1", forHTTPHeaderField: "x-tern")
        // Says this app knows fonts, sizes and colors in what you write. The server hides them from ones that don't.
        req.setValue("2", forHTTPHeaderField: "x-tern-marks")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization") }
        if let json { req.httpBody = try JSONSerialization.data(withJSONObject: json) }
        if let text {
            req.setValue("text/plain", forHTTPHeaderField: "content-type")
            req.httpBody = Data(text.utf8)
        }
        let (data, response) = try await Self.fetch(req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error ?? "The server said no (\(status))."
            throw APIError(message: message, status: status)
        }
        return data
    }

    private static func fetch(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            let answer = try await session.data(for: request)
            Connection.shared.note(answered: true)
            return answer
        } catch let error as URLError where error.meansOffline {
            Connection.shared.note(answered: false)
            throw APIError.unreachable
        }
    }

    private static func path(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
    }

    /// An email image, fetched through the server so the sender never sees this device's address.
    /// Without a connection, it's the copy from when you last opened the email.
    func image(_ remote: String) async throws -> (data: Data, type: String) {
        guard var comps = URLComponents(string: base + "/api/img") else { throw APIError(message: "Bad server address.", status: 0) }
        comps.queryItems = [URLQueryItem(name: "u", value: remote)]
        guard let url = comps.url else { throw APIError(message: "Bad image address.", status: 0) }
        var req = URLRequest(url: url)
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization") }
        let store = OfflineStore.shared
        do {
            let (data, response) = try await Self.fetch(req)
            let http = response as? HTTPURLResponse
            guard http?.statusCode == 200 else { throw APIError(message: "Image unavailable.", status: http?.statusCode ?? 0) }
            let type = http?.value(forHTTPHeaderField: "content-type") ?? "application/octet-stream"
            Task { await store.keepImage(data, type: type, from: remote) }
            return (data, type)
        } catch let error as APIError where error.unreachable {
            guard let kept = await store.image(from: remote) else { throw error }
            return kept
        }
    }

    // ---------- sign-in ----------

    /// `calendar` also asks Google for the calendar. Once allowed, the server asks for it at every sign-in.
    func signInURL(challenge: String, calendar: Bool = false) -> URL? {
        URL(string: "\(base)/auth/login?app=\(challenge)\(calendar ? "&calendar=1" : "")")
    }

    func exchange(code: String, verifier: String) async throws -> String {
        let reply: TokenReply = try await call("/auth/app-token", method: "POST", json: ["code": code, "verifier": verifier])
        return reply.token
    }

    func logout() async throws { let _: Empty = try await call("/auth/logout", method: "POST") }

    // ---------- mail ----------

    func me() async throws -> AccountStatus { try await call("/api/me") }

    func sections() async throws -> [MailSection] { try await call("/api/sections") }

    func labels() async throws -> [MailLabel] { try await call("/api/labels") }

    /// The split inbox's tabs, each with its counts. Empty until the person adds a split.
    func splits() async throws -> [SplitTab] { try await call("/api/splits") }

    /// Replaces the splits, in order. A split without an id gets one from the server.
    func saveSplits(_ splits: [SplitDraft]) async throws -> [SplitTab] {
        let body: [[String: Any]] = splits.map { d in
            var item: [String: Any] = ["name": d.name, "labels": d.labels]
            if let id = d.serverId { item["id"] = id }
            return item
        }
        return try await call("/api/splits", method: "PUT", json: ["splits": body])
    }

    /// `localOnly` searches the server's copy without asking Gmail, for results while typing.
    /// `before` asks for the page of mail older than that time.
    func threads(mailbox: String, query: String? = nil, localOnly: Bool = false, limit: Int = 100, before: Double? = nil) async throws -> [ThreadSummary] {
        var items = [URLQueryItem(name: "mailbox", value: mailbox), URLQueryItem(name: "limit", value: String(limit))]
        if let before { items.append(URLQueryItem(name: "before", value: String(Int(before)))) }
        if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
        if localOnly { items.append(URLQueryItem(name: "local", value: "1")) }
        return try await call("/api/threads", query: items)
    }

    func thread(_ id: String) async throws -> ThreadDetail { try await call("/api/threads/\(Self.path(id))") }

    func act(_ id: String, _ action: ThreadAction) async throws -> ActResult {
        try await call("/api/threads/\(Self.path(id))/actions", method: "POST", json: action.payload)
    }

    func replyInfo(_ id: String, all: Bool) async throws -> ReplyInfo {
        try await call("/api/threads/\(Self.path(id))/reply", query: all ? [URLQueryItem(name: "all", value: "1")] : [])
    }

    /// When mail last changed on the server, in milliseconds. Cheap enough to ask every few seconds.
    /// When sync last stored changed mail, and when the last change was made.
    struct Changes: Equatable {
        var syncedAt: Double
        var actedAt: Double
    }

    func changes() async throws -> Changes {
        let reply: ChangesReply = try await call("/api/changes")
        // An older server sends only the combined time.
        return Changes(syncedAt: reply.syncedAt ?? reply.changedAt, actedAt: reply.actedAt ?? reply.changedAt)
    }

    func sync() async throws { let _: Empty = try await call("/api/sync", method: "POST") }

    // ---------- calendar ----------

    func calendar(from: Date, to: Date) async throws -> CalendarReply {
        try await call("/api/calendar", query: [
            URLQueryItem(name: "from", value: String(from.serverMillis)),
            URLQueryItem(name: "to", value: String(to.serverMillis)),
        ])
    }

    /// The event an email invites you to.
    func invitation(_ messageId: String) async throws -> InvitationReply {
        try await call("/api/messages/\(Self.path(messageId))/invitation")
    }

    /// Answers an invitation, which tells its organizer. Only a person can, as with sending.
    func answer(_ event: String, _ response: String, threadId: String?) async throws -> AnswerResult {
        var json = ["event": event, "response": response]
        if let threadId { json["threadId"] = threadId }
        return try await call("/api/calendar/answer", method: "POST", json: json)
    }

    // ---------- review ----------

    func actions(actor: String? = nil) async throws -> [ActionRecord] {
        try await call("/api/actions", query: actor.map { [URLQueryItem(name: "actor", value: $0)] } ?? [])
    }

    func undo(_ actionId: Int) async throws { let _: Empty = try await call("/api/actions/\(actionId)/undo", method: "POST") }

    func drafts() async throws -> [Draft] { try await call("/api/drafts") }

    func draft(_ id: Int) async throws -> Draft { try await call("/api/drafts/\(id)") }

    func createDraft(threadId: String?, forwardOf: String? = nil, _ fields: DraftWriter.Fields) async throws -> Draft {
        var json = fields.json
        if let threadId { json["threadId"] = threadId }
        if let forwardOf { json["forwardOf"] = forwardOf }
        return try await call("/api/drafts", method: "POST", json: json)
    }

    func updateDraft(_ id: Int, _ fields: DraftWriter.Fields) async throws -> Draft {
        try await call("/api/drafts/\(id)", method: "PATCH", json: fields.json)
    }

    /// Only a person can send. The server refuses this from agents, and agents have no way to call it.
    /// Without a time, the server holds it for the Undo Send seconds first.
    func sendDraft(_ id: Int, at: Date?) async throws -> SendResult {
        try await call("/api/drafts/\(id)/send", method: "POST", json: at.map { ["at": $0.serverMillis] } ?? ["undoable": true])
    }

    /// Sends a scheduled message right away.
    func sendDraftNow(_ id: Int) async throws { let _: Empty = try await call("/api/drafts/\(id)/send", method: "POST") }

    func scheduledDrafts() async throws -> [Draft] {
        try await call("/api/drafts", query: [URLQueryItem(name: "status", value: "scheduled")])
    }

    /// Takes back a held or scheduled message, which becomes a draft again. Fails once it has gone out.
    func cancelSend(_ id: Int) async throws -> Draft { try await call("/api/drafts/\(id)/cancel-send", method: "POST") }

    func discardDraft(_ id: Int) async throws { let _: Empty = try await call("/api/drafts/\(id)/discard", method: "POST") }

    // ---------- files ----------

    /// A file from an email. The server passes on Gmail's JSON, which holds the file as base64url.
    func attachment(_ messageId: String, _ partId: String) async throws -> Data {
        let json = try await data("/api/messages/\(Self.path(messageId))/attachments/\(Self.path(partId))")
        guard let file = await Task.detached(operation: { Self.decodeFile(json) }).value else {
            throw APIError(message: "The file didn't arrive in one piece.", status: 0)
        }
        return file
    }

    nonisolated private static func decodeFile(_ json: Data) -> Data? {
        guard let reply = try? JSONSerialization.jsonObject(with: json) as? [String: Any], var text = reply["data"] as? String else { return nil }
        text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.utf8.count % 4) % 4)
        return Data(base64Encoded: text)
    }

    /// Puts a file on a draft. Its contents follow through `putChunk`.
    func addAttachment(_ draftId: Int, filename: String, mimeType: String, size: Int, contentId: String?) async throws -> DraftAttachment {
        var json: [String: Any] = ["filename": filename, "mimeType": mimeType, "size": size]
        if let contentId { json["contentId"] = contentId }
        return try await call("/api/drafts/\(draftId)/attachments", method: "POST", json: json)
    }

    func putChunk(_ draftId: Int, _ fileId: Int, _ seq: Int, base64: String) async throws {
        let _: Empty = try await call("/api/drafts/\(draftId)/attachments/\(fileId)/chunks/\(seq)", method: "PUT", text: base64)
    }

    func removeAttachment(_ draftId: Int, _ fileId: Int) async throws {
        let _: Empty = try await call("/api/drafts/\(draftId)/attachments/\(fileId)", method: "DELETE")
    }

    // ---------- settings ----------

    func sorter() async throws -> SorterStatus { try await call("/api/sorter") }

    func setSorter(enabled: Bool? = nil, archiveNoise: Bool? = nil, model: String? = nil) async throws -> SorterStatus {
        var body: [String: Any] = [:]
        if let enabled { body["enabled"] = enabled }
        if let archiveNoise { body["archiveNoise"] = archiveNoise }
        if let model { body["model"] = model }
        return try await call("/api/sorter", method: "POST", json: body)
    }

    func readStatus() async throws -> Bool {
        let reply: ReadStatusReply = try await call("/api/read-status")
        return reply.enabled
    }

    func setReadStatus(_ enabled: Bool) async throws -> Bool {
        let reply: ReadStatusReply = try await call("/api/read-status", method: "POST", json: ["enabled": enabled])
        return reply.enabled
    }

    private nonisolated struct ReadStatusReply: Decodable { let enabled: Bool }
    private nonisolated struct TokenReply: Decodable { let token: String }
    private nonisolated struct ChangesReply: Decodable { let changedAt: Double; let syncedAt: Double?; let actedAt: Double? }

    func undoSend() async throws -> UndoSendSetting { try await call("/api/undo-send") }

    func setUndoSend(_ seconds: Int) async throws -> UndoSendSetting {
        try await call("/api/undo-send", method: "POST", json: ["seconds": seconds])
    }

    func contacts() async throws -> [Contact] { try await call("/api/contacts") }

    func signature() async throws -> RichText { try await call("/api/signature") }

    func setSignature(_ signature: RichText) async throws -> RichText {
        try await call("/api/signature", method: "PUT", json: ["text": signature.text, "marks": signature.marks.map(\.json)])
    }

    func rotateAgentToken() async throws -> String {
        let reply: TokenReply = try await call("/api/settings/mcp-token", method: "POST")
        return reply.token
    }
}
