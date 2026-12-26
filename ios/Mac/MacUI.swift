import Observation
import SwiftUI

/// What the Mac window shows: the chosen sidebar row, the selected thread or draft, and the
/// sheets that are open. The mail itself lives in AppModel, shared with the phone.
@Observable
final class MacUI {
    /// One for each account, so an email you're writing in one is still there when you switch back.
    private static var all: [Int: MacUI] = [:]

    static func of(_ account: Int) -> MacUI {
        if let known = all[account] { return known }
        let ui = MacUI()
        if AppModel.opensToToday(account) { ui.sidebar = AppModel.todayPlace }
        all[account] = ui
        return ui
    }

    /// Once signed out: puts away whatever was being written.
    static func forgetAll() {
        for ui in all.values { ui.compose = nil }
        all = all.filter { $0.key == Accounts.first }
    }

    var sidebar: String = ["review", "calendar"].first { $0 == debugStartScreen() } ?? (["packages", "delivered"].contains(debugStartScreen()) ? AppModel.packagesPlace : debugTravelScreens.contains(debugStartScreen() ?? "") ? AppModel.travelPlace : debugCleanupScreens.contains(debugStartScreen() ?? "") ? AppModel.cleanupPlace : "inbox")
    /// Whether the window is on a list of mail, rather than on Today, Review, the calendar, Packages, Travel or Clean Up.
    var showsMail: Bool { !["review", "calendar", AppModel.todayPlace, AppModel.packagesPlace, AppModel.travelPlace, AppModel.cleanupPlace].contains(sidebar) }
    /// Whether the keys act on the email that's open: in a list of mail, or beside Today.
    var takesMailKeys: Bool { showsMail || sidebar == AppModel.todayPlace }
    /// The package or booking chosen. See MacPackages.swift.
    var selectedItem: String?
    /// The sender chosen in Clean Up, and the email of theirs that's open. See MacCleanup.swift.
    var selectedSender: String?
    var senderEmail: ThreadSummary?
    let cleanupDesk = CleanupDesk()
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
    /// The reply box opened by itself, on Today, so it leaves the keyboard where it is until you ask for it.
    private(set) var replyWaits = false
    var listFocus = 0
    /// Bumped by / and ⌘F to put the cursor in the search field, which opens for it.
    var searchFocus = 0 { didSet { searchOpen = true } }
    /// Whether the search field is where the list's title was.
    private(set) var searchOpen = false
    /// Bumped to scroll to the draft under the email that's open.
    var draftFocus = 0
    /// Bumped by each move with J, K or the arrows, so the list scrolls to where it landed.
    var steps = 0
    var selectedDraft: Int?
    /// The email being written in the right pane. Clicking another email only covers it: it stays here,
    /// with a row above the list to come back to, until you send, close or discard it.
    var compose: DraftWriter? {
        didSet {
            guard oldValue !== compose else { return }
            oldValue?.close()
            writing = compose != nil
            docked = false
            if writing { picked = [] }
        }
    }
    /// Whether the right pane shows `compose`, rather than the email, draft or week you're on.
    private(set) var writing = false
    /// Whether `compose` is popped out: a card in the window's corner, over whatever else you're on.
    private(set) var docked = false { didSet { if !docked { dockFocused = false } } }
    /// Whether you're typing in that card. ⌘Return is its Send only then, and otherwise that of the
    /// reply or draft behind it.
    var dockFocused = false
    /// How much of the window's height the card covers, so what's behind it can keep clear.
    var dockHeight: CGFloat = 0
    /// Bumped to put the cursor back in the card.
    private(set) var dockFocus = 0
    /// Whether the draft open in Review has changes that aren't saved yet.
    var draftEdited = false
    /// Relaunching would lose this text, in whichever account it is, so Relaunch to update waits for it.
    static var anyUnsentText: Bool { all.values.contains(where: \.isWriting) }
    var hasUnsentText: Bool { Self.anyUnsentText }
    private var isWriting: Bool { writing || docked || compose?.unsaved == true || compose?.sending == true || draftEdited || !(inlineReply?.fields.body ?? "").isEmpty || inlineReply?.busy == true }
    var relaunchHelp: String {
        hasUnsentText ? "Finish or discard what you're writing first" : "Install the downloaded update and reopen Tern"
    }
    var snoozing: ThreadSummary?
    /// The email whose category is being chosen, in a sheet like Snooze's.
    var filing: ThreadSummary?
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
    /// What's in the search field.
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
    static let sorterLabels = SortCategory.allCases.filter { $0 != .other }.map(\.name)

    private(set) var sortedLabels: [MailLabel] = []

    func labelName(_ id: String) -> String? {
        labelNames[id]
    }

    func title(model: AppModel) -> String {
        if searching { return "Searching…" }
        if sidebar == "review" { return "Review" }
        if sidebar == "calendar" { return "Calendar" }
        if sidebar == AppModel.todayPlace { return "Today" }
        if sidebar == AppModel.packagesPlace { return "Packages" }
        if sidebar == AppModel.travelPlace { return "Travel" }
        if sidebar == AppModel.cleanupPlace { return "Clean Up" }
        if searchResults != nil { return "Search" }
        if let box = Self.mailboxes.first(where: { $0.id == sidebar }) { return box.name }
        return userLabels.first { "label:\($0.id)" == sidebar }?.name ?? "Mail"
    }

    /// The threads in the middle column right now.
    func visible(_ model: AppModel) -> [ThreadSummary] {
        searchResults ?? (sidebar == AppModel.todayPlace ? todayStops(model) : model.threads)
    }

    func summary(_ id: String, model: AppModel) -> ThreadSummary? {
        if let items = followed(model) {
            for item in items { if let thread = item.emails.first(where: { $0.id == id }) { return thread } }
            return nil
        }
        // Also one just answered, while it's still open.
        if sidebar == AppModel.todayPlace { return model.needsReply.first { $0.id == id } }
        return visible(model).first { $0.id == id }
    }

    /// The thread open on the right, for the toolbar.
    func openSummary(model: AppModel) -> ThreadSummary? {
        selectedThread.flatMap { summary($0, model: model) }
    }

    func choose(_ id: String, model: AppModel) {
        // Another list of mail can show beside what you're writing. Review and the calendar need the pane.
        if id == "review" || id == "calendar" { leaveWriting() }
        guard id != sidebar || searchResults != nil || searching || searchOpen else { return }
        sidebar = id
        searchOpen = false
        query = ""
        endSearch()
        selectedThread = nil
        selectedDraft = nil
        selectedSender = nil
        senderEmail = nil
        // Runs up to the first request at once, so the title, list and email change together.
        Task.immediate {
            if id == "review" {
                await model.refreshAll(quietly: true)
            } else if [AppModel.packagesPlace, AppModel.travelPlace, AppModel.cleanupPlace, AppModel.todayPlace].contains(id) {
                // The tabs above the list are the inbox's.
                await model.select(mailbox: "inbox")
            } else if showsMail {
                await model.select(mailbox: id)
            }
        }
        if showsMail { selectedThread = model.threads.first?.id }
        if id == AppModel.packagesPlace, let first = model.packages.first { show(first) }
        if id == AppModel.travelPlace, let next = model.nextBooking { show(next) }
    }

    /// Starts an event in the calendar, from wherever you are.
    func newEvent(model: AppModel) {
        choose("calendar", model: model)
        Task { await model.planEvent() }
    }

    /// Searches all mail for what's in the search field and shows the matches in the list.
    func runSearch(model: AppModel) {
        // Nothing to look for yet after choosing "from:", which still needs a name.
        guard !MailQuery.needsMore(query) else { return }
        let q = MailQuery.ready(query)
        guard !q.isEmpty else { return }
        searchOpen = true
        model.remember(search: q)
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
                // On to the matches, which J, K and the arrows go through.
                if !found.isEmpty { listFocus += 1 }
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

    /// Closes the search field, and leaves the search.
    func closeSearch() {
        searchOpen = false
        query = ""
        endSearch()
        listFocus += 1
    }

    /// ⌘B, and Toggle sidebar in ⌘K.
    func toggleSidebar() {
        withAnimation(Motion.move) { columns = columns == .all ? .doubleColumn : .all }
    }

    // ---------- acting on mail ----------

    /// Changes a thread, and if it's about to leave the list, selects the next one first.
    func act(_ action: ThreadAction, on t: ThreadSummary, model: AppModel) {
        let list = visible(model)
        // Today moves on by itself once the email has left the day.
        if searchResults != nil || followed(model) != nil || sidebar == AppModel.todayPlace {
            picked = []
        } else if !model.stays(AppModel.predicted(t, action), after: action, in: model.listMailbox) {
            picked.remove(t.id)
            if selectedThread == t.id, let i = list.firstIndex(where: { $0.id == t.id }) {
                let rest = list.filter { $0.id != t.id }
                selectedThread = rest.isEmpty ? nil : rest[min(i, rest.count - 1)].id
            }
        }
        // At once, so the row leaves in the same frame the selection moves on.
        Task.immediate { await model.perform(action, on: t) }
    }

    /// Starts a new message in the right pane.
    func write(model: AppModel) {
        compose = DraftWriter(ComposeContext(), model: model)
    }

    /// Shows the email being written in the right pane, from its row above the list or from the corner.
    func resumeWriting() {
        compose?.completing = false
        writing = compose != nil
        docked = false
    }

    /// Pops the email being written out into the corner, so you can read others beside it.
    func dock() {
        guard let compose, !docked else { return }
        compose.completing = false
        writing = false
        docked = true
    }

    /// Shows what's behind the email being written, which waits above the list, unless it's still empty.
    func leaveWriting() {
        guard writing else { return }
        writing = false
        if compose?.worthKeeping == false { compose = nil }
    }

    /// Puts away an email that was sent, closed or discarded.
    func finishWriting(_ writer: DraftWriter) {
        guard compose === writer else { return }
        // You may have gone on to something else while it sent.
        if writing || dockFocused { listFocus += 1 }
        compose = nil
    }

    /// Says so when a send fails after you've left the email; on screen, it says so itself.
    func sendFailed(_ writer: DraftWriter, model: AppModel) {
        guard !((writing || docked) && compose === writer) else { return }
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
    func reply(_ threadId: String, all: Bool, quietly: Bool = false, model: AppModel) {
        picked = []
        selectedThread = threadId
        replyWaits = quietly
        // The reply may already be open in full: carry on there, not in a second copy.
        if let compose, compose.threadId == threadId, compose.forwardOf == nil {
            if docked { dockFocus += 1 } else { resumeWriting() }
            return
        }
        leaveWriting()
        let writer: DraftWriter
        if let open = inlineReply {
            writer = open
        } else if let saved = model.savedReply(in: threadId) {
            // It keeps the recipients it was saved with.
            inlineReply = DraftWriter(saved, model: model)
            inlineReplyAll = !saved.cc.isEmpty
            if !quietly { replyFocus += 1 }
            return
        } else {
            writer = DraftWriter(ComposeContext(threadId: threadId), model: model)
            inlineReply = writer
        }
        inlineReplyAll = all
        if !quietly { replyFocus += 1 }
        Task {
            do {
                let context = try await model.replyContext(for: threadId, all: all)
                guard inlineReply === writer, inlineReplyAll == all else { return }
                writer.address(to: context.to, cc: context.cc, subject: context.subject)
            } catch {
                // You didn't ask for one that opened by itself.
                if !replyWaits { model.showProblem(error.localizedDescription) }
            }
        }
    }

    /// Opens the reply and has Tern write it. One that already waits here opens instead, and one you'd
    /// started is left as it is.
    func writeReply(_ threadId: String, model: AppModel) {
        func isHere(_ writer: DraftWriter?) -> Bool { writer?.threadId == threadId && writer?.forwardOf == nil }
        if !isHere(inlineReply), !isHere(compose), model.savedReply(in: threadId) == nil, let waiting = model.waitingReply(in: threadId) {
            picked = []
            selectedThread = threadId
            compose = DraftWriter(ComposeContext(waiting), model: model)
            return
        }
        reply(threadId, all: isHere(inlineReply) && inlineReplyAll, model: model)
        if let writer = isHere(compose) ? compose : inlineReply, writer.fields.body.isEmpty { writer.writeForYou() }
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

    /// Puts the cursor in the reply box that's open.
    func focusReply() {
        replyWaits = false
        replyFocus += 1
    }

    /// Opens a reply just taken back under its email again.
    func carryOn(_ context: ComposeContext, in threadId: String, model: AppModel) {
        leaveWriting()
        selectedThread = threadId
        closeReply()
        inlineReply = DraftWriter(context, model: model)
        inlineReplyAll = !context.cc.isEmpty
        focusReply()
    }

    /// Leaves the reply box for the list; the box stays open only if something's written in it, or on Today.
    func leaveReply() {
        if sidebar == AppModel.todayPlace {
            replyWaits = true
            listFocus += 1
            return
        }
        if let reply = inlineReply, reply.files.isEmpty, !reply.busy,
           reply.fields.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { closeReply() }
        listFocus += 1
    }

    func step(_ delta: Int, model: AppModel) {
        guard !paletteOpen else { return }
        if sidebar == AppModel.cleanupPlace { return stepSender(delta, model: model) }
        // From an email being written, the first step is back to the one you were on.
        if writing, selectedThread != nil {
            leaveWriting()
            steps += 1
            return
        }
        leaveWriting()
        if let items = followed(model) { return stepItem(delta, in: items) }
        let list = sidebar == AppModel.todayPlace ? visible(model).map(\.id) : stops(visible(model), model: model)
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

    /// The single-key shortcuts from the web app: E done, S star, H snooze, L category, Return or R reply,
    /// A reply all, D a reply written for you, F forward, U unread, J and K to move (as the arrows do). C to write and Z to undo work in the whole
    /// window, so they're in MacPaneKeys. On a folded stack, Return opens it,
    /// E, S and U act on all of it; Esc folds an open stack back up. X selects several, ⇧J and ⇧K
    /// extend the selection, and then E, S, H, L and U act on all of them until Esc lets go.
    func handleKey(_ characters: String, model: AppModel) -> KeyPress.Result {
        // Until ⌘K has the keyboard, nothing typed may act on mail.
        guard !paletteOpen else { return .handled }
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
        case _ where sidebar == AppModel.todayPlace:
            return todayKey(characters, model: model)
        case "x":
            togglePick(model: model)
            return .handled
        case "J":
            extendPick(1, model: model)
            return .handled
        case "K":
            extendPick(-1, model: model)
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
            case "l": filing = chosen[0]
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
        if characters == "\u{1B}", searchOpen {
            closeSearch()
            return .handled
        }
        let all = targets(t, model: model)
        switch characters {
        case "e": done(all, model: model)
        case "s": toggleStar(all, model: model)
        case "h": snoozing = t
        case "l": filing = t
        case "\r", "r": reply(t.id, all: false, model: model)
        case "a": reply(t.id, all: true, model: model)
        case "d": writeReply(t.id, model: model)
        case "f": forward(t.id, model: model)
        case "u": toggleRead(all, model: model)
        default: return .ignored
        }
        return .handled
    }
}
