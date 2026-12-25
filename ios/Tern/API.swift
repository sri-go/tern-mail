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
    /// Files it under one of the sorter's categories. The ids are those of their labels, as far as this app
    /// knows them, to show the change before the server has made it.
    case categorize(SortCategory, add: String?, remove: [String])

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
        case .categorize(let category, _, _): ["action": "categorize", "category": category.rawValue]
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
        case .categorize(let category, _, _): category == .other ? "Taken out of its category" : "Filed under \(category.name)"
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
    /// Which of your accounts the requests are for.
    let account: Int

    private static let session = {
        let config = URLSessionConfiguration.ephemeral
        // Tern keeps the mail and its images itself, so a second copy in memory helps nobody.
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    init(base: String, token: String?, account: Int = Accounts.first) {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        self.base = b
        self.token = token
        self.account = account
    }

    /// An answer that carries its version. Asked for again with that version, the server sends it only if it has changed.
    struct Versioned<T: Sendable>: Sendable {
        let value: T
        let version: String?
    }

    /// Nil when the server still has the version given.
    private func fetch<T: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = [], unless version: String?, headers: [String: String] = [:]) async throws -> Versioned<T>? {
        var headers = headers
        headers["if-none-match"] = version
        let (data, response) = try await send(path, query: query, headers: headers)
        guard response?.statusCode != 304 else { return nil }
        return Versioned(value: try await Self.decode(data), version: response?.value(forHTTPHeaderField: "etag"))
    }

    private func call<T: Decodable & Sendable>(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json: [String: Any]? = nil, text: String? = nil) async throws -> T {
        try await Self.decode(await data(path, method: method, query: query, json: json, text: text))
    }

    /// Off the main thread: a list or a long thread takes long enough to decode to drop frames.
    @concurrent private nonisolated static func decode<T: Decodable & Sendable>(_ data: Data) async throws -> T {
        try JSONDecoder().decode(T.self, from: data)
    }

    private func data(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json: [String: Any]? = nil, text: String? = nil) async throws -> Data {
        try await send(path, method: method, query: query, json: json, text: text).0
    }

    private func send(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json: [String: Any]? = nil, text: String? = nil,
                      headers: [String: String] = [:], timeout: TimeInterval = 60) async throws -> (Data, HTTPURLResponse?) {
        guard var comps = URLComponents(string: base + path), comps.scheme == "https" || comps.host == "localhost" else {
            throw APIError(message: "That server address doesn't look right. It should start with https://", status: 0)
        }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw APIError(message: "That server address doesn't look right.", status: 0) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("1", forHTTPHeaderField: "x-tern")
        // Without it, the server takes the request to be for the first account.
        req.setValue(String(account), forHTTPHeaderField: "x-tern-account")
        // Says this app knows fonts, sizes and colors in what you write. The server hides them from ones that don't.
        req.setValue("2", forHTTPHeaderField: "x-tern-marks")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization") }
        if let json { req.httpBody = try JSONSerialization.data(withJSONObject: json) }
        if let text {
            req.setValue("text/plain", forHTTPHeaderField: "content-type")
            req.httpBody = Data(text.utf8)
        }
        for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await Self.fetch(req)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) || status == 304 else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error ?? "The server said no (\(status))."
            throw APIError(message: message, status: status)
        }
        return (data, http)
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
    /// For a week it's the copy from when you first opened the email, and without a connection for longer.
    func image(_ remote: String) async throws -> (data: Data, type: String) {
        guard var comps = URLComponents(string: base + "/api/img") else { throw APIError(message: "Bad server address.", status: 0) }
        comps.queryItems = [URLQueryItem(name: "u", value: remote)]
        guard let url = comps.url else { throw APIError(message: "Bad image address.", status: 0) }
        var req = URLRequest(url: url)
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization") }
        let store = OfflineStore.of(account)
        if let kept = await store.image(from: remote, newerThan: 7 * 86400) { return kept }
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

    /// Adds an account, or signs in to one again, in a browser that has no session of its own.
    func linkURL(_ link: String, calendar: Bool = false) -> URL? {
        URL(string: "\(base)/auth/login?link=\(link)\(calendar ? "&calendar=1" : "")")
    }

    /// What that takes: it works once, and for a few minutes. Without an account it's for a new one.
    func accountLink(for id: Int?) async throws -> String {
        let reply: LinkReply = try await call("/api/accounts/link", method: "POST", json: id.map { ["account": $0] } ?? [:])
        return reply.link
    }

    func removeAccount(_ id: Int) async throws {
        let _: Empty = try await call("/api/accounts/\(id)", method: "DELETE")
    }

    func exchange(code: String, verifier: String) async throws -> String {
        let reply: TokenReply = try await call("/auth/app-token", method: "POST", json: ["code": code, "verifier": verifier])
        return reply.token
    }

    func logout() async throws { let _: Empty = try await call("/auth/logout", method: "POST") }

    // ---------- mail ----------

    /// Everything that shows before an email is opened, with the list of the mailbox that's open.
    func home(mailbox: String, unless version: String?) async throws -> Versioned<Home>? {
        try await fetch("/api/home", query: [URLQueryItem(name: "mailbox", value: mailbox), URLQueryItem(name: "zone", value: TimeZone.current.identifier)], unless: version)
    }

    /// How much is in each section and tab.
    func counts() async throws -> Counts { try await call("/api/counts") }

    /// The mail to keep on this device.
    func recent(days: Int, unless version: String?) async throws -> Versioned<RecentMail>? {
        try await fetch("/api/recent", query: [URLQueryItem(name: "days", value: String(days))], unless: version)
    }


    /// Replaces the splits, in order. A split without an id gets one from the server.
    func saveSplits(_ splits: [SplitDraft]) async throws -> [SplitTab] {
        let body: [[String: Any]] = splits.map { d in
            var item: [String: Any] = ["name": d.name, "labels": d.labels]
            if let id = d.serverId { item["id"] = id }
            return item
        }
        return try await call("/api/splits", method: "PUT", json: ["splits": body])
    }

    /// Puts the splits in this order, by id.
    func orderSplits(_ ids: [String]) async throws -> [SplitTab] {
        try await call("/api/splits/order", method: "PUT", json: ["ids": ids])
    }

    /// `localOnly` searches the server's copy without asking Gmail, for results while typing.
    func threads(mailbox: String, query: String? = nil, localOnly: Bool = false) async throws -> [ThreadSummary] {
        var items = [URLQueryItem(name: "mailbox", value: mailbox), URLQueryItem(name: "limit", value: "100")]
        if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
        if localOnly { items.append(URLQueryItem(name: "local", value: "1")) }
        return try await call("/api/threads", query: items)
    }

    /// A whole thread. With a copy from before, only what has changed since is sent, which mostly is nothing.
    func thread(_ id: String, since held: ThreadDetail? = nil) async throws -> ThreadDetail {
        let answer: Versioned<ThreadUpdate>? = try await fetch("/api/threads/\(Self.path(id))", unless: held?.version, headers: ["x-tern-partial": "1"])
        if let answer { return try ThreadDetail(answer.value, version: answer.version, held: held) }
        guard let held else { throw APIError(message: "The server didn't send the email.", status: 0) }
        return held
    }

    func act(_ id: String, _ action: ThreadAction) async throws -> ActResult {
        try await call("/api/threads/\(Self.path(id))/actions", method: "POST", json: action.payload)
    }

    /// Who a reply goes to. `answering` is an email in the thread to answer instead of the newest.
    func replyInfo(_ id: String, all: Bool, answering: String? = nil) async throws -> ReplyInfo {
        try await call("/api/threads/\(Self.path(id))/reply",
                       query: (all ? [URLQueryItem(name: "all", value: "1")] : []) + (answering.map { [URLQueryItem(name: "message", value: $0)] } ?? []))
    }

    /// Cheap enough to ask every few seconds.
    func changes() async throws -> Changes { try await call("/api/changes") }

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

    /// Adds an event to one of your calendars. Asked twice with the same draft, it's still there once.
    func addEvent(_ draft: EventDraft) async throws -> AddedEvent {
        try await call("/api/calendar/events", method: "POST", json: draft.json)
    }

    // ---------- review ----------

    func undo(_ actionId: Int) async throws { let _: Empty = try await call("/api/actions/\(actionId)/undo", method: "POST") }

    func drafts() async throws -> [Draft] { try await call("/api/drafts") }

    func draft(_ id: Int) async throws -> Draft { try await call("/api/drafts/\(id)") }

    func createDraft(threadId: String?, forwardOf: String? = nil, answering: String? = nil, _ fields: DraftWriter.Fields) async throws -> Draft {
        var json = fields.json
        if let threadId { json["threadId"] = threadId }
        if let forwardOf { json["forwardOf"] = forwardOf }
        if let answering { json["answering"] = answering }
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

    /// A picture that came inside an email. It never changes, so once it's on this device it's not asked for again.
    func picture(_ messageId: String, _ partId: String) async throws -> (data: Data, type: String) {
        let name = "embedded:\(messageId)/\(partId)"
        let store = OfflineStore.of(account)
        if let kept = await store.image(from: name) { return kept }
        let data = try await attachment(messageId, partId)
        guard let type = EmbeddedPictures.type(of: data) else { throw APIError(message: "That file isn't a picture.", status: 0) }
        Task { await store.keepImage(data, type: type, from: name) }
        return (data, type)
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

    // ---------- written replies ----------

    /// A reply to a thread in your style, for you to check and send. `note` is what it should say. Nothing is saved.
    func writeReply(_ threadId: String, note: String) async throws -> String {
        // The AI alone may take a minute.
        let (data, _) = try await send("/api/threads/\(Self.path(threadId))/write", method: "POST", json: ["note": note], timeout: 100)
        let reply: WrittenReply = try await Self.decode(data)
        return reply.body
    }

    private nonisolated struct WrittenReply: Decodable { let body: String }

    func replies() async throws -> RepliesStatus { try await call("/api/replies") }

    func setReplies(ahead: Bool? = nil, model: String? = nil) async throws -> RepliesStatus {
        var body: [String: Any] = [:]
        if let ahead { body["ahead"] = ahead }
        if let model { body["model"] = model }
        return try await call("/api/replies", method: "POST", json: body)
    }

    // ---------- cleaning up ----------

    func cleanup() async throws -> Cleanup { try await call("/api/cleanup") }

    func setCleanup(auto: Bool) async throws -> Cleanup { try await call("/api/cleanup", method: "POST", json: ["auto": auto]) }

    /// A sender's latest emails, to look through before deciding.
    func cleanupMail(from sender: String) async throws -> CleanupMail {
        try await call("/api/cleanup/senders/\(Self.path(sender))")
    }

    /// What to do with a sender's mail from now on; nil goes back to not having decided.
    @discardableResult
    func decide(_ sender: String, _ decision: String?) async throws -> CleanupResult {
        try await call("/api/cleanup/senders", method: "POST", json: ["email": sender, "decision": decision ?? NSNull()])
    }

    // ---------- settings ----------

    func sorter() async throws -> SorterStatus { try await call("/api/sorter") }

    func setSorter(enabled: Bool? = nil, model: String? = nil) async throws -> SorterStatus {
        var body: [String: Any] = [:]
        if let enabled { body["enabled"] = enabled }
        if let model { body["model"] = model }
        return try await call("/api/sorter", method: "POST", json: body)
    }

    func forgetLesson(_ threadId: String) async throws -> SorterStatus {
        try await call("/api/sorter/lessons/\(Self.path(threadId))", method: "DELETE")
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
    private nonisolated struct LinkReply: Decodable { let link: String }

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
