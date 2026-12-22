import Observation
import SwiftUI

/// What the Mac window shows: the chosen sidebar row, the selected thread or draft, and the
/// sheets that are open. The mail itself lives in AppModel, shared with the phone.
@Observable
final class MacUI {
    var sidebar: String = ["review", "calendar"].first { $0 == debugStartScreen() } ?? "inbox"
    /// Whether the window is on a list of mail, rather than on Review or the calendar.
    var showsMail: Bool { sidebar != "review" && sidebar != "calendar" }
    var selectedThread: String? {
        didSet {
            if inlineReply?.threadId != selectedThread { closeReply() }
            if oldValue != selectedThread { focusedMessage = nil }
        }
    }
    /// The email picked inside an open conversation stack; the reading pane opens that one.
    /// Nil means the conversation's newest. Set it after `selectedThread`, which clears it.
    var focusedMessage: String?
    /// The threads selected together, and where that selection started. See MacSelection.swift.
    var picked: Set<String> = []
    var pickAnchor: String?
    /// The reply being written in the box under the open thread, if any.
    var inlineReply: DraftWriter?
    var inlineReplyAll = false
    /// Bumped to put the cursor in the reply box, or to hand the keys back to the mail list.
    var replyFocus = 0
    var listFocus = 0
    /// Bumped by each move with J, K or the arrows, so the list scrolls to where it landed.
    var steps = 0
    var selectedDraft: Int?
    /// The email being written in the right pane. Clicking another email only covers it: it stays here,
    /// with a row above the list to come back to, until you send, close or discard it.
    var compose: DraftWriter? {
        didSet {
            guard oldValue !== compose else { return }
            // One that moved to a window of its own is still being written there.
            if let oldValue, !windows.contains(where: { $0 === oldValue }) { oldValue.close() }
            writing = compose != nil
            if writing { picked = [] }
        }
    }
    /// Whether the right pane shows `compose`, rather than the email, draft or week you're on.
    private(set) var writing = false
    /// The emails being written in windows of their own, beside whatever this window shows.
    private(set) var windows: [DraftWriter] = []
    /// Set to have MacRootView open that email's window, or bring it to the front.
    var raising: UUID?
    /// Whether the draft open in Review has changes that aren't saved yet.
    var draftEdited = false
    /// Relaunching would lose this text, so Relaunch to update waits for it.
    var hasUnsentText: Bool { writing || !windows.isEmpty || compose?.unsaved == true || compose?.sending == true || draftEdited || !(inlineReply?.fields.body ?? "").isEmpty || inlineReply?.busy == true }
    var relaunchHelp: String {
        hasUnsentText ? "Finish or discard what you're writing first" : "Install the downloaded update and reopen Tern"
    }
    var snoozing: ThreadSummary?
    /// The stacks you've opened, by the id of each one's newest email. Folded otherwise.
    var openStacks: Set<String> = []
    var labels: [MailLabel] = [] {
        // Sorted and indexed once here, not on every row and sidebar redraw.
        didSet {
            userLabels = labels.filter { $0.type == "user" && !$0.name.hasPrefix("Tern/") }.sorted { $0.name < $1.name }
            labelNames = Dictionary(userLabels.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let byName = Dictionary(userLabels.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            sortedLabels = Self.sorterLabels.compactMap { byName[$0] }
        }
    }
    var searchResults: [ThreadSummary]? {
        // Another list now, so nothing selected in the last one carries over.
        didSet { picked = [] }
    }
    /// Whether a search is on its way. Gmail can take a few seconds, so the title says so.
    private(set) var searching = false
    @ObservationIgnored private var search: Task<Void, Never>?
    /// What's in the toolbar's search field.
    var query = ""
    var paletteOpen = false
    /// Whether the sidebar shows. ⌘B and ⌘K's Toggle sidebar both change it. It starts hidden, since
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
    private(set) var userLabels: [MailLabel] = []
    private var labelNames: [String: String] = [:]

    /// The sorter's labels, in its own order. Labels from other mail apps stay on threads but
    /// out of the sidebar.
    static let sorterLabels = ["Needs reply", "Travel", "Receipts", "Newsletters", "Notifications", "Promos"]

    private(set) var sortedLabels: [MailLabel] = []

    func labelName(_ id: String) -> String? {
        labelNames[id]
    }

    func title(model: AppModel) -> String {
        if searching { return "Searching…" }
        if sidebar == "review" { return "Review" }
        if sidebar == "calendar" { return "Calendar" }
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

    /// The thread open on the right, for the toolbar.
    func openSummary(model: AppModel) -> ThreadSummary? {
        selectedThread.flatMap { summary($0, model: model) }
    }

    func choose(_ id: String, model: AppModel) {
        // Another list of mail can show beside what you're writing. Review and the calendar need the pane.
        if id == "review" || id == "calendar" { leaveWriting() }
        guard id != sidebar || searchResults != nil || searching else { return }
        sidebar = id
        endSearch()
        selectedThread = nil
        selectedDraft = nil
        // Runs up to the first request at once, so the title, list and email change together.
        Task.immediate {
            if id == "review" {
                await model.loadReview()
            } else if showsMail {
                await model.select(mailbox: id)
            }
        }
        if showsMail { selectedThread = model.threads.first?.id }
    }

    /// Searches all mail for what's in the search field and shows the matches in the list.
    func runSearch(model: AppModel) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        search?.cancel()
        searching = true
        search = Task {
            let answer = await model.search(q)
            // Not if you cleared it, searched for something else or went to another mailbox meanwhile.
            guard !Task.isCancelled else { return }
            searching = false
            switch answer {
            case .success(let found):
                selectedThread = nil
                searchResults = found
                if !showsMail { sidebar = "inbox" }
            case .failure(let error):
                model.showProblem("Couldn't search: \(error.message)")
            }
        }
    }

    /// Leaves the search, and drops one that hasn't answered yet.
    func endSearch() {
        search?.cancel()
        searching = false
        searchResults = nil
    }

    /// ⌘B, and Toggle sidebar in ⌘K.
    func toggleSidebar() {
        withAnimation(Motion.move) { columns = columns == .all ? .doubleColumn : .all }
    }

    // ---------- acting on mail ----------

    /// Changes a thread, and if it's about to leave the list, selects the next one first.
    func act(_ action: ThreadAction, on t: ThreadSummary, model: AppModel) {
        let list = visible(model)
        if searchResults != nil {
            picked = []
        } else if !AppModel.belongs(AppModel.predicted(t, action), in: model.mailbox) {
            picked.remove(t.id)
            if selectedThread == t.id, let i = list.firstIndex(where: { $0.id == t.id }) {
                let rest = list.filter { $0.id != t.id }
                selectedThread = rest.isEmpty ? nil : rest[min(i, rest.count - 1)].id
            }
        }
        // At once, so the row leaves in the same frame the selection moves on.
        Task.immediate { await model.perform(action, on: t) }
    }

    func done(_ t: ThreadSummary, model: AppModel) {
        act(t.inInbox ? .archive : .unarchive, on: t, model: model)
    }

    func toggleStar(_ t: ThreadSummary, model: AppModel) {
        act(t.starred ? .unstar : .star, on: t, model: model)
    }

    /// Starts a new message in the right pane.
    func write(model: AppModel) {
        compose = DraftWriter(ComposeContext(), model: model)
        if !windows.isEmpty { Self.showMain() }
    }

    /// Goes back to the email being written.
    func resumeWriting() {
        writing = compose != nil
    }

    /// Moves the email being written to a window of its own, so you can read others beside it.
    /// MacRootView opens the window.
    func popOut(_ writer: DraftWriter) {
        guard compose === writer else { return }
        writer.completing = false
        windows.append(writer)
        compose = nil
        raise(writer)
    }

    func raise(_ writer: DraftWriter) { raising = writer.id }

    /// Puts an email from its own window back in the right pane. One being written there is saved as a draft.
    func popIn(_ writer: DraftWriter) {
        guard windows.contains(where: { $0 === writer }) else { return }
        writer.completing = false
        compose = writer
        windows.removeAll { $0 === writer }
        Self.showMain()
    }

    /// Makes the main window the one you're typing in, when a compose window was.
    private static func showMain() {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
    }

    /// The window with this draft, if it's in one.
    func window(draft id: Int?) -> DraftWriter? { id.flatMap { id in windows.first { $0.draftId == id } } }

    func closeAllWriting() {
        compose = nil
        for writer in windows { finishWriting(writer) }
    }

    /// Shows what's behind the email being written, which waits above the list, unless it's still empty.
    func leaveWriting() {
        guard writing else { return }
        writing = false
        if compose?.worthKeeping == false { compose = nil }
    }

    /// Keeps what was being written in a window that has closed. Not if the email only moved back to the main one.
    func windowClosed(_ writer: DraftWriter) {
        guard let i = windows.firstIndex(where: { $0 === writer }) else { return }
        windows.remove(at: i)
        writer.close()
        // The keys go back to the list, as when the composer in the main window closes: Z is Undo there.
        if !writing { listFocus += 1 }
    }

    /// Puts away an email that was sent, closed or discarded.
    func finishWriting(_ writer: DraftWriter) {
        if windows.contains(where: { $0 === writer }) { return windowClosed(writer) }
        guard compose === writer else { return }
        // You may have gone on to something else while it sent.
        if writing { listFocus += 1 }
        compose = nil
    }

    /// Says so when a send fails after you've left the email; on screen, it says so itself.
    func sendFailed(_ writer: DraftWriter, model: AppModel) {
        guard !(writing && compose === writer), !windows.contains(where: { $0 === writer }) else { return }
        if compose !== writer { writer.close(quietly: true) }
        model.showProblem("Couldn't send your email: \(writer.error ?? "try again.")")
    }

    /// Opens a draft in Review, or the composer when that's the draft being written.
    func review(_ id: Int?) {
        selectedDraft = id
        if let id, id == compose?.draftId { resumeWriting() } else { leaveWriting() }
    }

    /// Opens the reply box under the thread at once, carrying on with a reply you'd started there,
    /// and fills in the recipients when the server answers.
    func reply(_ threadId: String, all: Bool, model: AppModel) {
        picked = []
        selectedThread = threadId
        // The reply may already be open in full: carry on there, not in a second copy.
        if let compose, compose.threadId == threadId, compose.forwardOf == nil { return resumeWriting() }
        if let writer = windows.first(where: { $0.threadId == threadId && $0.forwardOf == nil }) { return raise(writer) }
        leaveWriting()
        let writer: DraftWriter
        if let open = inlineReply {
            writer = open
        } else if let saved = model.savedReply(in: threadId) {
            // It keeps the recipients it was saved with.
            inlineReply = DraftWriter(ComposeContext(saved), model: model)
            inlineReplyAll = !saved.cc.isEmpty
            replyFocus += 1
            return
        } else {
            writer = DraftWriter(ComposeContext(threadId: threadId), model: model)
            inlineReply = writer
        }
        inlineReplyAll = all
        replyFocus += 1
        Task {
            do {
                let context = try await model.replyContext(for: threadId, all: all)
                guard inlineReply === writer, inlineReplyAll == all else { return }
                writer.address(to: context.to, cc: context.cc, subject: context.subject)
            } catch {
                model.showProblem(error.localizedDescription)
            }
        }
    }

    /// Opens the right pane on a forward of one email: the one named, the one picked in the list, or the newest.
    func forward(_ threadId: String, messageId: String? = nil, model: AppModel) {
        let picked = messageId ?? (threadId == selectedThread ? focusedMessage : nil)
        Task {
            do {
                compose = DraftWriter(try await model.forwardContext(for: threadId, messageId: picked), model: model)
            } catch {
                model.showProblem(error.localizedDescription)
            }
        }
    }

    /// Puts the reply box away. What's written in it stays as a draft.
    func closeReply() {
        inlineReply?.close()
        inlineReply = nil
    }

    /// Leaves the reply box for the list; the box stays open only if something's written in it.
    func leaveReply() {
        if let reply = inlineReply, reply.files.isEmpty, !reply.busy,
           reply.fields.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { closeReply() }
        listFocus += 1
    }

    func step(_ delta: Int, model: AppModel) {
        // From an email being written, the first step is back to the one you were on.
        if writing, selectedThread != nil {
            leaveWriting()
            steps += 1
            return
        }
        leaveWriting()
        let list = stops(visible(model), model: model)
        guard !list.isEmpty else { return }
        // Inside an open conversation the stop is "thread#message"; no message means its newest.
        let here = selectedThread.map { id in focusedMessage.map { "\(id)#\($0)" } ?? id }
        guard let id = selectedThread,
              let i = list.firstIndex(where: { $0 == here }) ?? list.firstIndex(where: { $0.hasPrefix(id + "#") }) else {
            go(to: list[0])
            return
        }
        go(to: list[min(max(i + delta, 0), list.count - 1)])
    }

    private func go(to stop: String) {
        let parts = stop.split(separator: "#", maxSplits: 1).map(String.init)
        selectedThread = parts[0]
        focusedMessage = parts.count > 1 ? parts[1] : nil
        steps += 1
    }

    /// The single-key shortcuts from the web app: E done, S star, H snooze, Return or R reply,
    /// A reply all, F forward, U unread, J and K to move (as the arrows do), C to write, Z to undo. On a folded stack, Return opens it,
    /// E, S and U act on all of it; Esc folds an open stack back up. X selects several, ⇧J and ⇧K
    /// extend the selection, and then E, S, H and U act on all of them until Esc lets go.
    func handleKey(_ characters: String, model: AppModel) -> KeyPress.Result {
        // While you're writing, no email shows as selected, so no key should act on one.
        if writing, characters != "j", characters != "k" {
            return characters.allSatisfy { $0.isLetter || $0.isNumber || $0 == "\r" } ? .handled : .ignored
        }
        switch characters {
        case "j":
            step(1, model: model)
            return .handled
        case "k":
            step(-1, model: model)
            return .handled
        case "x":
            togglePick(model: model)
            return .handled
        case "J":
            extendPick(1, model: model)
            return .handled
        case "K":
            extendPick(-1, model: model)
            return .handled
        case "c":
            write(model: model)
            return .handled
        case "z":
            // Undoes whatever the undo bar is offering, as long as it's showing.
            guard model.toast?.canUndo == true else { return .ignored }
            Task { await model.undoToast() }
            return .handled
        default:
            break
        }
        let chosen = pickedThreads(model)
        if !chosen.isEmpty {
            switch characters {
            case "\u{1B}": picked = []
            case "e": done(chosen, model: model)
            case "s": toggleStar(chosen, model: model)
            case "h": snoozing = chosen[0]
            case "u": toggleRead(chosen, model: model)
            // Replying and forwarding are for one email at a time. Letters stop here all the same: the
            // list would take them as the start of a sender's name, jump there and drop the selection.
            default: return characters.allSatisfy { $0.isLetter || $0.isNumber || $0 == "\r" } ? .handled : .ignored
            }
            return .handled
        }
        guard let id = selectedThread, let t = summary(id, model: model) else { return .ignored }
        let list = visible(model)
        let conversation = MailStacks.oneSender(t)
        if characters == "\r", foldedStack(at: id, in: list) != nil || (conversation && !openStacks.contains(id)) {
            openStacks.insert(id)
            return .handled
        }
        if characters == "\u{1B}", conversation, openStacks.contains(id) {
            openStacks.remove(id)
            focusedMessage = nil
            return .handled
        }
        if characters == "\u{1B}", let stack = openStack(holding: id, in: list) {
            openStacks.remove(stack[0].id)
            selectedThread = stack[0].id
            return .handled
        }
        let all = targets(t, model: model)
        switch characters {
        case "e": done(all, model: model)
        case "s": toggleStar(all, model: model)
        case "h": snoozing = t
        case "\r", "r": reply(t.id, all: false, model: model)
        case "a": reply(t.id, all: true, model: model)
        case "f": forward(t.id, model: model)
        case "u": toggleRead(all, model: model)
        default: return .ignored
        }
        return .handled
    }
}
