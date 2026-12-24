import Foundation

/// Something to search for, offered while you type: a filter, a person, or an earlier search.
nonisolated struct SearchSuggestion: Identifiable, Hashable {
    var title: String
    /// What it types, such as "is:unread".
    var detail: String
    var icon: String
    /// The whole search once it's chosen.
    var text: String
    /// Whether the search can run, or something has to follow, as after "from:".
    var ready = true

    var id: String { text }
}

extension SearchSuggestion {
    /// One of Gmail's filters. One that ends in a colon needs something after it.
    private struct Filter {
        let title: String
        let text: String
        let icon: String
        var takesValue: Bool { text.hasSuffix(":") }

        init(_ title: String, _ text: String, _ icon: String) {
            self.title = title
            self.text = text
            self.icon = icon
        }
    }

    /// Offered before you've typed anything.
    private static let common = [
        Filter("From", "from:", "person"),
        Filter("To", "to:", "paperplane"),
        Filter("Has attachment", "has:attachment", "paperclip"),
        Filter("Unread", "is:unread", "envelope.badge"),
        Filter("Starred", "is:starred", "star"),
        Filter("Subject", "subject:", "text.alignleft"),
        Filter("Last 7 days", "newer_than:7d", "calendar"),
    ]

    /// Offered once you type the start of one.
    private static let more = [
        Filter("Read", "is:read", "envelope.open"),
        Filter("Important", "is:important", "bookmark"),
        Filter("In the inbox", "in:inbox", "tray"),
        Filter("Sent", "in:sent", "paperplane"),
        Filter("Snoozed", "in:snoozed", "clock"),
        Filter("Label", "label:", "tag"),
        Filter("File name", "filename:", "doc"),
        Filter("Before a date", "before:", "calendar"),
        Filter("After a date", "after:", "calendar"),
        Filter("Last 30 days", "newer_than:30d", "calendar"),
        Filter("Older than a year", "older_than:1y", "calendar"),
        Filter("Cc", "cc:", "person.2"),
    ]

    /// The common filters `text` doesn't have yet, to add at its end.
    static func filters(for text: String) -> [SearchSuggestion] {
        // After "from:" comes a person, not another filter.
        guard !MailQuery.needsMore(text) else { return [] }
        let used = MailQuery.parts(of: text.lowercased())
        let start = text.isEmpty || text.last == " " ? text : text + " "
        return common.filter { filter in !used.contains { $0.hasPrefix(filter.text) } }.map { suggestion($0, after: start) }
    }

    /// What the word being typed could be the start of.
    static func matches(_ text: String, people: [Contact], labels: [MailLabel], limit: Int) -> [SearchSuggestion] {
        guard let word = MailQuery.parts(of: text).last, text.last?.isWhitespace == false, !word.contains("\"") else { return [] }
        let minus = word.hasPrefix("-") ? "-" : ""
        let start = String(text.dropLast(word.count)) + minus
        let typed = word.dropFirst(minus.count).lowercased()

        if let colon = typed.firstIndex(of: ":") {
            let name = String(typed[...colon]), value = String(typed[typed.index(after: colon)...])
            if let found = values(of: name, matching: value, people: people, labels: labels) {
                return found.prefix(limit).filter { $0.detail != typed }.map {
                    SearchSuggestion(title: $0.title, detail: $0.detail, icon: $0.icon, text: start + $0.text + " ")
                }
            }
        }
        guard typed.count > 1 else { return [] }
        let filters = (common + more).filter { filter in
            filter.text != typed && (filter.text.hasPrefix(typed) || filter.title.lowercased().split(separator: " ").contains { $0.hasPrefix(typed) })
        }
        let senders = typed.contains(":") ? [] : Addresses.matches(typed, in: people, without: [], limit: 2).map {
            SearchSuggestion(title: "From \($0.name.isEmpty ? $0.email : $0.name)", detail: "from:\($0.email)", icon: "person", text: "\(start)from:\($0.email) ")
        }
        return Array((filters.prefix(3).map { suggestion($0, after: start) } + senders).prefix(limit))
    }

    /// Earlier searches that start with what's typed, or all of them before you type.
    static func recent(_ searches: [String], for text: String, limit: Int) -> [SearchSuggestion] {
        let typed = text.trimmingCharacters(in: .whitespaces).lowercased()
        return searches.filter { typed.isEmpty || ($0.lowercased().hasPrefix(typed) && $0.lowercased() != typed) }.prefix(limit).map {
            SearchSuggestion(title: $0, detail: "", icon: "clock", text: $0)
        }
    }

    private static func suggestion(_ filter: Filter, after start: String) -> SearchSuggestion {
        SearchSuggestion(title: filter.title, detail: filter.text, icon: filter.icon, text: start + filter.text + (filter.takesValue ? "" : " "), ready: !filter.takesValue)
    }

    /// What can follow a filter's name. Nil for one that takes anything, or that isn't a filter with values to offer.
    private static func values(of name: String, matching value: String, people: [Contact], labels: [MailLabel]) -> [Filter]? {
        switch name {
        case "from:", "to:", "cc:", "bcc:":
            let found = value.isEmpty ? people : Addresses.matches(value, in: people, without: [], limit: 6)
            return found.prefix(6).map { Filter($0.name.isEmpty ? $0.email : $0.name, name + $0.email, "person") }
        case "label:":
            let wanted = MailQuery.hyphened(value)
            return labels.filter { $0.type == "user" && !$0.name.hasPrefix("Tern/") }
                .map { Filter($0.name, name + MailQuery.hyphened($0.name), MailLabel.icon(for: $0.name)) }
                .filter { $0.text.hasPrefix(name + wanted) }
        case "before:", "after:":
            let calendar = Calendar.current
            let starts = [Calendar.Component.month, .year].compactMap { calendar.dateInterval(of: $0, for: .now)?.start }
            return Set(starts).sorted(by: >).map { day in
                let parts = calendar.dateComponents([.year, .month, .day], from: day)
                let typed = String(format: "%04d/%02d/%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
                let title = "\(name == "before:" ? "Before" : "Since") \(day.formatted(.dateTime.month(.wide).day().year()))"
                return Filter(title, name + typed, "calendar")
            }.filter { $0.text.hasPrefix(name + value) }
        case "newer_than:", "older_than:":
            let newer = name == "newer_than:"
            return [("7d", "Last 7 days", "Older than 7 days"), ("30d", "Last 30 days", "Older than 30 days"), ("1y", "Last 12 months", "Older than a year")]
                .map { Filter(newer ? $0.1 : $0.2, name + $0.0, "calendar") }
                .filter { $0.text.hasPrefix(name + value) }
        default:
            return nil
        }
    }
}

extension AppModel {
    /// What the suggestions are made of, for when the search field gets the cursor.
    func loadSearchHelp() async {
        recentSearches = await OfflineStore.shared.searches()
        await loadContacts()
    }

    /// Remembers a search you ran, on this device only.
    func remember(search text: String) {
        let text = MailQuery.ready(text)
        guard !text.isEmpty else { return }
        Task { recentSearches = await OfflineStore.shared.keep(search: text) }
    }

    /// Forgets one search, or all of them.
    func forget(search text: String? = nil) {
        Task { recentSearches = await OfflineStore.shared.forget(search: text) }
    }
}
