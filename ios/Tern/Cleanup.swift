import SwiftUI

// Clean Up: the senders whose mail you never open or often skip, as the server counts them in Gmail, and what to
// do about each. Shared by the Mac and the phone.

/// Someone whose list mail you skip at least half the time, or that you've already decided about.
nonisolated struct CleanupSender: Codable, Identifiable, Hashable {
    /// What you decided. Raw, so a decision a newer server knows doesn't stop the list from loading.
    enum Decision: String { case keep, archive, unsubscribed }

    var email: String
    var name: String
    /// Their emails in the last six months, and how many of those you never opened.
    var received: Int
    var unopened: Int
    /// Tern can ask them to stop. Otherwise their mail can only be archived as it comes.
    var canUnsubscribe: Bool
    /// Where to unsubscribe by hand.
    var page: String?
    var decision: String?
    /// How many of their emails Clean Up has archived.
    var archived: Int
    var stillSending: Bool

    var id: String { email }
    var title: String { name.isEmpty ? email : name }
    var neverOpened: Bool { received == unopened }
    var choice: Decision? { decision.flatMap(Decision.init) }
    var pageURL: URL? { page.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil } }

    var opened: String {
        neverOpened ? "None of \(received) opened" : "\(received - unopened) of \(received) opened"
    }

    /// How it stands with one you've decided about.
    var outcome: String {
        switch choice {
        case .unsubscribed:
            if stillSending { return "Still sending, so Tern archives it (\(archived.formatted()))" }
            return archived > 0 ? "Unsubscribed, \(archived.formatted()) archived" : "Unsubscribed"
        case .archive: return archived > 0 ? "Auto-archived, \(archived.formatted()) so far" : "Auto-archived"
        case .keep, nil: return "Kept"
        }
    }
}

nonisolated struct Cleanup: Codable, Hashable {
    /// New mail from senders you never open skips the inbox without asking.
    var auto: Bool
    /// The server hasn't been through every sender yet.
    var looking: Bool
    var suggestions: [CleanupSender]
    var decided: [CleanupSender]
}

/// A sender's emails, the latest first.
nonisolated struct CleanupMail: Decodable {
    let threads: [ThreadSummary]
    /// The ids of those Tern would leave in the inbox.
    let spared: [String]
}

nonisolated struct CleanupResult: Decodable {
    /// What Undo takes back. Empty after unsubscribing, which can't be.
    let actionIds: [Int]
    let cleanup: Cleanup
}

extension AppModel {
    /// What the Mac's sidebar and ⌘K call it. It's a sheet, not a list of mail.
    static let cleanupPlace = "tern:cleanup"

    /// There are more senders to clean up after than when you last closed the line that says so.
    var offersCleanup: Bool { (cleanupCount ?? 0) > cleanupClosed }

    func loadCleanup() async {
        cleanupProblem = nil
        await guarded {
            do {
                take(try await api.cleanup())
            } catch {
                if !Task.isCancelled { cleanupProblem = error.localizedDescription }
                throw error
            }
        }
    }

    func setCleanup(auto: Bool) async {
        if let answer = await guarded({ try await api.setCleanup(auto: auto) }) { take(answer) }
        await refreshAll(quietly: true)
    }

    /// Decides about one sender. Unsubscribing asks them to stop, and like sending it only happens when you press it.
    func decide(_ sender: CleanupSender, _ decision: CleanupSender.Decision) async throws {
        do {
            let result = try await api.decide(sender.email, decision.rawValue)
            cleanupUndo[sender.email] = result.actionIds.isEmpty ? nil : result.actionIds
            take(result.cleanup)
        } catch let error as APIError where error.status == 401 {
            clearSession()
        }
    }

    /// Takes a decision back, along with what it archived if that was just now.
    func undecide(_ sender: CleanupSender) async {
        if let ids = cleanupUndo.removeValue(forKey: sender.email) {
            await undo(ids)
        } else {
            await guarded { try await api.decide(sender.email, nil) }
        }
        await loadCleanup()
    }

    private func take(_ answer: Cleanup) {
        if cleanup != answer { withAnimation(cleanup == nil ? nil : Motion.move) { cleanup = answer } }
        if cleanupCount != answer.suggestions.count { cleanupCount = answer.suggestions.count }
    }
}

struct CleanupView: View {
    @Environment(AppModel.self) private var model
    @State private var desk = CleanupDesk()
    @State private var confirmAll = false
    /// Whose emails are showing.
    @State private var opened: CleanupSender?

    private static let alsoArchives = "Auto-archive keeps their mail out of your inbox and tells them nothing. Unsubscribe also asks them to stop. Both archive what they have in your inbox now."

    var body: some View {
        Form {
            if let cleanup = model.cleanup {
                let never = cleanup.suggestions.filter(\.neverOpened)
                let skipped = cleanup.suggestions.filter { !$0.neverOpened }
                Section {
                    Toggle(isOn: Binding(get: { cleanup.auto }, set: { on in Task { await model.setCleanup(auto: on) } })) {
                        Text("Clean up by itself")
                        Text("New mail from senders you never open skips the inbox. Undo it in Review. Receipts, trips and starred mail always stay.")
                    }
                }
                if cleanup.looking || cleanup.suggestions.isEmpty {
                    Section {
                        if cleanup.looking {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("Going through who emails you. This takes a while the first time.")
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(cleanup.decided.isEmpty ? "Nothing to clean up. Senders you never open show up here." : "All clean.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !never.isEmpty {
                    Section {
                        ForEach(never) { row($0) }
                    } header: {
                        HStack {
                            Text("You never open")
                            Spacer()
                            if let progress = desk.progress {
                                Text("\(progress.done) of \(progress.of)")
                                    .monospacedDigit()
                            } else if never.count > 1 {
                                Button("Unsubscribe from All") { confirmAll = true }
                                    .font(.subheadline.weight(.medium))
                                    .buttonStyle(.borderless)
                                    .disabled(!desk.busy.isEmpty)
                                    .confirmationDialog("Unsubscribe from \(never.count) senders?", isPresented: $confirmAll, titleVisibility: .visible) {
                                        Button("Unsubscribe from All", role: .destructive) { Task { await desk.leave(never, model: model) } }
                                    } message: {
                                        Text(warning(never))
                                    }
                            }
                        }
                    } footer: {
                        Text(desk.note ?? "Counted over the last six months.\(skipped.isEmpty ? " \(Self.alsoArchives)" : "")")
                    }
                }
                if !skipped.isEmpty {
                    Section {
                        ForEach(skipped) { row($0) }
                    } header: {
                        Text("You often skip")
                    } footer: {
                        Text(Self.alsoArchives)
                    }
                }
                if !cleanup.decided.isEmpty {
                    Section("Done") {
                        ForEach(cleanup.decided) { row($0) }
                    }
                }
            } else if let problem = model.cleanupProblem {
                LoadProblem(problem: problem) { Task { await load() } }
            } else {
                LoadingIndicator()
                    .frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Clean Up")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await load()
            #if DEBUG
            if debugStartScreen() == "cleaned", let cleanup = model.cleanup {
                // Unsubscribe from All, and one that's taken back.
                await desk.leave(cleanup.suggestions.filter(\.neverOpened), model: model)
                if let skipped = cleanup.suggestions.first(where: { !$0.neverOpened }) {
                    await desk.decide(skipped, .archive, model: model)
                    await model.undecide(skipped)
                }
            }
            if ["sender-mail", "sender-email"].contains(debugStartScreen()) { opened = model.cleanup?.suggestions.first }
            #endif
            // The first look takes the server a few rounds.
            while !Task.isCancelled, model.cleanup?.looking == true {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                if desk.busy.isEmpty { await load() }
            }
        }
        .modifier(CleanupRefusal(desk: desk, shown: opened == nil))
        .navigationDestination(item: $opened) { CleanupMailView(opened: $0, desk: desk) }
    }

    private func load() async { await model.loadCleanup() }

    private func row(_ sender: CleanupSender) -> some View {
        CleanupRow(sender: sender, desk: desk) { opened = sender }
    }

    private func warning(_ senders: [CleanupSender]) -> String {
        let not = senders.filter { !$0.canUnsubscribe }.count
        let rest = not == 0 ? "" : not == 1 ? " One of them can't be left from an app, so its mail will be auto-archived instead." : " \(not) of them can't be left from an app, so their mail will be auto-archived instead."
        return "Tern asks each one to stop. To get their mail again, you'd have to sign up again.\(rest)"
    }
}

/// What's being decided, shared by the list and a sender's own page.
@Observable
private final class CleanupDesk {
    /// The senders being asked right now.
    var busy: Set<String> = []
    /// How far it is through all of them.
    var progress: (done: Int, of: Int)?
    /// The one that didn't take it, and why.
    var refused: (sender: CleanupSender, why: String)?
    /// How the last "all" went, when some couldn't be left.
    var note: String?

    func decide(_ sender: CleanupSender, _ decision: CleanupSender.Decision, model: AppModel) async {
        busy.insert(sender.id)
        defer { busy.remove(sender.id) }
        note = nil
        do {
            try await model.decide(sender, decision)
        } catch {
            if decision == .unsubscribed, (error as? APIError)?.status == 409 {
                refused = (sender, error.localizedDescription)
            } else {
                note = error.localizedDescription
            }
            return
        }
        // Their mail has left the inbox.
        if decision != .keep { await model.refreshAll(quietly: true) }
    }

    /// Leaves each list, one after another. One that doesn't take it has its mail skip the inbox.
    func leave(_ senders: [CleanupSender], model: AppModel) async {
        note = nil
        var skipped = 0
        defer { progress = nil }
        for (i, sender) in senders.enumerated() {
            progress = (i, senders.count)
            busy.insert(sender.id)
            defer { busy.remove(sender.id) }
            do {
                do {
                    try await model.decide(sender, sender.canUnsubscribe ? .unsubscribed : .archive)
                } catch let error as APIError where error.status == 409 && sender.canUnsubscribe {
                    try await model.decide(sender, .archive)
                    skipped += 1
                }
            } catch {
                note = "Stopped after \(i) of \(senders.count): \(error.localizedDescription)"
                break
            }
        }
        if skipped > 0, note == nil {
            note = "\(skipped) didn't accept the unsubscribe, so \(skipped == 1 ? "its" : "their") mail is auto-archived instead."
        }
        await model.refreshAll(quietly: true)
    }
}

private struct CleanupRefusal: ViewModifier {
    @Environment(AppModel.self) private var model
    let desk: CleanupDesk
    /// Only the page on screen asks.
    let shown: Bool

    func body(content: Content) -> some View {
        content.alert("Couldn't unsubscribe", isPresented: Binding(get: { shown && desk.refused != nil }, set: { if !$0 { desk.refused = nil } }), presenting: desk.refused) { refused in
            Button("Auto-archive") { Task { await desk.decide(refused.sender, .archive, model: model) } }
            Button("Cancel", role: .cancel) {}
        } message: { refused in
            Text(refused.why)
        }
    }
}

/// A sender, and what to do about their mail.
private struct CleanupRow: View {
    @Environment(AppModel.self) private var model
    let sender: CleanupSender
    let desk: CleanupDesk
    /// Shows their emails. Nil where they already are.
    var open: (() -> Void)?

    /// The Mac has room for the buttons beside everything. On the phone they'd cut the address off, so it
    /// gets the whole width there, and more lines if it needs them.
    var body: some View {
        Group {
            #if os(iOS)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    name
                    Spacer(minLength: 0)
                    chevron
                }
                address
                about
                page
                HStack(spacing: 12) {
                    Spacer(minLength: 0)
                    buttons
                }
                .padding(.top, 4)
            }
            #else
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    name
                    about
                    address
                    page
                }
                Spacer(minLength: 4)
                buttons
                chevron
            }
            #endif
        }
        .contentShape(.rect)
        .onTapGesture { open?() }
    }

    @ViewBuilder
    private var name: some View {
        let title = Text(sender.title)
            .fontWeight(.medium)
            .lineLimit(2)
        if let open {
            Button(action: open) { title }
                .buttonStyle(.plain)
                .accessibilityHint("Shows their emails")
        } else {
            title
        }
    }

    @ViewBuilder
    private var chevron: some View {
        if open != nil {
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    private var about: some View {
        Text(sender.choice == nil ? sender.opened : sender.outcome)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var address: some View {
        if sender.title != sender.email {
            Text(sender.email)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var page: some View {
        if !sender.canUnsubscribe, sender.choice != .keep, let page = sender.pageURL {
            Link("Unsubscribe on their page", destination: page)
                .font(.footnote)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if desk.busy.contains(sender.id) {
            ProgressView().controlSize(.small)
        } else {
            Group {
                switch sender.choice {
                case nil:
                    Button("Keep") { decide(.keep) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Keep \(sender.title)")
                    Button("Auto-archive") { decide(.archive) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Auto-archive mail from \(sender.title)")
                    if sender.canUnsubscribe {
                        Button("Unsubscribe") { decide(.unsubscribed) }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Unsubscribe from \(sender.title)")
                    }
                case .unsubscribed:
                    // Nothing takes back what they were told, only what Tern does with their mail.
                    Button("Stop Archiving") { decide(.keep) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Let mail from \(sender.title) into the inbox")
                case .keep, .archive:
                    Button("Undo") { Task { await model.undecide(sender) } }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Undo for \(sender.title)")
                }
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(desk.progress != nil)
        }
    }

    private func decide(_ decision: CleanupSender.Decision) {
        Task { await desk.decide(sender, decision, model: model) }
    }
}

/// A sender's emails, to see what you'd be hiding before you decide.
private struct CleanupMailView: View {
    @Environment(AppModel.self) private var model
    let opened: CleanupSender
    let desk: CleanupDesk
    @State private var mail: CleanupMail?
    @State private var problem: String?
    @State private var reading: ThreadSummary?

    var body: some View {
        // As it stands now, since deciding here changes it.
        let sender = model.cleanup.flatMap { all in (all.suggestions + all.decided).first { $0.id == opened.id } } ?? opened
        Form {
            Section {
                CleanupRow(sender: sender, desk: desk)
            } footer: {
                if let note = desk.note {
                    Text(note)
                } else if sender.choice == nil {
                    Text("Auto-archive or Unsubscribe, and mail like this skips your inbox. You'd still find it in All mail.")
                }
            }
            if let mail {
                Section {
                    if mail.threads.isEmpty {
                        Text("Nothing from them in the last six months.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(mail.threads) { row($0, stays: mail.spared.contains($0.id)) }
                } header: {
                    Text(mail.threads.count < sender.received ? "\(mail.threads.count) of \(sender.received.formatted()) emails" : "Their emails")
                } footer: {
                    if !mail.threads.isEmpty { Text("A dot means you haven't opened it. Reading one here doesn't count as opening it.") }
                }
            } else if let problem {
                LoadProblem(problem: problem) { Task { await load() } }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(sender.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $reading) { CleanupEmailView(thread: $0) }
        .modifier(CleanupRefusal(desk: desk, shown: true))
        .task {
            if mail == nil { await load() }
            if debugStartScreen() == "sender-email" { reading = mail?.threads.first }
        }
    }

    private func row(_ thread: ThreadSummary, stays: Bool) -> some View {
        Button { reading = thread } label: {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(thread.unread ? Color.accentColor : .clear)
                    .frame(width: 8, height: 8)
                    .padding(.top, 5)
                    .accessibilityLabel("Not opened")
                    .accessibilityHidden(!thread.unread)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                            .font(.subheadline.weight(thread.unread ? .semibold : .regular))
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Text(Fmt.short(thread.lastMessageAt))
                            .font(.caption)
                            .fixedSize()
                            .foregroundStyle(.secondary)
                    }
                    Text(thread.snippet)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    if stays {
                        // Not a Label, which a form sets apart like a row's icon.
                        HStack(spacing: 4) {
                            Image(systemName: "tray")
                                .accessibilityHidden(true)
                            Text("Would stay in your inbox")
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func load() async {
        problem = nil
        do {
            mail = try await model.api.cleanupMail(from: opened.email)
        } catch let error as APIError where error.status == 401 {
            model.clearSession()
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}

/// One of those emails, only to read. It isn't marked as read, which Clean Up counts by.
private struct CleanupEmailView: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary
    @State private var detail: ThreadDetail?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .font(.title2.bold())
                if let detail {
                    ForEach(detail.messages) { message in
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(message.sender)
                                    .font(.subheadline.weight(.semibold))
                                Text(Fmt.long(message.date))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            MessageBodyView(message: message)
                            AttachmentList(message: message)
                        }
                    }
                } else if let problem {
                    LoadProblem(problem: problem) { Task { await load() } }
                } else {
                    LoadingIndicator()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .navigationTitle(thread.sender)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { if detail == nil { await load() } }
    }

    private func load() async {
        problem = nil
        do {
            detail = try await model.detail(thread.id)
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }
}

/// Above the inbox while `AppModel.offersCleanup`.
struct CleanupHint: View {
    @Environment(AppModel.self) private var model
    let open: () -> Void

    var body: some View {
        let count = model.cleanupCount ?? 0
        HStack(spacing: 10) {
            Image(systemName: "archivebox")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("You often skip mail from \(count == 1 ? "1 sender" : "\(count.formatted()) senders")")
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            Button("Clean Up", action: open)
                .buttonStyle(.borderless)
                .fontWeight(.medium)
                .fixedSize()
            Button { withAnimation(Motion.move) { model.cleanupClosed = count } } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(4)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Close")
        }
        .font(.footnote)
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }
}
