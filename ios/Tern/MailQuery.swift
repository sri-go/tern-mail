import Foundation

/// Reads a search the way Gmail does, for looking through the mail on this device without a connection.
/// The server has the same rules in `src/worker/query.ts`, and `test/search-cases.json` holds both to them.
nonisolated struct MailQuery {
    struct Word {
        var text: String
        var not: Bool
    }

    struct Filter {
        var name: String
        var value: String
        var not: Bool
    }

    /// Each has to be somewhere in the thread, or nowhere in it with `not`.
    private(set) var words: [Word] = []
    private(set) var filters: [Filter] = []
    /// What only Gmail can look for. The mail here can't answer a search with any of these.
    private(set) var unsupported: [String] = []

    private static let names: Set = ["from", "to", "cc", "bcc", "subject", "filename", "has", "is", "in", "label",
                                     "after", "before", "newer", "older", "newer_than", "older_than"]
    private static let gmailOnly: Set = ["category", "list", "deliveredto", "rfc822msgid", "size", "larger", "smaller", "larger_than", "smaller_than"]
    private static let values: [String: Set<String>] = [
        "has": ["attachment"],
        "is": ["unread", "read", "starred", "important", "snoozed"],
        "in": ["inbox", "sent", "starred", "snoozed", "anywhere", "all"],
    ]
    private static let dated: Set = ["after", "before", "newer", "older", "newer_than", "older_than"]

    init(_ text: String) {
        for part in Self.parts(of: text) {
            let not = part.count > 1 && part.hasPrefix("-")
            let term = not ? String(part.dropFirst()) : part
            let name = Self.name(of: term) ?? ""
            if Self.gmailOnly.contains(name) {
                unsupported.append(name + ":")
            } else if Self.names.contains(name) {
                let value = Self.value(of: term)
                if value.isEmpty { continue } // still being typed
                let lowered = value.lowercased()
                let known = Self.values[name]?.contains(lowered) ?? (!Self.dated.contains(name) || Self.moment(name, lowered, now: .now) != nil)
                // Which addresses are yours is for Gmail to say.
                let mine = lowered == "me" && ["to", "cc", "bcc"].contains(name)
                if known, !mine, !value.hasPrefix("("), !value.hasPrefix("{") {
                    filters.append(Filter(name: name, value: lowered, not: not))
                } else {
                    unsupported.append("\(name):\(value)")
                }
            } else if term == "OR" || term == "AROUND" || term.hasPrefix("{") || (not && term.hasPrefix("(")) {
                unsupported.append(term)
            } else {
                // Words in brackets all have to match, as they do without them.
                var word = term[...]
                if !term.contains("\"") {
                    word = word.drop { $0 == "(" }
                    while word.last == ")" { word.removeLast() }
                }
                let bare = Self.bare(String(word)).lowercased()
                if !bare.isEmpty { words.append(Word(text: bare, not: not)) }
            }
        }
    }

    // ---------- reading what's typed ----------

    /// Splits on spaces outside quotes.
    static func parts(of text: String) -> [String] {
        var parts: [String] = []
        var part = "", quoted = false
        for c in text {
            if c == "\"" { quoted.toggle() }
            if !quoted, c.isWhitespace {
                if !part.isEmpty { parts.append(part) }
                part = ""
            } else {
                part.append(c)
            }
        }
        return part.isEmpty ? parts : parts + [part]
    }

    /// The text as it can be searched: without a filter that has nothing after it yet, such as "from:".
    static func ready(_ text: String) -> String {
        parts(of: text).filter { !isUnfinished($0) }.joined(separator: " ")
    }

    /// Whether the text ends in a filter that needs something after it.
    static func needsMore(_ text: String) -> Bool {
        parts(of: text).last.map(isUnfinished) ?? false
    }

    private static func isUnfinished(_ part: String) -> Bool {
        let term = part.hasPrefix("-") ? String(part.dropFirst()) : part
        guard let name = name(of: term), names.contains(name) || gmailOnly.contains(name) else { return false }
        return value(of: term).isEmpty
    }

    private static func name(of term: String) -> String? {
        term.firstIndex(of: ":").map { term[..<$0].lowercased() }
    }

    private static func value(of term: String) -> String {
        term.firstIndex(of: ":").map { bare(String(term[term.index(after: $0)...])) } ?? ""
    }

    private static func bare(_ text: String) -> String {
        text.replacing("\"", with: "").trimmingCharacters(in: .whitespaces)
    }

    /// The time a filter such as before:2026/12/01 or older_than:1y is about. Nil if it isn't one.
    private static func moment(_ name: String, _ value: String, now: Date) -> Date? {
        let calendar = Calendar.current
        if name.hasSuffix("_than") {
            let units: [Character: Calendar.Component] = ["d": .day, "m": .month, "y": .year]
            guard let unit = value.last.flatMap({ units[$0] }), value.count <= 5, let count = number(value.dropLast()) else { return nil }
            return calendar.date(byAdding: unit, value: -count, to: now)
        }
        if (9...10).contains(value.count), let seconds = number(value[...]) { return Date(timeIntervalSince1970: Double(seconds)) }
        let parts = value.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "-" }
        guard parts.count == 3, parts[0].count == 4, let year = number(parts[0]), let month = number(parts[1]), let day = number(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static func number(_ text: Substring) -> Int? {
        text.allSatisfy { $0.isASCII && $0.isNumber } ? Int(text) : nil
    }

    // ---------- looking through a thread ----------

    /// What a search looks at in one email. The text is in lower case.
    struct Email {
        var from: String
        var to: String
        var cc: String
        var bcc: String
        var subject: String
        /// The names of the files attached to it, without the pictures inside its text.
        var files: [String]
        var date: Date
        var isMine: Bool
    }

    struct Thread {
        /// Everything in it that a word can be in, in lower case.
        var text: String
        var emails: [Email]
        var unread = false
        var starred = false
        var inInbox = false
        var snoozed = false
        /// The ids of its labels.
        var labels: Set<String> = []
    }

    /// `labelNames` gives each label's name by its id. Always false when the search has something `unsupported`.
    func matches(_ thread: Thread, labelNames: [String: String], now: Date = .now) -> Bool {
        guard unsupported.isEmpty, words.allSatisfy({ thread.text.contains($0.text) != $0.not }) else { return false }
        var perEmail: [Filter] = []
        for filter in filters {
            if let fits = Self.fits(filter, thread, labelNames) {
                if fits == filter.not { return false }
            } else {
                perEmail.append(filter)
            }
        }
        // As in Gmail, one email has to fit all of these: a file from Sam, not a file and something from Sam.
        return perEmail.isEmpty || thread.emails.contains { email in
            perEmail.allSatisfy { Self.fits($0, email, now: now) != $0.not }
        }
    }

    /// Nil for a filter that's about one email rather than the whole thread.
    private static func fits(_ filter: Filter, _ thread: Thread, _ labelNames: [String: String]) -> Bool? {
        if filter.name == "label" {
            let wanted = hyphened(filter.value)
            return thread.labels.contains { labelNames[$0].map(hyphened) == wanted }
        }
        guard filter.name == "is" || filter.name == "in" else { return nil }
        return switch filter.value {
        case "unread": thread.unread
        case "read": !thread.unread
        case "starred": thread.starred
        case "snoozed": thread.snoozed
        case "inbox": thread.inInbox
        case "important": thread.labels.contains("IMPORTANT")
        case "sent": thread.labels.contains("SENT")
        default: true // in:anywhere
        }
    }

    private static func fits(_ filter: Filter, _ email: Email, now: Date) -> Bool {
        switch filter.name {
        case "from": filter.value == "me" ? email.isMine : email.from.contains(filter.value)
        case "to": [email.to, email.cc, email.bcc].contains { $0.contains(filter.value) } // as in Gmail
        case "cc": email.cc.contains(filter.value)
        case "bcc": email.bcc.contains(filter.value)
        case "subject": email.subject.contains(filter.value)
        case "has": !email.files.isEmpty
        case "filename": email.files.contains { $0.contains(filter.value) }
        case "after", "newer", "newer_than": moment(filter.name, filter.value, now: now).map { email.date >= $0 } ?? false
        default: moment(filter.name, filter.value, now: now).map { email.date < $0 } ?? false
        }
    }

    /// A label's name the way Gmail wants it in a search: "Work/Big Clients" is label:work-big-clients.
    static func hyphened(_ label: String) -> String {
        label.lowercased().replacing(" ", with: "-").replacing("/", with: "-")
    }
}
