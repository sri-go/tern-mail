import Foundation
import Observation
import SwiftUI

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
    /// It says something went wrong, so it stays up longer and feels different on the phone.
    var problem = false

    var canUndo: Bool { pending || !actionIds.isEmpty || heldDraft != nil }
}

/// A thread as it was before a change, and its place in the list if it was showing.
struct ChangedRow: Equatable {
    let thread: ThreadSummary
    let index: Int?
}

@Observable
final class AppModel {
    static let defaultServer = "https://tern-mail.sri-gowda.workers.dev"

    var serverURL: String = UserDefaults.standard.string(forKey: "serverURL") ?? AppModel.defaultServer {
        didSet { UserDefaults.standard.set(serverURL, forKey: "serverURL") }
    }
    private(set) var token: String? = Keychain.read("session")

    var account: AccountStatus?
    var sections: [MailSection] = [] {
        // Indexed once here, and only when a name changes, so new counts don't redraw every row.
        didSet {
            let names = Dictionary(sections.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            if names != sectionNames { sectionNames = names }
        }
    }
    private var sectionNames: [String: String] = [:]
    var mailbox = "inbox"
    /// The split inbox's tabs, with "other" last. Empty when the person has no splits.
    var splits: [SplitTab] = []
    /// The chosen tab's id; falls back to the first tab when it's gone.
    var split = ""
    var threads: [ThreadSummary] = []
    /// Each split's and mailbox's last list, so switching shows mail at once while the fresh list loads.
    @ObservationIgnored private var lists: [String: [ThreadSummary]] = [:]
    /// Threads' full contents, so opening one shows it at once; each open still fetches it fresh.
    @ObservationIgnored private var details: [String: ThreadDetail] = [:]
    /// When each held thread was last stored or read, so the cache drops the least recent first.
    @ObservationIgnored private var detailUse: [String: Int] = [:]
    @ObservationIgnored private var detailClock = 0
    private static let detailLimit = 150
    private var refreshing = false
    /// The list being opened for the first time, while the server fetches it.
    private var opening: String?
    /// Whether an empty list is only empty because its mail is on the way.
    var loading: Bool { refreshing || opening != nil }
    var drafts: [Draft] = []
    /// Messages the server is holding, for Undo Send or until their Send Later time.
    var scheduled: [Draft] = []
    /// A message just taken back, for the window to open in the composer.
    var reopened: ComposeContext?
    var undoSend: UndoSendSetting?
    /// The people in your mail, those you write to most first, for completing addresses.
    private(set) var contacts: [Contact] = []
    @ObservationIgnored private var contactsLoaded = Date.distantPast
    /// What goes below the mail you send. Nil until it loads.
    private(set) var signature: RichText?
    var agentActions: [ActionRecord] = []
    let calendar = CalendarStore()
    var toast: Toast?
    /// The pointer or a finger is on the bar, so it waits: Undo mustn't slip away from under them.
    @ObservationIgnored var holdingToast = false
    @ObservationIgnored private var lastError: String?
    /// Why the list on screen couldn't be loaded, until a load works.
    private(set) var loadProblem: String?

    var signedIn: Bool { token != nil }
    var api: API { API(base: serverURL, token: token) }
    /// Drafts agents wrote, waiting for you to send or discard them.
    var agentDrafts: [Draft] { drafts.filter { !$0.isMine } }
    /// Emails you started and haven't sent.
    var yourDrafts: [Draft] { drafts.filter(\.isMine) }
    var pendingCount: Int { agentDrafts.count }
    var mailboxTitle: String { sections.first { $0.id == mailbox }?.name ?? "Inbox" }

    /// Whether the inbox shows as tabs right now.
    var splitsOn: Bool { mailbox == "inbox" && !splits.isEmpty }
    var activeSplit: String { splits.contains { $0.id == split } ? split : splits.first?.id ?? "other" }
    /// The tabs worth showing: Inbox, and the splits with mail in them. One that empties while you're
    /// on it stays until you leave, so the list doesn't change under you. Editing uses `splits`, as
    /// saving replaces them all.
    var visibleSplits: [SplitTab] {
        splits.filter { $0.isOther || $0.count > 0 || $0.id == activeSplit }
    }
    /// What the list asks the server for: the chosen tab inside the inbox, else the mailbox itself.
    var listMailbox: String { splitsOn ? "split:\(activeSplit)" : mailbox }

    /// A user label's name, for the chips on each row.
    func labelName(_ id: String) -> String? {
        sectionNames["label:\(id)"]
    }

    // ---------- signing in and out ----------

    func signIn(code: String, verifier: String) async throws {
        let newToken = try await API(base: serverURL, token: nil).exchange(code: code, verifier: verifier)
        Keychain.save(newToken, for: "session")
        token = newToken
        await refreshAll()
    }

    func signOut() async {
        try? await api.logout()
        clearSession()
    }

    private func clearSession() {
        Keychain.delete("session")
        token = nil
        account = nil
        threads = []
        lists = [:]
        inFlight = [:]
        details = [:]
        sections = []
        splits = []
        drafts = []
        scheduled = []
        reopened = nil
        agentActions = []
        contacts = []
        contactsLoaded = .distantPast
        signature = nil
        calendar.clear()
    }

    /// Runs a request, and drops the session if the server no longer knows it.
    @discardableResult
    private func guarded<T>(_ work: () async throws -> T) async -> T? {
        do {
            return try await work()
        } catch let error as APIError where error.status == 401 {
            clearSession()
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

    /// Reloads everything. `quietly` skips the loading indicator, for background refreshes.
    func refreshAll(quietly: Bool = false) async {
        if !quietly { refreshing = true }
        defer { if !quietly { refreshing = false } }
        let api = self.api
        // The tabs decide which list to load, so they come first.
        if let tabs = await guarded({ try await api.splits() }), splits != tabs { splits = tabs }
        let box = listMailbox
        let loaded: Void? = await guarded {
            async let me = api.me()
            async let secs = api.sections()
            async let list = api.threads(mailbox: box)
            async let pending = api.drafts()
            let (m, s, l, d) = try await (me, secs, list, pending)
            account = m
            if sections != s { sections = s }
            // The first list just appears; after that, new mail slides in.
            if listMailbox == box { setThreads(withInFlight(l), animation: threads.isEmpty ? nil : Motion.move) }
            if drafts != d { withAnimation(Motion.move) { drafts = d } }
        }
        if listMailbox == box { noteLoad(ok: loaded != nil) }
        await preloadSplits()
    }

    /// Loads the tabs you aren't on, so moving to one is instant.
    private func preloadSplits() async {
        guard splitsOn else { return }
        let api = self.api
        let others = splits.map { "split:\($0.id)" }.filter { $0 != listMailbox }
        await withTaskGroup(of: (String, [ThreadSummary]?).self) { group in
            for box in others { group.addTask { (box, try? await api.threads(mailbox: box)) } }
            for await (box, list) in group { if let list { lists[box] = list } }
        }
    }

    // ---------- staying current ----------

    @ObservationIgnored private var seenChange: API.Changes?

    /// While the app is open: every 15 seconds, asks whether mail changed on the server (new
    /// mail, which Gmail push delivers within seconds, or another device acting) and reloads
    /// quietly when it did.
    func followChanges() async {
        while !Task.isCancelled {
            await reloadIfChanged()
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// One check, also run when the app comes back to the front.
    func reloadIfChanged() async {
        guard signedIn, let changed = try? await api.changes() else { return }
        defer { seenChange = changed }
        let news = seenChange.map { changed.syncedAt > $0.syncedAt || changed.actedAt > $0.actedAt } ?? false
        // The server answers again after a load that failed, so try that load again too.
        guard news || loadProblem != nil else { return }
        await refreshAll(quietly: true)
        await loadReview()
    }

    /// After a change made here, which this app has already shown: marks it seen, so the next
    /// check doesn't reload everything for it. New mail is tracked apart and still reloads.
    private func absorbOwnChange() async {
        guard let changed = try? await api.changes() else { return }
        if seenChange == nil { seenChange = changed } else { seenChange?.actedAt = changed.actedAt }
    }

    /// `animated` moves rows that changed; off when the list is a different tab's altogether.
    func reloadThreads(animated: Bool = true) async {
        let box = listMailbox
        let list = await guarded { try await api.threads(mailbox: box) }
        guard listMailbox == box else { return }
        noteLoad(ok: list != nil)
        if let list { setThreads(withInFlight(list), animation: animated ? Motion.move : nil) }
    }

    func refreshSections() async {
        let api = self.api
        await guarded {
            async let secs = api.sections()
            async let tabs = api.splits()
            let (s, t) = try await (secs, tabs)
            if sections != s { sections = s }
            if splits != t { splits = t }
        }
    }

    func select(split id: String) async {
        guard id != activeSplit else { return }
        await open { split = id }
    }

    /// Moves to another list, showing it as last seen while the fresh one loads. The whole list
    /// swaps in one step: rows sliding from one list's mail into another's reads as noise.
    private func open(_ move: () -> Void) async {
        lists[listMailbox] = threads.isEmpty ? nil : threads
        move()
        let box = listMailbox
        let cached = lists[box]
        opening = cached == nil ? box : nil
        noteLoad(ok: true)
        setThreads(withInFlight(cached ?? []), animation: nil)
        await reloadThreads(animated: cached != nil)
        if opening == box { opening = nil }
    }

    /// Saves the splits and reloads the inbox. Returns the server's complaint if it refused them.
    func saveSplits(_ drafts: [SplitDraft]) async -> String? {
        do {
            let tabs = try await api.saveSplits(drafts)
            splits = tabs
            await reloadThreads()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Pull to refresh: fetch new mail first, then reload.
    func syncAndReload() async {
        _ = await guarded { try await api.sync() }
        await refreshAll()
    }

    func select(mailbox id: String) async {
        guard id != mailbox else { return }
        await open {
            // Back to the inbox: not to a split that has emptied since.
            if id == "inbox", splits.first(where: { $0.id == split })?.count == 0 { split = "" }
            mailbox = id
        }
    }

    /// Results from the server's own copy of the mail, for showing while the person types. Nil if
    /// it failed or the person typed on; the full search that follows reports any real error.
    func quickSearch(_ query: String) async -> [ThreadSummary]? {
        try? await api.threads(mailbox: "all", query: query, localOnly: true)
    }

    func search(_ query: String) async -> Result<[ThreadSummary], APIError> {
        if let found = await guarded({ try await api.threads(mailbox: "all", query: query) }) { return .success(found) }
        return .failure(APIError(message: lastError ?? "The search didn't finish. Try again.", status: 0))
    }

    func detail(_ id: String) async throws -> ThreadDetail {
        let fresh = try await api.thread(id)
        hold(fresh)
        return fresh
    }

    func cachedDetail(_ id: String) -> ThreadDetail? {
        guard let held = details[id] else { return nil }
        touch(id)
        return held
    }

    private func touch(_ id: String) {
        detailClock += 1
        detailUse[id] = detailClock
    }

    /// Keeps a thread, and past the limit lets go of the threads used longest ago (never the one
    /// open, which was just read).
    private func hold(_ detail: ThreadDetail) {
        details[detail.id] = detail
        touch(detail.id)
        guard details.count > Self.detailLimit else { return }
        let oldest = detailUse.sorted { $0.value < $1.value }.prefix(details.count - Self.detailLimit * 3 / 4)
        for (id, _) in oldest {
            details[id] = nil
            detailUse[id] = nil
        }
    }

    /// Fetches these threads ahead of time, skipping ones already held with all their messages.
    func preloadDetails(_ threads: some Sequence<ThreadSummary>) async {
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

    /// Shows the answers as Google has them, wherever they're on screen.
    private func reloadAnswers() async {
        calendar.invitationsStale()
        if calendar.ready { await refreshCalendar() }
    }

    /// Loads the month on show beside the week, once it's leafed to.
    func fillCalendarMonth() async {
        await guarded { try await calendar.fillMonth(api) }
    }

    /// Keeps the week on screen current for as long as it's showing.
    func followCalendar() async {
        while !Task.isCancelled, signedIn {
            await refreshCalendar()
            try? await Task.sleep(for: .seconds(120))
        }
    }

    // ---------- changing mail ----------

    /// Changes a thread at once on screen, then on the server, and offers Undo.
    func perform(_ action: ThreadAction, on thread: ThreadSummary, quiet: Bool = false) async {
        // The bar goes up with the change itself, not a round trip later.
        let bar = quiet ? nil : showPending(action.doneText)
        await perform({ _ in action }, on: [thread], bar: bar)
    }

    /// How many changes go to the server at once. Kept low: Gmail limits how fast one account can change.
    private static let batch = 4

    /// Changes several threads in one movement on screen, then a few at a time on the server. `bar` is
    /// the undo bar already up for them, which gets their ids once the server has answered.
    func perform(_ action: (ThreadSummary) -> ThreadAction, on list: [ThreadSummary], bar: UUID?) async {
        var next = threads
        var changes: [(row: ChangedRow, action: ThreadAction, seq: Int)] = []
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
                if Self.belongs(changed, in: mailbox) { next[i] = changed } else { next.remove(at: i) }
            }
        }
        setThreads(next, animation: bar == nil ? Motion.fade : Motion.move)
        if let bar, toast?.id == bar {
            toast?.rows = changes.map(\.row)
            toast?.listMailbox = listMailbox
        }

        var ids: [Int] = []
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
                    group.addTask {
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
                    // Not if it was undone or changed again meanwhile: the screen is ahead of this answer.
                    if settle(id, change.seq), let updated = result.thread,
                       let i = threads.firstIndex(where: { $0.id == id }), threads[i] != updated {
                        threads[i] = updated
                    }
                case .failure(let error):
                    failed = ((failed?.rows ?? []) + (settle(id, change.seq) ? [change.row] : []), error)
                }
            }
        }
        if let failed {
            if box == listMailbox { putBack(failed.rows) }
            showProblem(failed.error.localizedDescription)
            if ids.isEmpty { return }
        }
        if let bar { await resolve(bar, actionIds: ids) }
        await refreshSections()
        await absorbOwnChange()
    }

    /// Changes shown here that the server hasn't confirmed, by thread, each with its number so
    /// only the latest one counts.
    @ObservationIgnored private var inFlight: [String: (seq: Int, action: ThreadAction)] = [:]
    @ObservationIgnored private var actionSeq = 0

    /// Marks a change as answered. False if a later change or an Undo has taken its place.
    private func settle(_ id: String, _ seq: Int) -> Bool {
        guard inFlight[id]?.seq == seq else { return false }
        inFlight[id] = nil
        return true
    }

    /// A list from the server with the changes it may not know about yet, so a reload landing
    /// mid-change can't bring a row back for a moment.
    private func withInFlight(_ list: [ThreadSummary]) -> [ThreadSummary] {
        guard !inFlight.isEmpty else { return list }
        return list.compactMap { thread in
            guard let change = inFlight[thread.id] else { return thread }
            let changed = Self.predicted(thread, change.action)
            return Self.belongs(changed, in: mailbox) ? changed : nil
        }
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
        let api = self.api
        // One bar's changes are each to a different thread, so a few can go at once.
        let ids = Array(actionIds.reversed())
        for start in stride(from: 0, to: ids.count, by: Self.batch) {
            await withTaskGroup(of: Bool.self) { group in
                for id in ids[start..<min(start + Self.batch, ids.count)] {
                    group.addTask { await self.guarded({ try await api.undo(id) }) != nil }
                }
                for await ok in group where ok { undone = true }
            }
        }
        guard signedIn else { return }
        if !undone { showProblem("Couldn't undo that") }
        if !calendar.answers.isDisjoint(with: actionIds) { await reloadAnswers() }
        await reloadThreads()
        await refreshSections()
        await loadReview()
        await absorbOwnChange()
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
    func resolve(_ id: UUID, actionIds: [Int]) async {
        guard toast?.id == id else {
            return
        }
        if toast?.undoAsked == true {
            await undo(actionIds)
        } else {
            toast?.actionIds = actionIds
            toast?.pending = false
        }
    }

    /// Undo on the bar, or Z: now if the ids are in, else as soon as they arrive.
    func undoToast() async {
        guard let t = toast else { return }
        if let held = t.heldDraft { return await takeBack(held) }
        guard t.canUndo, !t.undoAsked else { return }
        if t.pending { toast?.undoAsked = true }
        // The rows come back with the click; the server catches up behind them.
        for row in t.rows { inFlight[row.thread.id] = nil }
        if t.listMailbox == listMailbox { putBack(t.rows) }
        if !t.pending { await undo(t.actionIds) }
    }

    /// Shows the bar for a message the server is holding, with Undo for as long as it's up.
    func show(_ text: String, heldDraft: Int, seconds: Double) {
        show(text, actionIds: [], heldDraft: heldDraft, seconds: seconds)
    }

    @discardableResult
    func show(_ text: String, actionIds: [Int], pending: Bool = false, heldDraft: Int? = nil, seconds: Double = 5, problem: Bool = false) -> UUID {
        let t = Toast(text: text, actionIds: actionIds, pending: pending, heldDraft: heldDraft, problem: problem)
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

    static func predicted(_ thread: ThreadSummary, _ action: ThreadAction) -> ThreadSummary {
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
        }
        return t
    }

    static func belongs(_ t: ThreadSummary, in mailbox: String) -> Bool {
        switch mailbox {
        case "inbox": return t.inInbox && t.snoozedUntil == nil
        case "starred": return t.starred
        case "snoozed": return t.snoozedUntil != nil
        default:
            // A split is part of the inbox: a thread leaves it when it leaves the inbox.
            if mailbox.hasPrefix("split:") { return t.inInbox && t.snoozedUntil == nil }
            if mailbox.hasPrefix("label:") { return t.labels.contains(String(mailbox.dropFirst(6))) }
            return true
        }
    }

    // ---------- review ----------

    func loadReview() async {
        let api = self.api
        await guarded {
            async let d = api.drafts()
            async let a = api.actions(actor: "agent")
            async let held = api.scheduledDrafts()
            let (ds, acts, later) = try await (d, a, held)
            if scheduled != later { withAnimation(Motion.move) { scheduled = later } }
            if drafts != ds { withAnimation(Motion.move) { drafts = ds } }
            if agentActions != acts { withAnimation(agentActions.isEmpty ? nil : Motion.move) { agentActions = acts } }
        }
        // Drafts say when your signature goes below them.
        if signature == nil { await loadWritingHelp() }
    }

    func discardDraft(_ id: Int) async {
        withAnimation(Motion.move) { drafts.removeAll { $0.id == id } }
        _ = await guarded { try await api.discardDraft(id) }
        await loadReview()
        await absorbOwnChange()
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
    func savedReply(in threadId: String) -> Draft? {
        yourDrafts.first { $0.threadId == threadId && $0.forwardOfMessageId == nil }
    }

    /// A forward of one email in a thread, or of its newest.
    func forwardContext(for threadId: String, messageId: String? = nil) async throws -> ComposeContext {
        var detail = cachedDetail(threadId)
        // A copy held from before may not say which files the email has.
        if detail?.messages.contains(where: { $0.attachments == nil }) ?? true { detail = try await self.detail(threadId) }
        let messages = detail?.messages ?? []
        guard let message = messages.first(where: { $0.id == messageId }) ?? messages.last else {
            throw APIError(message: "That thread has no emails to forward.", status: 0)
        }
        return ComposeContext(forwarding: message)
    }

    func replyContext(for threadId: String, all: Bool) async throws -> ComposeContext {
        let info = try await api.replyInfo(threadId, all: all)
        return ComposeContext(threadId: threadId, to: info.to, cc: info.cc, subject: info.subject)
    }

    /// What a composer needs besides the email itself. The people are fetched again now and then.
    func loadWritingHelp() async {
        if let latest = try? await api.signature(), signature != latest { signature = latest }
        guard Date.now.timeIntervalSince(contactsLoaded) > 600 else { return }
        contactsLoaded = .now
        if let people = try? await api.contacts() { contacts = people } else { contactsLoaded = .distantPast }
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
        sorter = await guarded { try await api.sorter() }
        readStatusOn = await guarded { try await api.readStatus() }
        undoSend = await guarded { try await api.undoSend() }
    }

    /// Whether sent mail carries the read-status image. Nil until settings load.
    var readStatusOn: Bool?

    func setReadStatus(_ on: Bool) async {
        if let updated = await guarded({ try await api.setReadStatus(on) }) { readStatusOn = updated }
    }

    /// Changes a sorter switch, then reloads the mail so new labels and sections show.
    func setSorter(enabled: Bool? = nil, archiveNoise: Bool? = nil) async {
        if let updated = await guarded({ try await api.setSorter(enabled: enabled, archiveNoise: archiveNoise) }) {
            sorter = updated
            await refreshAll()
        }
    }

    func rotateAgentToken() async -> String? {
        let t = await guarded { try await api.rotateAgentToken() }
        if t != nil, let me = await guarded({ try await api.me() }) { account = me }
        return t
    }
}
