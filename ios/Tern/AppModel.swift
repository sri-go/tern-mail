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
    /// The message this bar is about, while the server holds it. Undo stops the send and opens it again.
    var heldDraft: Int?

    var canUndo: Bool { pending || !actionIds.isEmpty || heldDraft != nil }
}

@Observable
final class AppModel {
    static let defaultServer = "https://tern-mail.sri-gowda.workers.dev"

    var serverURL: String = UserDefaults.standard.string(forKey: "serverURL") ?? AppModel.defaultServer {
        didSet { UserDefaults.standard.set(serverURL, forKey: "serverURL") }
    }
    private(set) var token: String? = Keychain.read("session")

    var account: AccountStatus?
    var sections: [MailSection] = []
    var mailbox = "inbox"
    /// The split inbox's tabs, with "other" last. Empty when the person has no splits.
    var splits: [SplitTab] = []
    /// The chosen tab's id; falls back to the first tab when it's gone.
    var split = ""
    var threads: [ThreadSummary] = []
    /// Each split's last list, so switching tabs shows mail at once while the fresh list loads.
    @ObservationIgnored private var splitLists: [String: [ThreadSummary]] = [:]
    /// Threads' full contents, so opening one shows it at once; each open still fetches it fresh.
    @ObservationIgnored private var details: [String: ThreadDetail] = [:]
    /// When each held thread was last stored or read, so the cache drops the least recent first.
    @ObservationIgnored private var detailUse: [String: Int] = [:]
    @ObservationIgnored private var detailClock = 0
    private static let detailLimit = 150
    var loading = false
    var drafts: [Draft] = []
    /// Messages the server is holding, for Undo Send or until their Send Later time.
    var scheduled: [Draft] = []
    /// A message just taken back, for the window to open in the composer.
    var reopened: ComposeContext?
    var undoSend: UndoSendSetting?
    var agentActions: [ActionRecord] = []
    var toast: Toast?
    var lastError: String?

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
    /// What the list asks the server for: the chosen tab inside the inbox, else the mailbox itself.
    var listMailbox: String { splitsOn ? "split:\(activeSplit)" : mailbox }

    /// A user label's name, for the chips on each row.
    func labelName(_ id: String) -> String? {
        sections.first { $0.id == "label:\(id)" }?.name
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
        splitLists = [:]
        details = [:]
        sections = []
        splits = []
        drafts = []
        scheduled = []
        reopened = nil
        agentActions = []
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
            lastError = error.localizedDescription
            return nil
        }
    }

    // ---------- loading ----------

    /// Reloads everything. `quietly` skips the loading indicator, for background refreshes.
    func refreshAll(quietly: Bool = false) async {
        if !quietly { loading = true }
        defer { if !quietly { loading = false } }
        let api = self.api
        // The tabs decide which list to load, so they come first.
        if let tabs = await guarded({ try await api.splits() }) { splits = tabs }
        let box = listMailbox
        await guarded {
            async let me = api.me()
            async let secs = api.sections()
            async let list = api.threads(mailbox: box)
            async let pending = api.drafts()
            let (m, s, l, d) = try await (me, secs, list, pending)
            account = m
            sections = s
            if listMailbox == box { threads = l }
            drafts = d
        }
        await preloadSplits()
    }

    /// Loads the tabs you aren't on, so moving to one is instant.
    private func preloadSplits() async {
        guard splitsOn else { return }
        let api = self.api
        let others = splits.map { "split:\($0.id)" }.filter { $0 != listMailbox }
        await withTaskGroup(of: (String, [ThreadSummary]?).self) { group in
            for box in others { group.addTask { (box, try? await api.threads(mailbox: box)) } }
            for await (box, list) in group { if let list { splitLists[box] = list } }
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
        guard let seen = seenChange, changed.syncedAt > seen.syncedAt || changed.actedAt > seen.actedAt else { return }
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
        if let list = await guarded({ try await api.threads(mailbox: box) }), listMailbox == box {
            if animated { withAnimation(.snappy) { threads = list } } else { threads = list }
        }
    }

    func refreshSections() async {
        let api = self.api
        await guarded {
            async let secs = api.sections()
            async let tabs = api.splits()
            let (s, t) = try await (secs, tabs)
            sections = s
            splits = t
        }
    }

    func select(split id: String) async {
        guard id != activeSplit else { return }
        splitLists[listMailbox] = threads
        withAnimation(.snappy) { split = id }
        // Swap the whole list in one step: rows sliding from one tab's mail into another's reads as noise.
        let cached = splitLists[listMailbox]
        if let cached { threads = cached }
        await reloadThreads(animated: cached != nil)
    }

    /// Saves the splits and reloads the inbox. Returns the server's complaint if it refused them.
    func saveSplits(_ drafts: [SplitDraft]) async -> String? {
        do {
            let tabs = try await api.saveSplits(drafts)
            withAnimation(.snappy) { splits = tabs }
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
        mailbox = id
        await reloadThreads()
    }

    /// Results from the server's own copy of the mail, for showing while the person types. Nil if
    /// it failed or the person typed on; the full search that follows reports any real error.
    func quickSearch(_ query: String) async -> [ThreadSummary]? {
        try? await api.threads(mailbox: "all", query: query, localOnly: true)
    }

    func search(_ query: String) async -> [ThreadSummary] {
        await guarded { try await api.threads(mailbox: "all", query: query) } ?? []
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

    // ---------- changing mail ----------

    /// Changes a thread at once on screen, then on the server, and offers Undo. Returns the
    /// logged change, so a caller acting on several threads can offer one Undo for them all.
    @discardableResult
    func perform(_ action: ThreadAction, on thread: ThreadSummary, quiet: Bool = false) async -> Int? {
        // The bar goes up with the change itself, not a round trip later.
        let pending = quiet ? nil : showPending(action.doneText)
        let before = threads
        let next = Self.predicted(thread, action)
        withAnimation(.snappy) {
            if let i = threads.firstIndex(where: { $0.id == thread.id }) {
                if Self.belongs(next, in: mailbox) { threads[i] = next } else { threads.remove(at: i) }
            }
        }
        do {
            let result = try await api.act(thread.id, action)
            if let updated = result.thread, let i = threads.firstIndex(where: { $0.id == updated.id }) {
                threads[i] = updated
            }
            if let pending { await resolve(pending, actionIds: result.actionId.map { [$0] } ?? []) }
            await refreshSections()
            await absorbOwnChange()
            return result.actionId
        } catch {
            withAnimation(.snappy) { threads = before }
            show(error.localizedDescription, actionId: nil)
            return nil
        }
    }

    func undo(_ actionId: Int) async {
        await undo([actionId])
    }

    /// Reverses several changes, newest first, then reloads once.
    func undo(_ actionIds: [Int]) async {
        toast = nil
        var undone = false
        for id in actionIds.reversed() {
            if await guarded({ try await api.undo(id) }) != nil { undone = true }
        }
        if undone {
            await reloadThreads()
            await refreshSections()
            await loadReview()
            await absorbOwnChange()
        }
    }

    func show(_ text: String, actionId: Int?) {
        show(text, actionIds: actionId.map { [$0] } ?? [])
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
        if let held = t.heldDraft {
            await takeBack(held)
        } else if !t.actionIds.isEmpty {
            await undo(t.actionIds)
        } else if t.pending {
            toast?.undoAsked = true
        }
    }

    /// Shows the bar for a message the server is holding, with Undo for as long as it's up.
    func show(_ text: String, heldDraft: Int, seconds: Double) {
        show(text, actionIds: [], heldDraft: heldDraft, seconds: seconds)
    }

    @discardableResult
    func show(_ text: String, actionIds: [Int], pending: Bool = false, heldDraft: Int? = nil, seconds: Double = 5) -> UUID {
        let t = Toast(text: text, actionIds: actionIds, pending: pending, heldDraft: heldDraft)
        withAnimation(.snappy) { toast = t }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            // An Undo waiting on the server keeps the bar until it's done.
            if toast?.id == t.id, toast?.undoAsked != true { withAnimation(.snappy) { toast = nil } }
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
            scheduled = later
            drafts = ds
            agentActions = acts
        }
    }

    func discardDraft(_ id: Int) async {
        withAnimation(.snappy) { drafts.removeAll { $0.id == id } }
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
