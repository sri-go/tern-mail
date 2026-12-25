import SwiftUI

// Working without a connection: what you do is shown at once, kept on this device, and sent to the
// server in order once it answers again. The mail itself is in OfflineStore.

/// Everything done here that the server doesn't know about yet. It's saved to disk, so new fields have
/// to be optional: a file that no longer reads would lose someone's email.
nonisolated struct Waiting: Codable, Equatable {
    /// The server and account it's for. It never goes out from any other.
    var owner: String?
    var changes: [WaitingChange] = []
    var emails: [WaitingEmail] = []

    var isEmpty: Bool { changes.isEmpty && emails.isEmpty }
}

nonisolated struct WaitingChange: Codable, Equatable, Identifiable {
    enum Step: Codable, Equatable {
        case act(ThreadAction)
        /// Undoes a change the server already made.
        case undo(Int)
        case discardDraft(Int)
    }

    var id = UUID()
    var at: Date
    var step: Step
    /// The thread as it was before the change.
    var thread: ThreadSummary?
    /// How often the server has answered with a fault of its own.
    var tries = 0

    /// What it does to its thread.
    var action: ThreadAction? {
        if case .act(let action) = step { return action }
        return nil
    }
}

/// An email written here, to save as a draft or to send.
nonisolated struct WaitingEmail: Codable, Equatable, Identifiable {
    /// The same as its composer's.
    var id = UUID()
    var writtenAt = Date.now
    var threadId: String?
    var forwardOf: String?
    /// The email it answers, when you picked one.
    var answering: String?
    /// Set once the server has it as a draft.
    var draftId: Int?
    var to = ""
    var cc = ""
    var bcc = ""
    var subject = ""
    var content = RichText()
    var signature = true
    /// Files already on the draft, and those of a forwarded email that still have to be copied to it.
    var files: [DraftAttachment] = []
    var filesToCopy: [MailAttachment] = []
    /// Whether you pressed Send. If not, it only becomes a draft.
    var sending = false
    var sendAt: Date?
    /// Why the server refused it. Then it waits for you instead of trying again.
    var problem: String?
    var tries = 0

    var recipients: String { Recipients.line(to: to, cc: cc, bcc: bcc) ?? "No recipient yet" }

    /// Whether this draft is this email, saved by a try whose answer never arrived.
    func matches(_ draft: Draft) -> Bool {
        draft.isMine && draft.threadId == threadId && draft.forwardOfMessageId == forwardOf && draft.to == to && draft.cc == cc
            && (draft.bcc ?? "") == bcc && draft.subject == subject && draft.body == content.text
    }
}

extension WaitingEmail {
    init(sending draft: Draft, at: Date?) {
        self.init(threadId: draft.threadId, forwardOf: draft.forwardOfMessageId, draftId: draft.id, to: draft.to, cc: draft.cc, bcc: draft.bcc ?? "",
                  subject: draft.subject, content: draft.content, signature: draft.signature ?? true, files: draft.attachments ?? [], sending: true, sendAt: at)
    }
}

extension ComposeContext {
    init(_ email: WaitingEmail) {
        self.init(threadId: email.threadId, draftId: email.draftId, forwardOf: email.forwardOf, answering: email.answering, to: email.to, cc: email.cc, bcc: email.bcc,
                  subject: email.subject, body: email.content.text, marks: email.content.marks, signature: email.signature, files: email.files,
                  filesToCopy: email.filesToCopy, id: email.id, unsaved: true)
    }
}

// ---------- the mail on this device ----------

extension AppModel {
    /// Who the mail on screen belongs to.
    private var owner: String? { email.map { "\(serverURL) \($0)" } }

    /// Shows the mail as it was when Tern last ran, before the server has said anything.
    func restore() {
        if let kept = store.waiting() { waiting = kept }
        guard signedIn, let saved = store.savedMail(), saved.server == serverURL else { return }
        account = saved.account
        sections = saved.sections
        splits = saved.splits
        labels = saved.labels
        lists = saved.lists.rows
        accept(drafts: saved.drafts)
        scheduled = saved.scheduled
        agentActions = saved.agentActions
        signature = saved.signature
        packages = saved.packages ?? []
        bookings = saved.bookings ?? []
        cleanupCount = saved.cleanup
        threads = shown(lists[listMailbox] ?? [], in: listMailbox)
        // Another build may know of more than the one that saved this, so it asks for everything once.
        guard saved.build == OfflineStore.build else { return }
        if waiting.isEmpty { homeVersion = saved.version }
        recentVersion = saved.recentVersion
    }

    /// Writes what's on screen to disk shortly, once for several changes in a row.
    func saveSoon() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, signedIn else { return }
            await store.save(SavedMail(
                server: serverURL, account: account, sections: sections, splits: splits, labels: labels, lists: SavedLists(rows: lists), drafts: drafts,
                scheduled: scheduled, agentActions: agentActions, signature: signature, packages: packages, bookings: bookings, cleanup: cleanupCount, build: OfflineStore.build, version: homeVersion, recentVersion: recentVersion
            ))
        }
    }

    /// Copies the last 30 days of mail to this device, newest first, and only what it doesn't have yet.
    /// It goes a few emails at a time, behind whatever you're doing.
    func keepRecentMail() async {
        let connection = Connection.shared
        guard signedIn, recentMailDue, !keepingMail, !connection.offline, !connection.sparing, Date.now.timeIntervalSince(recentMailAt) > 300 else { return }
        keepingMail = true
        defer { keepingMail = false }
        recentMailAt = .now
        recentMailDue = false
        let api = self.api, store = self.store
        do {
            // It has the lists that can hold older mail too, as each of those should open without a connection.
            guard let answer = try await api.recent(days: Int(OfflineStore.days), unless: recentVersion), signedIn else { return }
            let recent = answer.value
            let rows = Dictionary(recent.threads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let cutoff = Double(Date.now.addingTimeInterval(-OfflineStore.days * 86400).serverMillis)
            var kept = recent.lists.mapValues { ids in ids.compactMap { rows[$0] } }
            kept["all"] = Array(recent.threads.prefix(100).prefix { $0.lastMessageAt >= cutoff })
            // The one that's open, and those that come with everything else, are newer.
            let current = homeVersion?.lists ?? []
            kept = kept.filter { $0.key != listMailbox && !current.contains($0.key) }
            apart { lists.merge(kept) { _, new in new } }
            saveSoon()
            // The top of every list as well, however old.
            var seen: Set<String> = []
            let wanted = (recent.threads + lists.values.joined()).filter { seen.insert($0.id).inserted }
            let missing = await store.missing(from: wanted)
            var next = missing.prefix(connection.metered ? 60 : missing.count).makeIterator()
            var failed = 0
            await withTaskGroup(of: (ThreadDetail, ThreadSummary)?.self) { group in
                func fetchNext() {
                    guard signedIn, !connection.offline, let row = next.next() else { return }
                    group.addTask(priority: .utility) { (try? await api.thread(row.id)).map { ($0, row) } }
                }
                for _ in 0..<3 { fetchNext() }
                while let fetched = await group.next() {
                    if let (detail, row) = fetched { await store.keep(detail, row: row) } else { failed += 1 }
                    fetchNext()
                }
            }
            if connection.offline || next.next() != nil { recentMailDue = true }
            guard signedIn else { return }
            await store.prune(keeping: seen)
            // So you can write to people without a connection as well.
            if await store.contacts().isEmpty { await loadWritingHelp() }
            // Next time, only if there's something new. One that failed to download is tried again then.
            guard !recentMailDue, failed == 0 else { return }
            recentVersion = answer.version
            saveSoon()
        } catch {
            recentMailDue = true
            recentMailAt = .distantPast
        }
    }
}

// ---------- what waits for a connection ----------

extension AppModel {
    /// The emails waiting here, except one that's open in a composer.
    var waitingEmails: [WaitingEmail] { waiting.emails.filter { !writing.contains($0.id) } }

    /// How much you've done that the server hasn't heard. Opening an email marks it read, which isn't worth a mention.
    var waitingCount: Int {
        waiting.changes.filter { $0.step != .act(.read) }.count + waitingEmails.filter(\.sending).count
    }

    @discardableResult
    func wait(_ step: WaitingChange.Step, on thread: ThreadSummary? = nil, at: Date = .now) -> UUID {
        let change = WaitingChange(at: at, step: step, thread: thread)
        if waiting.isEmpty { waiting.owner = owner }
        // Several can be refused out of order, and undoing Done before doing it would do it.
        waiting.changes.insert(change, at: waiting.changes.lastIndex(where: { $0.at <= at }).map { $0 + 1 } ?? 0)
        return change.id
    }

    /// Keeps an email on this device until the server can have it.
    func wait(for email: WaitingEmail) {
        if waiting.isEmpty { waiting.owner = owner }
        if let i = waiting.emails.firstIndex(where: { $0.id == email.id }) { waiting.emails[i] = email } else { waiting.emails.append(email) }
    }

    /// Send, without a connection: it goes out when there is one.
    func queue(_ email: WaitingEmail) {
        wait(for: email)
        writing.remove(email.id)
        if let id = email.draftId { withAnimation(Motion.move) { drafts.removeAll { $0.id == id } } }
        show("You're offline. It sends once you're back.", unsent: email.id)
    }

    /// The server has this email as a draft now.
    func saved(_ id: UUID, as draftId: Int) {
        guard let i = waiting.emails.firstIndex(where: { $0.id == id }) else { return }
        waiting.emails[i].draftId = draftId
        if !waiting.emails[i].sending, waiting.emails[i].filesToCopy.isEmpty { waiting.emails.remove(at: i) }
    }

    /// Files of a forwarded email have been copied to its draft, and these are left.
    func filed(_ id: UUID, files: [DraftAttachment], left: [MailAttachment]) {
        guard let i = waiting.emails.firstIndex(where: { $0.id == id }) else { return }
        waiting.emails[i].files = files
        waiting.emails[i].filesToCopy = left
        if !waiting.emails[i].sending, left.isEmpty { waiting.emails.remove(at: i) }
    }

    func dropWaiting(_ id: UUID) {
        writing.remove(id)
        if waiting.emails.contains(where: { $0.id == id }) { withAnimation(Motion.move) { waiting.emails.removeAll { $0.id == id } } }
    }

    /// Undo on the bar, or Edit on a waiting email: it no longer goes out by itself, and opens to write.
    /// Once it's on its way it's too late for that, and Undo Send takes over.
    func takeBack(waiting id: UUID) {
        guard delivering != id, let i = waiting.emails.firstIndex(where: { $0.id == id }) else { return }
        waiting.emails[i].sending = false
        waiting.emails[i].sendAt = nil
        waiting.emails[i].problem = nil
        writing.insert(id)
        reopened = ComposeContext(waiting.emails[i])
    }

    func discard(_ email: WaitingEmail) async {
        guard delivering != email.id else { return }
        dropWaiting(email.id)
        if let id = email.draftId { await discardDraft(id) }
    }

    /// Sends the server everything that waited, in the order you did it.
    func sendWaiting() async {
        guard signedIn, !sendingWaiting, !waiting.isEmpty, !Connection.shared.offline, let owner else { return }
        guard waiting.owner == nil || waiting.owner == owner else {
            waiting = Waiting()
            return
        }
        sendingWaiting = true
        defer { sendingWaiting = false }
        var tried: Set<UUID> = []
        /// Threads with a change that has to come before the rest.
        var blocked: Set<String> = []
        var arrived = false

        while let change = waiting.changes.first(where: { !tried.contains($0.id) }) {
            tried.insert(change.id)
            if let thread = change.thread, blocked.contains(thread.id) { continue }
            do {
                let actionId = try await carryOut(change)
                arrived = true
                if waiting.changes.contains(where: { $0.id == change.id }) {
                    waiting.changes.removeAll { $0.id == change.id }
                    // The bar may still be offering to undo it.
                    if toast?.waiting.contains(change.id) == true {
                        toast?.waiting.removeAll { $0 == change.id }
                        if let actionId { toast?.actionIds.append(actionId) }
                    }
                } else if let actionId {
                    // Undone while it was on its way.
                    wait(.undo(actionId))
                }
            } catch let error as APIError where error.status >= 500 {
                if let thread = change.thread { blocked.insert(thread.id) }
                guard let i = waiting.changes.firstIndex(where: { $0.id == change.id }) else { continue }
                waiting.changes[i].tries += 1
                if waiting.changes[i].tries >= 20 { waiting.changes.remove(at: i) }
            } catch let error as APIError where error.status >= 400 {
                if error.status == 401 { return clearSession() }
                waiting.changes.removeAll { $0.id == change.id }
                arrived = true
                // The email is gone, or it was undone somewhere else already: nothing left to do.
                if case .act = change.step, error.status != 404 { showProblem(error.localizedDescription) }
            } catch {
                return
            }
        }

        while let email = waitingEmails.first(where: { $0.problem == nil && !tried.contains($0.id) }) {
            tried.insert(email.id)
            delivering = email.id
            defer { delivering = nil }
            do {
                try await deliver(email)
                arrived = true
            } catch let error as APIError where error.status >= 400 {
                if error.status == 401 { return clearSession() }
                guard let i = waiting.emails.firstIndex(where: { $0.id == email.id }) else { continue }
                waiting.emails[i].tries += 1
                if error.status >= 500, waiting.emails[i].tries < 20 { continue }
                if error.status == 404 { waiting.emails[i].draftId = nil }
                waiting.emails[i].problem = error.localizedDescription
                showProblem("“\(email.subject.isEmpty ? "(no subject)" : email.subject)” didn't go: \(error.localizedDescription) It's waiting in Review.")
            } catch {
                return
            }
        }

        if waiting.isEmpty { waiting = Waiting() }
        guard arrived else { return }
        await refreshAll(quietly: true)
    }

    /// Makes one change on the server. Returns the id that undoes it.
    private func carryOut(_ change: WaitingChange) async throws -> Int? {
        switch change.step {
        case .undo(let id):
            try await api.undo(id)
            return nil
        case .discardDraft(let id):
            try await api.discardDraft(id)
            return nil
        case .act(let action):
            guard let thread = change.thread else { return nil }
            switch action {
            // It would be back by now anyway.
            case .snooze(let until) where until <= .now: return nil
            case .archive, .read, .snooze:
                // New mail since you did this is mail you haven't seen, so it isn't put away with the rest.
                let now = try await latestDetail(thread.id)
                if now.messages.count > thread.messageCount { return nil }
            default: break
            }
            let result = try await api.act(thread.id, action)
            commit(result.thread ?? Self.predicted(thread, action))
            return result.actionId
        }
    }

    /// Saves a waiting email as a draft, and sends it if you had pressed Send. Trying again is safe:
    /// a draft goes out once, and the server says when it's gone already.
    private func deliver(_ waited: WaitingEmail) async throws {
        var email = waited
        if email.draftId == nil {
            email.draftId = try await api.drafts().first(where: email.matches)?.id
        }
        if let id = email.draftId {
            let draft = try await api.draft(id)
            // The server tried to send it and isn't sure it didn't go out. Sending it again is up to you.
            if email.sending, let problem = draft.sendError {
                dropWaiting(email.id)
                return showProblem(problem)
            }
            guard draft.status == "pending", draft.sendAt == nil else {
                dropWaiting(email.id)
                if draft.status == "sent" { show("Sent", actionId: nil) }
                if draft.status == "discarded", email.sending { showProblem("“\(email.subject)” was discarded on another device, so it wasn't sent.") }
                return
            }
        }
        let writer = DraftWriter(ComposeContext(email), model: self)
        try await writer.upload()
        // Saving takes a plain draft off the list. One to send stays until it has gone, unless you took it back meanwhile.
        guard let now = waiting.emails.first(where: { $0.id == email.id }), now.sending, !writing.contains(now.id), let id = now.draftId else { return }
        try await deliverDraft(id, at: now.sendAt.flatMap { $0 > .now ? $0 : nil })
        dropWaiting(now.id)
    }

    /// Who a reply goes to, worked out here the way the server does it.
    func replyHere(to threadId: String, all: Bool, answering: String? = nil) async -> ComposeContext? {
        guard let me = account?.email.lowercased(), let messages = await keptDetail(threadId)?.messages,
              let last = messages.first(where: { $0.id == answering }) ?? messages.last(where: { $0.fromEmail.lowercased() != me }) ?? messages.last else { return nil }
        let own = last.fromEmail.lowercased() == me
        let sender = last.replyTo.isEmpty ? Contact(name: last.fromName, email: last.fromEmail).address : last.replyTo
        let to = own ? last.to : sender
        var used = Set([me] + Addresses.emails(to))
        let cc = !all ? [] : Addresses.split([last.to, last.cc].filter { !$0.isEmpty }.joined(separator: ", ")).filter { part in
            guard let email = Addresses.emails(part).first else { return false }
            return used.insert(email).inserted
        }.map { $0.trimmingCharacters(in: .whitespaces) }
        let subject = messages[0].subject.trimmingCharacters(in: .whitespaces)
        return ComposeContext(threadId: threadId, to: to, cc: cc.joined(separator: ", "),
                              subject: subject.lowercased().hasPrefix("re:") ? subject : "Re: \(subject)")
    }
}

// ---------- on screen ----------

/// Says that there's no connection, and what will happen once there is, at the top of a list.
struct OfflineNote: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if Connection.shared.showsOffline {
            let count = model.waitingCount
            Label(count == 0 ? "Offline. Showing saved mail." : "Offline. \(count) \(count == 1 ? "change goes" : "changes go") through once you're back.", systemImage: "wifi.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .transition(.opacity)
        }
    }
}

#if os(iOS)
/// The note as a list's first row: in a bar above the list, the phone fades the screen's title behind it.
struct OfflineRow: View {
    var body: some View {
        if Connection.shared.showsOffline {
            OfflineNote()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
    }
}
#endif

/// An email that hasn't left this device, with what you can still do about it.
struct WaitingEmailRow: View {
    @Environment(AppModel.self) private var model
    let email: WaitingEmail

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(email.subject.isEmpty ? "(no subject)" : email.subject)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text(email.recipients)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Label(status, systemImage: email.problem == nil ? "wifi.slash" : "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(email.problem == nil ? Color.accentColor : .red)
            }
            Spacer()
            Menu {
                Button("Edit") { model.takeBack(waiting: email.id) }
                Button("Discard", role: .destructive) { Task { await model.discard(email) } }
            } label: {
                Label("Waiting message options", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
        }
        .padding(.vertical, 4)
    }

    private var status: String {
        if let problem = email.problem { return problem }
        if !email.sending { return "Draft, saved on this device" }
        if let at = email.sendAt, at > .now { return "Sends \(SendLater.time(at))" }
        return "Sends once you're back online"
    }
}

/// Under an email being written: why it isn't in your drafts yet.
struct KeptHereNote: View {
    let writer: DraftWriter

    var body: some View {
        if writer.keptHere {
            Label("Offline. Saved on this device.", systemImage: "wifi.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
