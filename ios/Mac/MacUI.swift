import Observation
import SwiftUI

/// What the Mac window shows: the chosen sidebar row, the selected thread or draft, and the
/// sheets that are open. The mail itself lives in AppModel, shared with the phone.
@Observable
final class MacUI {
    var sidebar: String = debugStartScreen() == "review" ? "review" : "inbox"
    var selectedThread: String?
    var selectedDraft: Int?
    var compose: ComposeContext?
    var snoozing: ThreadSummary?
    var labels: [MailLabel] = []
    var searchResults: [ThreadSummary]?
    /// What's in the toolbar's search field.
    var query = ""
    var paletteOpen = false
    /// Whether the sidebar shows. ⌃⌘S and ⌘K's Toggle sidebar both change it. It starts hidden, since
    /// the inbox's tabs do its job, and Tern remembers when you show it.
    var columns: NavigationSplitViewVisibility = UserDefaults.standard.bool(forKey: "sidebarShown") ? .all : .doubleColumn {
        didSet { UserDefaults.standard.set(columns != .doubleColumn && columns != .detailOnly, forKey: "sidebarShown") }
    }

    static let mailboxes: [(id: String, name: String, icon: String)] = [
        ("inbox", "Inbox", "tray"),
        ("starred", "Starred", "star"),
        ("snoozed", "Snoozed", "clock"),
        ("sent", "Sent", "paperplane"),
        ("all", "All mail", "envelope"),
    ]

    /// The labels you see in the sidebar and on rows: yours and the sorter's, not Tern's own.
    var userLabels: [MailLabel] {
        labels.filter { $0.type == "user" && !$0.name.hasPrefix("Tern/") }.sorted { $0.name < $1.name }
    }

    /// The sorter's labels, in its own order. Labels from other mail apps stay on threads but
    /// out of the sidebar.
    static let sorterLabels = ["Needs reply", "Travel", "Receipts", "Newsletters", "Notifications", "Promos"]

    var sortedLabels: [MailLabel] {
        Self.sorterLabels.compactMap { name in userLabels.first { $0.name == name } }
    }

    func labelName(_ id: String) -> String? {
        userLabels.first { $0.id == id }?.name
    }

    func title(model: AppModel) -> String {
        if sidebar == "review" { return "Review" }
        if searchResults != nil { return "Search" }
        if let box = Self.mailboxes.first(where: { $0.id == sidebar }) { return box.name }
        return userLabels.first { "label:\($0.id)" == sidebar }?.name ?? "Mail"
    }

    /// The threads in the middle column right now.
    func visible(_ model: AppModel) -> [ThreadSummary] {
        searchResults ?? model.threads
    }

    func summary(_ id: String, model: AppModel) -> ThreadSummary? {
        visible(model).first { $0.id == id }
    }

    func choose(_ id: String, model: AppModel) {
        guard id != sidebar || searchResults != nil else { return }
        sidebar = id
        searchResults = nil
        selectedThread = nil
        selectedDraft = nil
        Task {
            if id == "review" {
                await model.loadReview()
            } else {
                await model.select(mailbox: id)
            }
        }
    }

    /// Searches all mail for what's in the search field and shows the matches in the list.
    func runSearch(model: AppModel) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        Task {
            let found = await model.search(q)
            selectedThread = nil
            searchResults = found
            if sidebar == "review" { sidebar = "inbox" }
        }
    }

    // ---------- acting on mail ----------

    /// Changes a thread, and if it's about to leave the list, selects the next one first.
    func act(_ action: ThreadAction, on t: ThreadSummary, model: AppModel) {
        let list = visible(model)
        if searchResults == nil, !AppModel.belongs(AppModel.predicted(t, action), in: model.mailbox),
           let i = list.firstIndex(where: { $0.id == t.id }) {
            let rest = list.filter { $0.id != t.id }
            selectedThread = rest.isEmpty ? nil : rest[min(i, rest.count - 1)].id
        }
        Task { await model.perform(action, on: t) }
    }

    func done(_ t: ThreadSummary, model: AppModel) {
        act(t.inInbox ? .archive : .unarchive, on: t, model: model)
    }

    func toggleStar(_ t: ThreadSummary, model: AppModel) {
        act(t.starred ? .unstar : .star, on: t, model: model)
    }

    func reply(_ threadId: String, all: Bool, model: AppModel) {
        Task {
            do {
                compose = try await model.replyContext(for: threadId, all: all)
            } catch {
                model.show(error.localizedDescription, actionId: nil)
            }
        }
    }

    func step(_ delta: Int, model: AppModel) {
        let list = visible(model)
        guard !list.isEmpty else { return }
        guard let id = selectedThread, let i = list.firstIndex(where: { $0.id == id }) else {
            selectedThread = list.first?.id
            return
        }
        selectedThread = list[min(max(i + delta, 0), list.count - 1)].id
    }

    /// The single-key shortcuts from the web app: E done, S star, H snooze, R reply,
    /// A reply all, U unread, J and K to move, C to write.
    func handleKey(_ characters: String, model: AppModel) -> KeyPress.Result {
        switch characters {
        case "j":
            step(1, model: model)
            return .handled
        case "k":
            step(-1, model: model)
            return .handled
        case "c":
            compose = ComposeContext()
            return .handled
        default:
            break
        }
        guard let id = selectedThread, let t = summary(id, model: model) else { return .ignored }
        switch characters {
        case "e": done(t, model: model)
        case "s": toggleStar(t, model: model)
        case "h": snoozing = t
        case "r": reply(t.id, all: false, model: model)
        case "a": reply(t.id, all: true, model: model)
        case "u": act(t.unread ? .read : .unread, on: t, model: model)
        default: return .ignored
        }
        return .handled
    }
}
