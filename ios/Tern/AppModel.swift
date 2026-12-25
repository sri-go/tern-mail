import Foundation
import Observation
import SwiftUI

/// Which version of what's on screen an app has, and the lists that came with it.
nonisolated struct HomeVersion: Codable {
    var version: String
    var lists: Set<String>
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let text: String
    /// The changes Undo reverses: one per thread, several when a whole stack changed at once.
    var actionIds: [Int]
    /// Shown before the server has confirmed the change, so Undo is offered while the ids are
    /// still on their way.
    var pending = false
    /// Undo was asked for while pending; it runs as soon as the ids arrive.
    var undoAsked = false
    /// The rows as they were, and the list they were in, so Undo can put them back at once.
    var rows: [ChangedRow] = []
    var listMailbox = ""
    /// The message this bar is about, while the server holds it. Undo stops the send and opens it again.
    var heldDraft: Int?
    /// Changes in this bar that wait for a connection, and the email it's about if that does.
    var waiting: [UUID] = []
    var unsent: UUID?
    /// It says something went wrong, so it stays up longer and feels different on the phone.
    var problem = false

    var canUndo: Bool { pending || !actionIds.isEmpty || heldDraft != nil || !waiting.isEmpty || unsent != nil }
}

/// A thread as it was before a change, and its place in the list if it was showing.
struct ChangedRow: Equatable {
    let thread: ThreadSummary
    let index: Int?
}

/// One account's mail, and everything you do with it. See Accounts for switching between several.
@Observable
final class AppModel {
    static let defaultServer = "https://tern-mail.sri-gowda.workers.dev"

    let accountId: Int
    @ObservationIgnored private unowned let accounts: Accounts
    /// The rest of this account on this device.
    @ObservationIgnored let store: OfflineStore

    var serverURL: String {
        get { accounts.serverURL }
        set { accounts.serverURL = newValue }
    }

    var account: AccountStatus? { didSet { homeVersion = nil } }
    var sections: [MailSection] = [] { didSet { homeVersion = nil } }
    var mailbox = "inbox"
    /// The split inbox's tabs, with "other" last. Empty when the person has no splits.
    var splits: [SplitTab] = [] { didSet { homeVersion = nil } }
    /// The chosen tab's id; falls back to the first tab when it's gone.
    var split = ""
    var threads: [ThreadSummary] = []
    /// Each split's and mailbox's list as the server last had it, so switching shows mail at once while
    /// the fresh list loads. What's on screen is this with your latest changes on top; see `shown`.
    @ObservationIgnored var lists: [String: [ThreadSummary]] = [:] {
        didSet {
            homeVersion = nil
            gatherNeedsReply()
        }
    }
    /// The inbox's mail that waits for an answer from you, newest first, whichever tab it's in. See Today.swift.
    var needsReply: [ThreadSummary] = []
    /// What you've answered here, by thread, until the server knows it no longer waits.
    var answered: [String: AnsweredMail] = [:]
    /// Today is on screen, and shows your sends in its own list.
    @ObservationIgnored var showsToday = false
    /// Which version of everything above and below this app has, so the server can say that nothing changed
    /// instead of sending it all again. Whatever changes any of it here clears this, so it's never wrong.
    @ObservationIgnored var homeVersion: HomeVersion?
    /// The same for the mail that's copied to this device.
    @ObservationIgnored var recentVersion: String?
    /// Threads' full contents, so opening one shows it at once; each open still asks whether it changed.
    @ObservationIgnored private var details: [String: ThreadDetail] = [:]
    /// When each held thread was last stored or read, so the cache drops the least recent first.
    @ObservationIgnored private var detailUse: [String: Int] = [:]
    @ObservationIgnored private var detailClock = 0
    @ObservationIgnored private var detailSize = 0
    /// In bytes of text. A few newsletters weigh as much as a hundred short emails, and the rest is on disk.
    private static let detailLimit = 8 << 20
    private var refreshing = false
    /// The list being opened for the first time, while the server fetches it.
    private var opening: String?
    /// Whether an empty list is only empty because its mail is on the way.
    var loading: Bool { refreshing || opening != nil }
    var drafts: [Draft] = [] { didSet { homeVersion = nil } }
    /// Messages the server is holding, for Undo Send or until their Send Later time.
    var scheduled: [Draft] = [] { didSet { homeVersion = nil } }
    /// A message just taken back, for the window to open in the composer.
    var reopened: ComposeContext?
    var undoSend: UndoSendSetting?
    /// The people in your mail, those you write to most first, for completing addresses.
    var contacts: [Contact] = []
    @ObservationIgnored private var contactsLoaded = Date.distantPast
    /// What you last searched for on this device, newest first.
    var recentSearches: [String] = []
    /// What goes below the mail you send. Nil until it loads.
    var signature: RichText? { didSet { homeVersion = nil } }
    /// Every label by name.
    var labels: [MailLabel] = [] {
        // The sorter's own are indexed once here, and only when one changes, so rows aren't redrawn for nothing.
        didSet {
            homeVersion = nil
            let byName = Dictionary(uniqueKeysWithValues: SortCategory.allCases.filter { $0 != .other }.map { ($0.name, $0) })
            let found = Dictionary(labels.compactMap { label in byName[label.name].map { (label.id, $0) } }, uniquingKeysWith: { first, _ in first })
            if found != categories {
                categories = found
                gatherNeedsReply()
            }
        }
    }
    /// The sorter's categories by the id of their label. One whose label hasn't been made yet isn't here.
    private(set) var categories: [String: SortCategory] = [:]
    var agentActions: [ActionRecord] = [] { didSet { homeVersion = nil } }
    /// What's on its way to you, soonest first, then what just came.
    var packages: [Package] = [] { didSet { homeVersion = nil } }
    var bookings: [Booking] = [] { didSet { homeVersion = nil } }
    /// How many senders there are to clean up after. Nil from a server that can't tell. See Cleanup.swift.
    var cleanupCount: Int? {
        didSet {
            homeVersion = nil
            if let cleanupCount, cleanupCount < cleanupClosed { cleanupClosed = cleanupCount }
        }
    }
    /// How many there were when the line above the inbox was closed. It comes back when there are more.
    var cleanupClosed = 0 { didSet { UserDefaults.standard.set(cleanupClosed, forKey: "cleanupClosed:\(accountId)") } }
    /// Who they are, once Clean Up has been opened.
    var cleanup: Cleanup?
    /// Why they couldn't be loaded.
    var cleanupProblem: String?
    /// What each decision made here changed, for its Undo.
    @ObservationIgnored var cleanupUndo: [String: [Int]] = [:]
    let calendar: CalendarStore
    var toast: Toast?
    /// The pointer or a finger is on the bar, so it waits: Undo mustn't slip away from under them.
    @ObservationIgnored var holdingToast = false
    @ObservationIgnored private var lastError: String?
    /// Why the list on screen couldn't be loaded, until a load works.
    private(set) var loadProblem: String?
    /// The mail on screen is from before the connection was lost, so it's loaded again once there is one.
    @ObservationIgnored private var stale = false

    /// What you've done that the server doesn't know yet. See Offline.swift for this and the rest here.
    var waiting = Waiting() {
        didSet {
            guard waiting != oldValue else { return }
            store.save(waiting)
            gatherNeedsReply()
        }
    }
    /// The waiting emails that are open in a composer, which saves them itself.
    var writing: Set<UUID> = []
    @ObservationIgnored var sendingWaiting = false
    /// The waiting email that's on its way to the server right now.
    @ObservationIgnored var delivering: UUID?
    @ObservationIgnored var saving: Task<Void, Never>?
    @ObservationIgnored var keepingMail = false
    /// Whether there may be mail to copy to this device, and when it was last looked for.
    @ObservationIgnored var recentMailDue = true
    @ObservationIgnored var recentMailAt = Date.distantPast

    init(_ accountId: Int, in accounts: Accounts) {
        self.accountId = accountId
        self.accounts = accounts
        store = OfflineStore.of(accountId)
        calendar = CalendarStore(account: accountId)
        cleanupClosed = UserDefaults.standard.integer(forKey: "cleanupClosed:\(accountId)")
        restore()
    }

    var signedIn: Bool { accounts.token != nil }
    var api: API { API(base: serverURL, token: accounts.token, account: accountId) }
    /// Its address, also before its mail has loaded.
    var email: String? { account?.email ?? accounts.email(of: accountId) }
    /// The address mail goes out from, where that needs saying.
    var sendsFrom: String? { accounts.several ? email : nil }
    /// Drafts agents wrote, waiting for you to send or discard them.
    var agentDrafts: [Draft] { drafts.filter { !$0.isMine } }
    /// Emails you started and haven't sent.
    var yourDrafts: [Draft] { drafts.filter(\.isMine) }
    var pendingCount: Int { agentDrafts.count }
    var nothingToReview: Bool { waitingEmails.isEmpty && drafts.isEmpty && scheduled.isEmpty && agentActions.isEmpty }

    /// Whether the iPhone offers Review at all; the Mac always does. Not for a message that's only held
    /// for Undo: it would come and go with every email you send.
    var offersReview: Bool {
        !waitingEmails.isEmpty || !agentActions.isEmpty || !drafts.isEmpty || scheduled.contains { !$0.heldForUndo }
    }

    /// The name of the list on screen: the chosen tab inside the inbox, else the mailbox.
    var mailboxTitle: String {
        if splitsOn, let tab = splits.first(where: { $0.id == activeSplit }) { return tab.name }
        // The server's sections leave Sent out.
        if mailbox == "sent" { return "Sent" }
        return sections.first { $0.id == mailbox }?.name ?? "Inbox"
    }

    /// Whether the inbox shows as tabs right now.
    var splitsOn: Bool { mailbox == "inbox" && !splits.isEmpty }
    var activeSplit: String { splits.contains { $0.id == split } ? split : splits.first?.id ?? "other" }
    /// The tabs worth showing: Inbox, and the splits with mail in them. One that empties while you're
    /// on it stays until you leave, so the list doesn't change under you. Editing uses `splits`, as
    /// saving replaces them all.
    var visibleSplits: [SplitTab] {
        splits.filter { $0.isOther || $0.count > 0 || (splitsOn && $0.id == activeSplit) }
    }
    /// What the list asks the server for: the chosen tab inside the inbox, else the mailbox itself.
    var listMailbox: String { splitsOn ? "split:\(activeSplit)" : mailbox }

    /// The name of one of the sorter's labels, for the chips on each row.
    func labelName(_ id: String) -> String? {
        categories[id]?.name
    }

    // ---------- signing in and out ----------

    func signIn(code: String, verifier: String) async throws { try await accounts.signIn(code: code, verifier: verifier) }

    /// Forgets the mail, once you've signed out or the account has left Tern. Not what waits to be sent.
    func clear() {
        saving?.cancel()
        recentMailDue = true
        recentMailAt = .distantPast
        stale = false
        account = nil
        threads = []
        lists = [:]
        seenChange = nil
        recentVersion = nil
        inFlight = [:]
        details = [:]
        detailUse = [:]
        detailSize = 0
        sections = []
        splits = []
        drafts = []
        scheduled = []
        reopened = nil
        agentActions = []
        packages = []
        bookings = []
        answered = [:]
        cleanupCount = nil
        cleanup = nil
        cleanupProblem = nil
        cleanupUndo = [:]
        labels = []
        contacts = []
        contactsLoaded = .distantPast
        recentSearches = []
        signature = nil
        calendar.clear()
        Self.setOpensToToday(false, accountId)
    }

    func clearSession() { accounts.clearSession() }

    /// Runs a request, and drops the session if the server no longer knows it.
    @discardableResult
    func guarded<T>(_ work: () async throws -> T) async -> T? {
        do {
            return try await work()
        } catch let error as APIError where error.status == 401 {
            clearSession()
            return nil
        } catch let error as APIError where error.status == 410 && accountId != Accounts.first {
            // Another device removed it.
            accounts.forget(accountId)
            return nil
        } catch {
            if !Task.isCancelled { lastError = error.localizedDescription }
            return nil
        }
    }

    /// Notes whether the list loaded, so an empty one can tell "no mail" from "couldn't ask".
    private func noteLoad(ok: Bool) {
        let problem = ok || Task.isCancelled ? nil : lastError
        if loadProblem != problem { loadProblem = problem }
    }

    // ---------- loading ----------

    /// Brings everything on screen up to date, in one request that is answered with next to nothing when
    /// nothing changed. `quietly` skips the loading indicator, for background refreshes.
    func refreshAll(quietly: Bool = false) async {
        if !quietly { refreshing = true }
        defer { if !quietly { refreshing = false } }
        let box = listMailbox
        let loaded = await loadHome()
        if listMailbox == box { noteLoad(ok: loaded || lists[box] != nil) }
        if !Task.isCancelled { stale = !loaded }
        guard loaded else { return }
        // Not part of the refresh, which a pull on the list waits for.
        Task { await keepRecentMail() }
    }

    /// Counts the requests for it, so an answer that was overtaken by a later one is dropped.
    @ObservationIgnored private var homeAsked = 0
    @ObservationIgnored private var homeShown = 0

    private func loadHome() async -> Bool {
        let api = self.api, box = mailbox, held = homeVersion?.version
        homeAsked += 1
        let turn = homeAsked, asked = Date.now
        guard let answer = await guarded({ try await api.home(mailbox: box, unless: held) }), signedIn else { return false }
        guard turn > homeShown else { return true }
        if let new = answer {
            homeShown = turn
            accounts.take(new.value.changes.accounts, asked: asked)
            show(new.value, version: new.version)
            return true
        }
        // Nothing changed there. If something did here while it was asked, it has to be sent after all.
        if homeVersion?.version != held { return await loadHome() }
        homeShown = turn
        let list = listMailbox
        if let rows = lists[list] { setThreads(shown(rows, in: list), animation: Motion.move) }
        return true
    }

    private func show(_ home: Home, version: String?) {
        if account != home.account { account = home.account }
        take(splits: home.splits)
        if sections != home.sections { sections = home.sections }
        // Without those of splits that are gone.
        lists = lists.filter { !$0.key.hasPrefix("split:") }.merging(home.lists) { _, new in new }
        let box = listMailbox
        // The first list just appears; after that, new mail slides in.
        if let list = home.lists[box] { setThreads(shown(list, in: box), animation: threads.isEmpty ? nil : Motion.move) }
        accept(drafts: home.drafts)
        if scheduled != home.scheduled { withAnimation(Motion.move) { scheduled = home.scheduled } }
        if agentActions != home.agentActions { withAnimation(agentActions.isEmpty ? nil : Motion.move) { agentActions = home.agentActions } }
        let packages = home.packages ?? []
        if self.packages != packages { withAnimation(self.packages.isEmpty ? nil : Motion.move) { self.packages = packages } }
        let bookings = home.bookings ?? []
        if self.bookings != bookings { withAnimation(self.bookings.isEmpty ? nil : Motion.move) { self.bookings = bookings } }
        if cleanupCount != home.cleanup { withAnimation(cleanupCount == nil ? nil : Motion.move) { cleanupCount = home.cleanup } }
        if labels != home.labels { labels = home.labels }
        if signature != home.signature { signature = home.signature }
        seenChange = home.changes
        // What waits to be sent hides drafts the server still has, so then this isn't quite its version.
        homeVersion = waiting.isEmpty ? version.map { HomeVersion(version: $0, lists: Set(home.lists.keys)) } : nil
        recentMailDue = true
        saveSoon()
    }

    /// Changes something the server's version of everything doesn't cover, so that version still holds.
    func apart(_ change: () -> Void) {
        let version = homeVersion
        change()
        homeVersion = version
    }

    // ---------- staying current ----------

    @ObservationIgnored private var seenChange: Changes?

    /// While the app is open: every 15 seconds, asks whether mail changed on the server (new
    /// mail, which Gmail push delivers within seconds, or another device acting) and reloads
    /// quietly when it did. Rarely while nobody can see it; coming back to it asks at once.
    func followChanges() async {
        while !Task.isCancelled {
            await reloadIfChanged()
            await accounts.sendWaiting()
            await keepRecentMail()
            let wait = Self.inView ? 15.0 : 120.0
            // The leeway lets the system do it along with other work, rather than wake up for it alone.
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(wait / 5))
        }
    }

    /// Whether any window of the app can be seen. A phone stops the app by itself.
    static var inView: Bool {
        #if os(macOS)
        NSApplication.shared.occlusionState.contains(.visible)
        #else
        true
        #endif
    }

    /// One check, also run when the app comes back to the front.
    func reloadIfChanged() async {
        let asked = Date.now
        guard signedIn, let changed = try? await api.changes(), signedIn else { return }
        // The first time there's nothing to compare with, and mail may have come since the lists loaded.
        let news = seenChange.map { changed.syncedAt > $0.syncedAt || changed.actedAt > $0.actedAt } ?? (homeShown > 0)
        seenChange = changed
        accounts.take(changed.accounts, asked: asked)
        if var now = account, now.lastSyncAt != changed.lastSyncAt || now.lastSyncError != changed.lastSyncError {
            now.lastSyncAt = changed.lastSyncAt
            now.lastSyncError = changed.lastSyncError
            apart { account = now }
        }
        // The server answers again after a load that failed, so try that load again too.
        guard news || stale || loadProblem != nil else { return }
        await refreshAll(quietly: true)
    }

    /// After a change made here, which this app has already shown: brings the counts up to date and marks
    /// it seen, so the next check doesn't reload everything for it. New mail is tracked apart and still reloads.
    func absorbOwnChange() async {
        let api = self.api, asked = Date.now
        guard let now = await guarded({ try await api.counts() }), signedIn else { return }
        if sections != now.sections { sections = now.sections }
        take(splits: now.splits)
        accounts.take(now.changes.accounts, asked: asked)
        if seenChange == nil { seenChange = now.changes } else { seenChange?.actedAt = now.changes.actedAt }
    }

    /// `animated` moves rows that changed; off when the list is a different tab's altogether.
    func reloadThreads(animated: Bool = true) async {
        let box = listMailbox
        var list = await guarded { try await api.threads(mailbox: box) }
        if let list {
            // One that comes with everything else is newer than the rest now.
            if homeVersion?.lists.contains(box) ?? true { lists[box] = list } else { apart { lists[box] = list } }
            saveSoon()
        } else if !Task.isCancelled {
            stale = true
            // A mailbox that wasn't opened before: what the saved mail has of it.
            if Connection.shared.offline, lists[box] == nil, !box.hasPrefix("split:") { list = await store.rows(in: box) }
        }
        guard listMailbox == box else { return }
        noteLoad(ok: list != nil || lists[box] != nil)
        if let list { setThreads(shown(list, in: box), animation: animated ? Motion.move : nil) }
    }

    /// Opens one of the inbox's tabs, from another mailbox too.
    func select(split id: String, skimming: Bool = false) async {
        guard id != activeSplit || !splitsOn else { return }
        await open(skimming: skimming) {
            split = id
            mailbox = "inbox"
        }
    }

    /// Moves to another list, showing it as last seen while the fresh one loads. The whole list
    /// swaps in one step: rows sliding from one list's mail into another's reads as noise.
    private func open(skimming: Bool, _ move: () -> Void) async {
        move()
        let box = listMailbox
        // One that was empty may have mail by now, so it says it's loading rather than that there's none.
        let cached = lists[box].flatMap { $0.isEmpty && !Connection.shared.offline ? nil : $0 }
        opening = cached == nil ? box : nil
        noteLoad(ok: true)
        setThreads(shown(cached ?? [], in: box), animation: nil)
        if skimming {
            try? await Task.sleep(for: .milliseconds(200))
            guard listMailbox == box else { return }
        }
        // The list may be one that this app has the latest version of, and then there's nothing to send.
        if cached != nil, homeVersion?.lists.contains(box) == true { await refreshAll(quietly: true) } else { await reloadThreads(animated: cached != nil) }
        if opening == box { opening = nil }
    }

    /// Saves the splits and reloads the inbox. Returns the server's complaint if it refused them.
    func saveSplits(_ drafts: [SplitDraft]) async -> String? {
        do {
            let tabs = try await api.saveSplits(drafts)
            splits = tabs
            await refreshAll(quietly: true)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Splits are being put in another order, which the server doesn't have yet.
    @ObservationIgnored private var orderingSplits = false

    /// The server's splits, unless they're from before a move that's still on its way there.
    private func take(splits new: [SplitTab]) {
        if !orderingSplits, splits != new { splits = new }
    }

    /// Moves a split to where another one is shown, counting the visible ones after Inbox from 0. It
    /// moves at once, and back if the server can't be told.
    func moveSplit(_ id: String, to place: Int) {
        let shown = visibleSplits.filter { !$0.isOther }
        guard shown.indices.contains(place), shown[place].id != id,
              let from = splits.firstIndex(where: { $0.id == id }), let to = splits.firstIndex(where: { $0.id == shown[place].id }) else { return }
        // The one it's dropped on makes way towards where it came from, past any hidden ones between.
        let before = splits
        var moved = splits
        moved.insert(moved.remove(at: from), at: to)
        withAnimation(Motion.move) { splits = moved }
        // The save on its way sends this one after it.
        guard !orderingSplits else { return }
        orderingSplits = true
        Task { await saveSplitOrder(before: before) }
    }

    private func saveSplitOrder(before: [SplitTab]) async {
        var saved = before
        var sent: [String] = []
        while signedIn, sent != splits.map(\.id) {
            sent = splits.map(\.id)
            do {
                saved = try await api.orderSplits(sent.filter { $0 != "other" })
            } catch {
                orderingSplits = false
                guard signedIn else { return }
                withAnimation(Motion.move) { splits = saved }
                return showProblem("Couldn't move the split. \(error.localizedDescription)")
            }
        }
        orderingSplits = false
        guard signedIn else { return }
        // A thread that matches two splits may be in the other one now.
        splits = saved
        await refreshAll(quietly: true)
    }

    /// Fetch new mail first, then reload.
    func syncAndReload() async {
        _ = await guarded { try await api.sync() }
        await refreshAll()
    }

    func select(mailbox id: String, skimming: Bool = false) async {
        guard id != mailbox else { return }
        await open(skimming: skimming) {
            // Back to the inbox: not to a split that has emptied since.
            if id == "inbox", splits.first(where: { $0.id == split })?.count == 0 { split = "" }
            mailbox = id
        }
    }

    /// Results from the server's own copy of the mail, for showing while the person types. Nil if
    /// it failed or the person typed on; the full search that follows reports any real error.
    func quickSearch(_ query: String) async -> [ThreadSummary]? {
        if Connection.shared.offline { return try? await searchHere(query).get() }
        return try? await api.threads(mailbox: "all", query: query, localOnly: true)
    }

    func search(_ query: String) async -> Result<[ThreadSummary], APIError> {
        if let found = await guarded({ try await api.threads(mailbox: "all", query: query) }) { return .success(found) }
        if Connection.shared.offline { return await searchHere(query) }
        return .failure(APIError(message: lastError ?? "The search didn't finish. Try again.", status: 0))
    }

    /// Without a connection, the mail saved here is what there is to search.
    private func searchHere(_ query: String) async -> Result<[ThreadSummary], APIError> {
        if let only = MailQuery(query).unsupported.first {
            return .failure(APIError(message: "Only Gmail can search by “\(only)”, and you're offline.", status: 0))
        }
        let names = Dictionary(labels.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        // What you've read or starred meanwhile may not be in the saved copy yet.
        let known = Dictionary((lists.values.joined() + waiting.changes.compactMap(\.thread)).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return .success(await store.search(query, latest: shown(Array(known.values), in: "all"), labels: names, me: account?.email))
    }

    func detail(_ id: String) async throws -> ThreadDetail {
        do {
            return try await latestDetail(id)
        } catch let error as APIError where error.unreachable {
            if let kept = await keptDetail(id) { return kept }
            throw APIError(message: "You're offline, and this email isn't saved on this device.", status: error.status)
        }
    }

    /// The thread as the server has it now. Only what changed since the copy here is sent.
    func latestDetail(_ id: String) async throws -> ThreadDetail {
        _ = await keptDetail(id)
        let held = details[id]
        let latest = try await api.thread(id, since: held)
        if latest.version == nil || latest.version != held?.version { hold(latest) }
        return latest
    }

    func cachedDetail(_ id: String) -> ThreadDetail? {
        guard var held = details[id] else { return nil }
        touch(id)
        // The list knows of a star or a snooze before the thread is fetched again.
        if let row = threads.first(where: { $0.id == id }) {
            held.starred = row.starred
            held.unread = row.unread
            held.inInbox = row.inInbox
            held.snoozedUntil = row.snoozedUntil
            held.labels = row.labels
        }
        return held
    }

    /// The thread as last fetched, from this device's disk if it isn't in memory.
    func keptDetail(_ id: String) async -> ThreadDetail? {
        if let held = cachedDetail(id) { return held }
        guard let kept = await store.detail(id) else { return nil }
        // Something fresher may have arrived while the disk was read.
        if details[id] == nil { remember(kept) }
        return cachedDetail(id)
    }

    private func touch(_ id: String) {
        detailClock += 1
        detailUse[id] = detailClock
    }

    /// Keeps a thread the server just sent, here and on disk.
    func hold(_ detail: ThreadDetail) {
        remember(detail)
        let row = threads.first { $0.id == detail.id }
        Task { await store.keep(detail, row: row) }
    }

    /// Keeps a thread in memory, and past the limit lets go of the threads used longest ago (never the
    /// one open, which was just read).
    private func remember(_ detail: ThreadDetail) {
        forget(detail.id)
        details[detail.id] = detail
        detailSize += detail.size
        touch(detail.id)
        guard detailSize > Self.detailLimit else { return }
        for (id, _) in detailUse.sorted(by: { $0.value < $1.value }) where id != detail.id {
            forget(id)
            if detailSize <= Self.detailLimit * 3 / 4 { break }
        }
    }

    /// Frees what can be read from disk again, for when the system runs low on memory.
    func freeMemory() {
        for id in Array(details.keys) { forget(id) }
        MailWebPool.empty()
    }

    private func forget(_ id: String) {
        guard let old = details.removeValue(forKey: id) else { return }
        detailSize -= old.size
        detailUse[id] = nil
    }

    /// Fetches these threads ahead of time, skipping ones already held with all their messages.
    func preloadDetails(_ threads: some Sequence<ThreadSummary>) async {
        let threads = Array(threads)
        for thread in threads where details[thread.id] == nil { _ = await keptDetail(thread.id) }
        guard !Connection.shared.offline else { return }
        let api = self.api
        let missing = threads.filter { details[$0.id]?.messages.count != $0.messageCount }.map(\.id)
        await withTaskGroup(of: ThreadDetail?.self) { group in
            for id in missing { group.addTask { try? await api.thread(id) } }
            for await d in group { if let d { hold(d) } }
        }
    }

    // ---------- calendar ----------

    func refreshCalendar() async {
        await guarded { try await calendar.refresh(api) }
    }

    func loadInvitation(_ messageId: String) async throws {
        calendar.hold(try await api.invitation(messageId), for: messageId)
    }

    /// Answers an invitation at once on screen, then on the server, and offers Undo. `id` is the event's
    /// own, or its series' to answer for all of them.
    func answer(_ id: String, _ choice: InviteAnswer, threadId: String?) async {
        let bar = showPending("Answered \(choice.label)")
        calendar.apply(choice.rawValue, to: id)
        do {
            let result = try await api.answer(id, choice.rawValue, threadId: threadId)
            if let action = result.actionId { calendar.answers.insert(action) }
            await resolve(bar, actionIds: result.actionId.map { [$0] } ?? [])
        } catch {
            showProblem(error.localizedDescription)
        }
        await reloadAnswers()
        await absorbOwnChange()
    }

    /// Starts planning an event, once it's known which calendars could take it.
    func planEvent() async {
        if calendar.status == nil { await refreshCalendar() }
        calendar.plan()
    }

    /// Adds the event you planned to Google Calendar, shows it there and offers Undo. Returns why it couldn't.
    func addEvent(_ draft: EventDraft) async -> String? {
        do {
            let result = try await api.addEvent(draft)
            calendar.added[result.actionId] = result.event.id
            withAnimation(Motion.move) { calendar.finish(draft, as: result.event) }
            show("Event added", actionId: result.actionId)
        } catch {
            if (error as? APIError)?.status == 401 { clearSession() }
            return error.localizedDescription
        }
        await absorbOwnChange()
        await refreshCalendar()
        return nil
    }

    /// Shows the answers as Google has them, wherever they're on screen.
    private func reloadAnswers() async {
        calendar.invitationsStale()
        if calendar.ready { await refreshCalendar() }
    }

    /// Loads the month on show beside the week, once it's leafed to.
    func fillCalendarMonth() async {
        await guarded { try await calendar.fillMonth(api) }
    }

    /// Keeps today's events current for as long as they're showing.
    func followToday() async {
        while !Task.isCancelled, signedIn {
            if Self.inView { await guarded { try await calendar.refreshToday(api) } }
            if calendar.hasCalendar { Self.setOpensToToday(true, accountId) }
            // Sooner while there's nothing to show yet.
            let wait = calendar.knowsToday ? 120.0 : 20
            try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(wait / 6))
        }
    }

    /// Keeps the week on screen current for as long as it's showing.
    func followCalendar() async {
        while !Task.isCancelled, signedIn {
            if Self.inView { await refreshCalendar() }
            try? await Task.sleep(for: .seconds(120), tolerance: .seconds(20))
        }
    }

    // ---------- changing mail ----------

    /// Changes a thread at once on screen, then on the server, and offers Undo.
    func perform(_ action: ThreadAction, on thread: ThreadSummary, quiet: Bool = false) async {
        // The bar goes up with the change itself, not a round trip later.
        let bar = quiet ? nil : showPending(action.doneText)
        await perform({ _ in action }, on: [thread], bar: bar)
    }

    /// Makes one change to several threads, with one bar to undo them all.
    func perform(_ change: ThreadChange) async {
        guard !change.threads.isEmpty else { return }
        let bar = showPending(change.action.doneText(for: change.threads.count))
        await perform({ _ in change.action }, on: change.threads, bar: bar)
    }

    /// How many changes go to the server at once. Kept low: Gmail limits how fast one account can change.
    private static let batch = 4

    /// Changes several threads in one movement on screen, then a few at a time on the server. `bar` is
    /// the undo bar already up for them, which gets their ids once the server has answered.
    func perform(_ action: (ThreadSummary) -> ThreadAction, on list: [ThreadSummary], bar: UUID?) async {
        var next = threads
        var changes: [(row: ChangedRow, action: ThreadAction, seq: Int)] = []
        let madeAt = Date.now
        for thread in list {
            let index = threads.firstIndex { $0.id == thread.id }
            // The list's copy is the current one; a screen may still hold the thread as it was opened.
            let current = index.map { threads[$0] } ?? thread
            let action = action(thread)
            actionSeq += 1
            changes.append((ChangedRow(thread: current, index: index), action, actionSeq))
            inFlight[thread.id] = (actionSeq, action)
            if let i = next.firstIndex(where: { $0.id == thread.id }) {
                let changed = Self.predicted(current, action)
                if stays(changed, after: action, in: listMailbox) { next[i] = changed } else { next.remove(at: i) }
            }
        }
        setThreads(next, animation: bar == nil ? Motion.fade : Motion.move)
        if let bar, toast?.id == bar {
            toast?.rows = changes.map(\.row)
            toast?.listMailbox = listMailbox
        }

        var ids: [Int] = []
        var waits: [UUID] = []
        var failed: (rows: [ChangedRow], error: any Error)?
        let box = listMailbox
        let api = self.api
        // The first goes alone: the first snooze ever also makes the snooze label, once.
        var sent = 0
        while sent < changes.count {
            let batch = changes[sent..<min(sent + (sent == 0 ? 1 : Self.batch), changes.count)]
            sent = batch.endIndex
            let answers = await withTaskGroup(of: (Int, Result<ActResult, any Error>).self) { group in
                for (i, change) in zip(batch.indices, batch) {
                    let id = change.row.thread.id, action = change.action
                    // Behind what already waits for this thread, so they happen in the order you did them.
                    let mustWait = Connection.shared.offline || waiting.changes.contains { $0.thread?.id == id }
                    group.addTask {
                        if mustWait { return (i, .failure(APIError.unreachable)) }
                        do { return (i, .success(try await api.act(id, action))) } catch { return (i, .failure(error)) }
                    }
                }
                var answers: [(Int, Result<ActResult, any Error>)] = []
                for await answer in group { answers.append(answer) }
                return answers
            }
            for (i, answer) in answers {
                let change = changes[i], id = change.row.thread.id
                switch answer {
                case .success(let result):
                    if let actionId = result.actionId { ids.append(actionId) }
                    commit(result.thread ?? Self.predicted(change.row.thread, change.action))
                    // Not if it was undone or changed again meanwhile: the screen is ahead of this answer.
                    if settle(id, change.seq), let updated = result.thread,
                       let i = threads.firstIndex(where: { $0.id == id }), threads[i] != updated {
                        threads[i] = updated
                    }
                case .failure(let error as APIError) where error.unreachable:
                    // Unless it was undone, or a later change to the same thread has gone through since.
                    if settle(id, change.seq) || inFlight[id] != nil { waits.append(wait(.act(change.action), on: change.row.thread, at: madeAt)) }
                case .failure(let error):
                    failed = ((failed?.rows ?? []) + (settle(id, change.seq) ? [change.row] : []), error)
                }
            }
        }
        if let failed {
            if box == listMailbox { putBack(failed.rows) }
            showProblem(failed.error.localizedDescription)
            if ids.isEmpty, waits.isEmpty { return }
        }
        if let bar { await resolve(bar, actionIds: ids, waiting: waits) }
        guard !Connection.shared.offline else { return }
        await sendWaiting()
        // Of several changes in a row, the last to finish asks for the counts. An email that has moved to
        // another tab has to show there too, so then it's everything.
        guard inFlight.isEmpty else { return }
        let moved = changes.contains { if case .categorize = $0.action { true } else { false } }
        if moved { await refreshAll(quietly: true) } else { await absorbOwnChange() }
    }

    /// Changes shown here that the server hasn't confirmed, by thread, each with its number so
    /// only the latest one counts.
    @ObservationIgnored private var inFlight: [String: (seq: Int, action: ThreadAction)] = [:] { didSet { gatherNeedsReply() } }
    @ObservationIgnored private var actionSeq = 0

    /// Marks a change as answered. False if a later change or an Undo has taken its place.
    private func settle(_ id: String, _ seq: Int) -> Bool {
        guard inFlight[id]?.seq == seq else { return false }
        inFlight[id] = nil
        return true
    }

    /// A list from the server with the changes it may not know about yet, whether they're on their way
    /// or wait for a connection. So a reload landing mid-change can't bring a row back for a moment.
    func shown(_ list: [ThreadSummary], in box: String) -> [ThreadSummary] {
        guard !inFlight.isEmpty || !waiting.changes.isEmpty else { return list }
        let steps = Dictionary(grouping: waiting.changes.filter { $0.thread != nil }) { $0.thread?.id ?? "" }
        /// The thread with its changes, or nil if they take it out of this list.
        func changed(_ thread: ThreadSummary) -> ThreadSummary? {
            var actions = (steps[thread.id] ?? []).compactMap(\.action)
            if let change = inFlight[thread.id] { actions.append(change.action) }
            let new = actions.reduce(thread, Self.predicted)
            return actions.allSatisfy { stays(new, after: $0, in: box) } ? new : nil
        }
        var out = list.compactMap(changed)
        // Mail you starred, snoozed or brought back while offline joins those lists too.
        guard ["inbox", "starred", "snoozed"].contains(box) else { return out }
        let here = Set(list.map(\.id))
        let joining = steps.filter { !here.contains($0.key) }.compactMap { $0.value.first?.thread }.compactMap(changed)
        guard !joining.isEmpty else { return out }
        out += joining
        return out.sorted { box == "snoozed" ? ($0.snoozedUntil ?? 0) < ($1.snoozedUntil ?? 0) : $0.lastMessageAt > $1.lastMessageAt }
    }

    /// Puts a change the server has made into every list it's in, for the next time each is shown.
    func commit(_ thread: ThreadSummary) {
        recentVersion = nil
        recentMailDue = true
        for (box, list) in lists {
            guard let i = list.firstIndex(where: { $0.id == thread.id }) else { continue }
            if Self.belongs(thread, in: box) { lists[box]?[i] = thread } else { lists[box]?.remove(at: i) }
        }
        for i in packages.indices where packages[i].holds(thread.id) { packages[i].take(thread) }
        for i in bookings.indices where bookings[i].holds(thread.id) { bookings[i].take(thread) }
        saveSoon()
    }

    /// Shows the drafts the server has, without those you've discarded or sent from here meanwhile.
    func accept(drafts list: [Draft]) {
        var gone = Set(waiting.emails.compactMap(\.draftId))
        for case .discardDraft(let id) in waiting.changes.map(\.step) { gone.insert(id) }
        let next = list.filter { !gone.contains($0.id) }
        if drafts != next { withAnimation(Motion.move) { drafts = next } }
    }

    /// Returns rows to how and where they were before a change.
    private func putBack(_ rows: [ChangedRow]) {
        var next = threads
        for row in rows.sorted(by: { ($0.index ?? 0) < ($1.index ?? 0) }) {
            guard let index = row.index else { continue }
            if let i = next.firstIndex(where: { $0.id == row.thread.id }) {
                next[i] = row.thread
            } else {
                next.insert(row.thread, at: min(index, next.count))
            }
        }
        setThreads(next, animation: Motion.move)
    }

    /// Shows a list, unless it's the one already showing: redrawing every row for nothing costs
    /// frames in whatever is moving at the time.
    private func setThreads(_ list: [ThreadSummary], animation: Animation?) {
        guard threads != list else { return }
        if let animation { withAnimation(animation) { threads = list } } else { threads = list }
    }

    func undo(_ actionId: Int) async {
        await undo([actionId])
    }

    /// Reverses several changes, then reloads once.
    func undo(_ actionIds: [Int]) async {
        withAnimation(Motion.bar) { toast = nil }
        guard !actionIds.isEmpty else { return }
        var undone = false
        // One bar's changes are each to a different thread, so a few can go at once.
        let ids = Array(actionIds.reversed())
        for start in stride(from: 0, to: ids.count, by: Self.batch) {
            await withTaskGroup(of: Bool.self) { group in
                for id in ids[start..<min(start + Self.batch, ids.count)] {
                    group.addTask { await self.undoOne(id) }
                }
                for await ok in group where ok { undone = true }
            }
        }
        guard signedIn else { return }
        if undone { actionIds.compactMap { calendar.added[$0] }.forEach(calendar.remove) } else { showProblem("Couldn't undo that") }
        guard !Connection.shared.offline else { return }
        if !calendar.answers.isDisjoint(with: actionIds) { await reloadAnswers() }
        await refreshAll(quietly: true)
    }

    /// Undoes one change, or leaves it for when there's a connection. Returns whether either worked.
    private func undoOne(_ id: Int) async -> Bool {
        do {
            if Connection.shared.offline { throw APIError.unreachable }
            try await api.undo(id)
            return true
        } catch let error as APIError where error.unreachable {
            wait(.undo(id))
            if let i = agentActions.firstIndex(where: { $0.id == id }) { agentActions[i].undoneAt = Double(Date.now.serverMillis) }
            saveSoon()
            return true
        } catch {
            if (error as? APIError)?.status == 401 { clearSession() }
            return false
        }
    }

    func show(_ text: String, actionId: Int?) {
        show(text, actionIds: actionId.map { [$0] } ?? [])
    }

    /// Says something went wrong.
    func showProblem(_ text: String) {
        show(text, actionIds: [], seconds: 8, problem: true)
    }

    /// Shows the bar at once, with Undo, for a change the server hasn't confirmed yet.
    func showPending(_ text: String) -> UUID {
        show(text, actionIds: [], pending: true)
    }

    /// Fills in the bar's ids once the server answers, and runs an Undo that was asked for early.
    func resolve(_ id: UUID, actionIds: [Int], waiting waits: [UUID] = []) async {
        guard toast?.id == id else {
            return
        }
        if toast?.undoAsked == true {
            waiting.changes.removeAll { waits.contains($0.id) }
            await undo(actionIds)
        } else {
            toast?.actionIds = actionIds
            toast?.waiting = waits
            toast?.pending = false
        }
    }

    /// Undo on the bar, or Z: now if the ids are in, else as soon as they arrive.
    func undoToast() async {
        guard let t = toast else { return }
        if let held = t.heldDraft { return await takeBack(held) }
        if let email = t.unsent {
            withAnimation(Motion.bar) { toast = nil }
            return takeBack(waiting: email)
        }
        guard t.canUndo, !t.undoAsked else { return }
        if t.pending { toast?.undoAsked = true }
        // The rows come back with the click; the server catches up behind them.
        for row in t.rows { inFlight[row.thread.id] = nil }
        if !t.waiting.isEmpty { waiting.changes.removeAll { t.waiting.contains($0.id) } }
        if t.listMailbox == listMailbox {
            putBack(t.rows)
            // Without a connection nothing reloads the list, so it has to have the rows back too.
            if Connection.shared.offline, !t.actionIds.isEmpty { lists[listMailbox] = threads }
        }
        if !t.pending { await undo(t.actionIds) }
    }

    /// Shows the bar for a message the server is holding, with Undo for as long as it's up.
    func show(_ text: String, heldDraft: Int, seconds: Double) {
        show(text, actionIds: [], heldDraft: heldDraft, seconds: seconds)
    }

    /// Shows the bar for an email that waits for a connection, with Undo.
    func show(_ text: String, unsent: UUID) {
        show(text, actionIds: [], unsent: unsent, seconds: 8)
    }

    @discardableResult
    func show(_ text: String, actionIds: [Int], pending: Bool = false, heldDraft: Int? = nil, unsent: UUID? = nil, seconds: Double = 5, problem: Bool = false) -> UUID {
        let t = Toast(text: text, actionIds: actionIds, pending: pending, heldDraft: heldDraft, unsent: unsent, problem: problem)
        withAnimation(Motion.bar) { toast = t }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            // A held message goes out on time whatever the pointer does, so its bar does too. A long
            // change, or an Undo waiting on the server, keeps the bar until it's done.
            while toast?.id == t.id, toast?.pending == true || (holdingToast && heldDraft == nil) {
                try? await Task.sleep(for: .seconds(1))
            }
            if toast?.id == t.id { withAnimation(Motion.bar) { toast = nil } }
        }
        return t.id
    }

    nonisolated static func predicted(_ thread: ThreadSummary, _ action: ThreadAction) -> ThreadSummary {
        var t = thread
        switch action {
        case .archive: t.inInbox = false
        case .unarchive: t.inInbox = true
        case .read: t.unread = false
        case .unread: t.unread = true
        case .star: t.starred = true
        case .unstar: t.starred = false
        case .snooze(let until):
            t.snoozedUntil = Double(until.serverMillis)
            t.inInbox = false
        case .unsnooze:
            t.snoozedUntil = nil
            t.inInbox = true
        case .categorize(_, let add, let remove):
            t.labels.removeAll(where: remove.contains)
            if let add, !t.labels.contains(add) { t.labels.append(add) }
        }
        return t
    }

    /// Whether a thread is still in a list after a change. Its tab depends on its category, so changing
    /// that can move it to another.
    func stays(_ changed: ThreadSummary, after action: ThreadAction, in box: String) -> Bool {
        guard Self.belongs(changed, in: box) else { return false }
        // Without the id of its new label there's no telling, so then the server's answer moves it.
        guard box.hasPrefix("split:"), case .categorize(let category, let add, _) = action, add != nil || category == .other else { return true }
        let tab = splits.first { tab in !tab.isOther && tab.labels.contains { $0 == "STARRED" ? changed.starred : changed.labels.contains($0) } }
        return box == "split:\(tab?.id ?? "other")"
    }

    nonisolated static func belongs(_ t: ThreadSummary, in mailbox: String) -> Bool {
        switch mailbox {
        case "inbox": return t.inInbox && t.snoozedUntil == nil
        case "starred": return t.starred
        case "snoozed": return t.snoozedUntil != nil
        case "sent": return t.labels.contains("SENT")
        default:
            // A split is part of the inbox: a thread leaves it when it leaves the inbox.
            if mailbox.hasPrefix("split:") { return t.inInbox && t.snoozedUntil == nil }
            // So is a label's list, which holds the inbox's mail with that label.
            if mailbox.hasPrefix("label:") { return t.inInbox && t.snoozedUntil == nil && t.labels.contains(String(mailbox.dropFirst(6))) }
            return true
        }
    }

    // ---------- drafts ----------

    func discardDraft(_ id: Int) async {
        withAnimation(Motion.move) { drafts.removeAll { $0.id == id } }
        do {
            try await api.discardDraft(id)
        } catch let error as APIError where error.unreachable {
            wait(.discardDraft(id))
            return saveSoon()
        } catch {
            // Loading them again below shows it's still there.
        }
        await refreshAll(quietly: true)
    }

    /// Keeps the lists in step with a draft a composer just saved.
    func savedDraft(_ draft: Draft) async {
        if let i = drafts.firstIndex(where: { $0.id == draft.id }) {
            drafts[i] = draft
        } else {
            drafts.insert(draft, at: 0)
            await absorbOwnChange()
        }
    }

    /// The reply you'd started in this thread, if you left one unfinished.
    func savedReply(in threadId: String) -> ComposeContext? {
        // One that hasn't left this device yet is newer. One you've sent isn't picked up again.
        if let here = waitingEmails.first(where: { $0.threadId == threadId && $0.forwardOf == nil && !$0.sending }) {
            writing.insert(here.id)
            return ComposeContext(here)
        }
        return yourDrafts.first { $0.threadId == threadId && $0.forwardOfMessageId == nil }.map { ComposeContext($0) }
    }

    /// The reply that already waits for you in this thread, by Tern or one of your agents.
    func waitingReply(in threadId: String) -> Draft? {
        agentDrafts.first { $0.threadId == threadId && $0.forwardOfMessageId == nil }
    }

    /// A forward of one email in a thread, or of its newest.
    func forwardContext(for threadId: String, messageId: String? = nil) async throws -> ComposeContext {
        var detail = await keptDetail(threadId)
        // A copy held from before may not say which files the email has.
        if detail?.messages.contains(where: { $0.attachments == nil }) ?? true { detail = try await self.detail(threadId) }
        let messages = detail?.messages ?? []
        guard let message = messages.first(where: { $0.id == messageId }) ?? messages.last else {
            throw APIError(message: "That thread has no emails to forward.", status: 0)
        }
        return ComposeContext(forwarding: message)
    }

    /// A reply to a thread's newest email, or to the one named.
    func replyContext(for threadId: String, all: Bool, answering: String? = nil) async throws -> ComposeContext {
        if Connection.shared.offline, let here = await replyHere(to: threadId, all: all, answering: answering) { return here }
        let info: ReplyInfo
        do {
            info = try await api.replyInfo(threadId, all: all, answering: answering)
        } catch let error as APIError where error.unreachable {
            guard let here = await replyHere(to: threadId, all: all, answering: answering) else { throw error }
            return here
        }
        return ComposeContext(threadId: threadId, to: info.to, cc: info.cc, subject: info.subject)
    }

    /// What a composer needs besides the email itself.
    func loadWritingHelp() async {
        if let latest = try? await api.signature(), signature != latest { signature = latest }
        await loadContacts()
    }

    /// The people in your mail, fetched again now and then.
    func loadContacts() async {
        if contacts.isEmpty { contacts = await store.contacts() }
        guard signedIn, Date.now.timeIntervalSince(contactsLoaded) > 600 else { return }
        contactsLoaded = .now
        guard let people = try? await api.contacts() else { return contactsLoaded = .distantPast }
        guard people != contacts else { return }
        contacts = people
        await store.save(contacts: people)
    }

    /// Returns what went wrong, or nil once it's saved.
    func setSignature(_ new: RichText) async -> String? {
        do {
            signature = try await api.setSignature(new)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    var sorter: SorterStatus?

    func loadSorter() async {
        let api = self.api
        await guarded {
            async let status = api.sorter()
            async let reads = api.readStatus()
            async let undo = api.undoSend()
            (sorter, readStatusOn, undoSend) = try await (status, reads, undo)
        }
        // On its own, so a server from before it still shows the rest.
        if let latest = try? await api.replies() { replies = latest }
    }

    /// How Tern writes replies for you. Nil until settings load.
    var replies: RepliesStatus?

    func setReplies(ahead: Bool? = nil, model: String? = nil) async {
        if let updated = await guarded({ try await api.setReplies(ahead: ahead, model: model) }) {
            replies = updated
            if ahead != nil { await refreshAll(quietly: true) }
        }
    }

    /// Whether sent mail carries the read-status image. Nil until settings load.
    var readStatusOn: Bool?

    func setReadStatus(_ on: Bool) async {
        if let updated = await guarded({ try await api.setReadStatus(on) }) { readStatusOn = updated }
    }

    /// Turns the sorter on or off or changes its AI model, then reloads the mail so new labels and sections show.
    func setSorter(enabled: Bool? = nil, model: String? = nil) async {
        if let updated = await guarded({ try await api.setSorter(enabled: enabled, model: model) }) {
            sorter = updated
            await refreshAll()
        }
    }

    func rotateAgentToken() async -> String? {
        let t = await guarded { try await api.rotateAgentToken() }
        if t != nil { await refreshAll(quietly: true) }
        return t
    }
}
