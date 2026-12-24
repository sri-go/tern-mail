import Foundation

// The shapes Tern's server sends. They mirror src/shared/types.ts. Times are milliseconds since 1970.
// They're nonisolated so replies decode off the main thread, which would otherwise drop frames.

nonisolated struct ThreadSummary: Codable, Identifiable, Hashable {
    let id: String
    var subject: String
    var snippet: String
    var fromName: String
    var fromEmail: String
    var participants: [String]
    var lastMessageAt: Double
    var messageCount: Int
    var labels: [String]
    var unread: Bool
    var starred: Bool
    var inInbox: Bool
    var snoozedUntil: Double?
    /// Who you wrote to, while every email in it is yours. Nil from a server or a saved list from before it.
    var sentTo: [String]?

    var sender: String { fromName.isEmpty ? fromEmail : fromName }

    /// Who it's with: the sender, or "To Ana, Leo" when nobody has answered you yet.
    var correspondent: String {
        guard let sentTo, !sentTo.isEmpty else { return sender }
        return "To \(sentTo.joined(separator: ", "))"
    }
}

nonisolated struct Message: Codable, Identifiable, Hashable {
    let id: String
    var threadId: String
    var fromName: String
    var fromEmail: String
    var to: String
    var cc: String
    /// Only on mail you sent.
    var bcc: String?
    var replyTo: String
    var subject: String
    var date: Double
    var snippet: String
    var bodyText: String
    var bodyHtml: String
    /// Set on mail sent from Tern with read status on.
    var readStatus: ReadStatus?
    /// Nil when the server couldn't list them.
    var attachments: [MailAttachment]?

    var sender: String { fromName.isEmpty ? fromEmail : fromName }
    var recipients: String? { Recipients.line(to: to, cc: cc, bcc: bcc) }

    /// Whether a file on it can hold an invitation. The server uses the same rule.
    var hasInvitation: Bool {
        attachments?.contains { file in
            ["text/calendar", "application/ics"].contains(file.mimeType.lowercased()) || file.filename.lowercased().hasSuffix(".ics")
        } ?? false
    }

    /// Whether the message has HTML for MessageBodyView to render.
    var hasHTML: Bool { bodyHtml.contains { !$0.isWhitespace } }

    /// The message as plain text, for mail with no HTML part.
    var displayBody: String {
        let text = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        return PlainText.fromHTML(bodyHtml)
    }
}

nonisolated enum Recipients {
    /// "To Ana, cc Leo, bcc Sam", or nil when there's nobody.
    static func line(to: String, cc: String, bcc: String?) -> String? {
        let parts = [("to", to), ("cc", cc), ("bcc", bcc ?? "")].filter { !$0.1.isEmpty }.map { "\($0.0) \($0.1)" }
        guard let first = parts.first else { return nil }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + parts.dropFirst()).joined(separator: ", ")
    }
}

/// A file in an email. The file itself is downloaded when you open it.
nonisolated struct MailAttachment: Codable, Identifiable, Hashable {
    var partId: String
    var filename: String
    var mimeType: String
    var size: Int
    var contentId: String?
    /// Shown inside the email's body rather than attached as a file.
    var inline: Bool

    var id: String { partId }
}

/// A file on a draft.
nonisolated struct DraftAttachment: Codable, Identifiable, Hashable {
    let id: Int
    var filename: String
    var mimeType: String
    var size: Int
    var contentId: String?
    /// False if the upload was cut off.
    var uploaded: Bool
}

/// How often a sent message's hidden image was loaded. A hint, not proof: some mail apps
/// load images before anyone reads, and others block them.
nonisolated struct ReadStatus: Codable, Hashable {
    var opens: Int
    var firstOpenedAt: Double?
    var lastOpenedAt: Double?

    var label: String {
        guard opens > 0, let last = lastOpenedAt else { return "Not opened yet" }
        return opens == 1 ? "Opened \(Fmt.relative(last))" : "Opened \(opens) times, last \(Fmt.relative(last))"
    }
}

nonisolated struct ThreadDetail: Codable, Identifiable, Hashable {
    let id: String
    var subject: String
    var starred: Bool
    var unread: Bool
    var inInbox: Bool
    var labels: [String]
    var snoozedUntil: Double?
    var messages: [Message]
    /// Which version of the thread this is. Sent along when asking for it again.
    var version: String?
}

/// A thread as the server sends it. Without its emails when they're the same as in the copy this app has.
nonisolated struct ThreadUpdate: Decodable {
    let id: String
    let subject: String
    let starred: Bool
    let unread: Bool
    let inInbox: Bool
    let labels: [String]
    let snoozedUntil: Double?
    let messages: [Message]?
}

nonisolated extension ThreadDetail {
    /// The update, with any emails it leaves out taken from the copy it was asked for with.
    init(_ update: ThreadUpdate, version: String?, held: ThreadDetail?) throws {
        guard let messages = update.messages ?? held?.messages else { throw APIError(message: "The server didn't send the email.", status: 0) }
        self.init(id: update.id, subject: update.subject, starred: update.starred, unread: update.unread, inInbox: update.inInbox,
                  labels: update.labels, snoozedUntil: update.snoozedUntil, messages: messages, version: version)
    }

    /// Roughly how much memory it takes: its emails' text.
    var size: Int { messages.reduce(0) { $0 + $1.bodyHtml.utf8.count + $1.bodyText.utf8.count } }
}

/// When sync last stored changed mail, when the last change was made, and how the last sync went.
nonisolated struct Changes: Codable, Equatable {
    var syncedAt: Double
    var actedAt: Double
    var lastSyncAt: Double?
    var lastSyncError: String?
    /// Every account, each with its unread count. Nil from a server that has only the one.
    var accounts: [MailAccount]?
}

/// How much is in each section and tab.
nonisolated struct Counts: Decodable {
    let changes: Changes
    let sections: [MailSection]
    let splits: [SplitTab]
}

/// Everything that shows before an email is opened.
nonisolated struct Home: Decodable {
    let changes: Changes
    let account: AccountStatus
    let sections: [MailSection]
    let splits: [SplitTab]
    /// The list of each tab, or of the inbox without tabs, and of the mailbox that's open.
    let lists: [String: [ThreadSummary]]
    let drafts: [Draft]
    let scheduled: [Draft]
    let agentActions: [ActionRecord]
    let labels: [MailLabel]
    let signature: RichText
    /// Nil from a server from before it.
    let packages: [Package]?
    /// Nil from a server from before it.
    let bookings: [Booking]?
    /// How many senders there are to clean up after. Nil from a server from before that.
    let cleanup: Int?
}

/// The mail to keep on this device.
nonisolated struct RecentMail: Decodable {
    /// The recent threads, newest first, then any older ones that are in the lists.
    let threads: [ThreadSummary]
    /// The top of some mailboxes, as ids of the threads above.
    let lists: [String: [String]]
}

nonisolated extension ThreadSummary {
    /// The row for a thread that was opened from outside any list.
    init(_ detail: ThreadDetail) {
        let last = detail.messages.last
        self.init(id: detail.id, subject: detail.subject, snippet: last?.snippet ?? "", fromName: last?.fromName ?? "", fromEmail: last?.fromEmail ?? "",
                  participants: [], lastMessageAt: last?.date ?? 0, messageCount: detail.messages.count, labels: detail.labels, unread: detail.unread,
                  starred: detail.starred, inInbox: detail.inInbox, snoozedUntil: detail.snoozedUntil)
    }
}

nonisolated struct MailLabel: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var type: String
}

/// One of the sections in the segmented control: a mailbox such as "inbox", or "label:<id>".
nonisolated struct MailSection: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var count: Int
    /// Nil from a server that doesn't count them yet.
    var unread: Int?
}

nonisolated struct Draft: Codable, Identifiable, Hashable {
    let id: Int
    var createdAt: Double
    var updatedAt: Double
    var createdBy: String
    var threadId: String?
    var threadSubject: String?
    var to: String
    var cc: String
    var bcc: String?
    var subject: String
    var body: String
    /// The body's formatting. Nil from a server that doesn't have it yet.
    var marks: [Mark]?
    /// Whether your signature goes below it.
    var signature: Bool?
    var reason: String
    var status: String
    /// Set while the server holds a message you've sent: when it goes out.
    var sendAt: Double?
    /// Why the last attempt to send it didn't work.
    var sendError: String?
    var forwardOfMessageId: String?
    var attachments: [DraftAttachment]?

    /// Written by you, and saved until you finish it, rather than by an agent.
    var isMine: Bool { createdBy == "human" }

    /// Sent, and held for the few seconds you can undo it, rather than until a time you picked.
    var heldForUndo: Bool { sendAt.map { $0 - updatedAt < 60_000 } ?? false }

    var content: RichText { RichText(text: body, marks: marks ?? []) }
    var hasRecipient: Bool { !(to + cc + (bcc ?? "")).isEmpty }
    /// Everyone it goes to, so nobody is on it unseen.
    var recipients: String { Recipients.line(to: to, cc: cc, bcc: bcc) ?? "No recipient yet" }
}

nonisolated struct ActionRecord: Codable, Identifiable, Hashable {
    let id: Int
    var createdAt: Double
    var actor: String
    var kind: String
    var threadId: String?
    var threadSubject: String?
    var reason: String
    var canUndo: Bool
    var undoneAt: Double?

    var verb: String {
        switch kind {
        case "archive": "Marked done"
        case "unarchive": "Moved to inbox"
        case "mark_read": "Marked read"
        case "mark_unread": "Marked unread"
        case "star": "Starred"
        case "unstar": "Unstarred"
        case "label": "Labeled"
        case "snooze": "Snoozed"
        case "unsnooze": "Unsnoozed"
        case "draft": "Drafted a reply"
        case "discard_draft": "Discarded a draft"
        case "schedule_send": "Scheduled a send"
        case "answer_invitation": "Answered an invitation"
        case "add_event": "Added an event"
        case "send_failed": "Couldn't send"
        case "send": "Sent"
        default: kind.capitalized
        }
    }
}

nonisolated struct AccountStatus: Codable, Equatable {
    var email: String
    var demo: Bool
    var gmailConnected: Bool
    var lastSyncAt: Double?
    var lastSyncError: String?
    var pendingDrafts: Int
    var mcpTokenSet: Bool
}

/// The built-in sorter's switches, the AI model it asks, and the ones to choose from.
nonisolated struct SorterStatus: Codable {
    var enabled: Bool
    var archiveNoise: Bool
    /// Whether it can reach the chosen model: "connected", "missing" (no API key) or "demo".
    var claude: String
    var lastRunAt: Double?
    var lastError: String?
    /// The chosen model's id. This and `providers` are missing on a server from before the choice.
    var model: String?
    var providers: [AIProvider]?
    /// What you've taught it, newest first.
    var lessons: [SortLesson]?
}

/// The replies Tern writes: whether it also drafts them before you ask, and the AI model it asks.
nonisolated struct RepliesStatus: Codable {
    var ahead: Bool
    /// Whether it can reach the chosen model: "connected", "missing" (no API key) or "demo".
    var ai: String
    var model: String
    var providers: [AIProvider]
    /// Why the last draft it tried to write by itself didn't work.
    var lastError: String?
}

/// A company whose AI models can sort mail and write replies.
nonisolated struct AIProvider: Codable, Identifiable {
    var id: String
    var name: String
    /// The Worker secret that holds its API key, and whether that is set.
    var secret: String
    var ready: Bool
    var models: [AIModel]
}

nonisolated struct AIModel: Codable, Identifiable {
    var id: String
    var name: String
}

nonisolated struct ActResult: Codable {
    var actionId: Int?
    var changed: Bool
    var thread: ThreadSummary?
}

/// What sending answers. With `sendAt` set the server is holding the message until then.
nonisolated struct SendResult: Codable {
    var actionId: Int?
    var sendAt: Double?
    /// How many seconds Undo Send holds it. Nil when it went out at once or was scheduled.
    var undoSeconds: Int?
}

nonisolated struct UndoSendSetting: Codable, Equatable {
    var seconds: Int
    var choices: [Int]
}

nonisolated struct ReplyInfo: Codable {
    var to: String
    var cc: String
    var subject: String
}

nonisolated extension Double {
    /// A server time (milliseconds since 1970) as a Date.
    var serverDate: Date { Date(timeIntervalSince1970: self / 1000) }
}

nonisolated extension Date {
    var serverMillis: Int { Int(timeIntervalSince1970 * 1000) }
}
