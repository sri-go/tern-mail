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
    /// Tern can ask them to stop. Otherwise their mail can only skip the inbox.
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
        case .archive: return archived > 0 ? "Skips your inbox, \(archived.formatted()) archived" : "Skips your inbox"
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
    /// The senders being asked right now.
    @State private var busy: Set<String> = []
    /// How far it is through all of them.
    @State private var progress: (done: Int, of: Int)?
    @State private var confirmAll = false
    /// The one that didn't take it, and why.
    @State private var refused: (sender: CleanupSender, why: String)?
    /// How the last "all" went, when some couldn't be left.
    @State private var note: String?

    private static let alsoArchives = "Unsubscribe and Skip Inbox also archive what the sender already has in your inbox."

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
                        ForEach(never) { suggestion($0) }
                    } header: {
                        HStack {
                            Text("You never open")
                            Spacer()
                            if let progress {
                                Text("\(progress.done) of \(progress.of)")
                                    .monospacedDigit()
                            } else if never.count > 1 {
                                Button("Unsubscribe from All") { confirmAll = true }
                                    .font(.subheadline.weight(.medium))
                                    .buttonStyle(.borderless)
                                    .disabled(!busy.isEmpty)
                                    .confirmationDialog("Unsubscribe from \(never.count) senders?", isPresented: $confirmAll, titleVisibility: .visible) {
                                        Button("Unsubscribe from All", role: .destructive) { Task { await leave(never) } }
                                    } message: {
                                        Text(warning(never))
                                    }
                            }
                        }
                    } footer: {
                        Text(note ?? "Counted over the last six months.\(skipped.isEmpty ? " \(Self.alsoArchives)" : "")")
                    }
                }
                if !skipped.isEmpty {
                    Section {
                        ForEach(skipped) { suggestion($0) }
                    } header: {
                        Text("You often skip")
                    } footer: {
                        Text(Self.alsoArchives)
                    }
                }
                if !cleanup.decided.isEmpty {
                    Section("Done") {
                        ForEach(cleanup.decided) { decided($0) }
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
                await leave(cleanup.suggestions.filter(\.neverOpened))
                if let skipped = cleanup.suggestions.first(where: { !$0.neverOpened }) {
                    await decide(skipped, .archive)
                    await model.undecide(skipped)
                }
            }
            #endif
            // The first look takes the server a few rounds.
            while !Task.isCancelled, model.cleanup?.looking == true {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                if busy.isEmpty { await load() }
            }
        }
        .alert("Couldn't unsubscribe", isPresented: Binding(get: { refused != nil }, set: { if !$0 { refused = nil } }), presenting: refused) { refused in
            Button("Skip Inbox") { Task { await decide(refused.sender, .archive) } }
            Button("Cancel", role: .cancel) {}
        } message: { refused in
            Text(refused.why)
        }
    }

    private func load() async { await model.loadCleanup() }

    private func suggestion(_ sender: CleanupSender) -> some View {
        row(sender, sender.opened) {
            if busy.contains(sender.id) {
                ProgressView().controlSize(.small)
            } else {
                Group {
                    Button("Keep") { Task { await decide(sender, .keep) } }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Keep \(sender.title)")
                    Button(sender.canUnsubscribe ? "Unsubscribe" : "Skip Inbox") {
                        Task { await decide(sender, sender.canUnsubscribe ? .unsubscribed : .archive) }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(sender.canUnsubscribe ? "Unsubscribe from \(sender.title)" : "Have mail from \(sender.title) skip the inbox")
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(progress != nil)
            }
        }
    }

    private func decided(_ sender: CleanupSender) -> some View {
        row(sender, sender.outcome) {
            Group {
                if sender.choice == .unsubscribed {
                    // Nothing takes back what they were told, only what Tern does with their mail.
                    Button("Stop Archiving") { Task { await decide(sender, .keep) } }
                        .accessibilityLabel("Let mail from \(sender.title) into the inbox")
                } else {
                    Button("Undo") { Task { await model.undecide(sender) } }
                        .accessibilityLabel("Undo for \(sender.title)")
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .fixedSize()
            .disabled(progress != nil || busy.contains(sender.id))
        }
    }

    /// The Mac has room for the buttons beside everything. On the phone they'd cut the address off, so it
    /// gets the whole width there, and more lines if it needs them.
    private func row(_ sender: CleanupSender, _ detail: String, @ViewBuilder buttons: () -> some View) -> some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: 2) {
            name(sender)
            address(sender)
            HStack(spacing: 12) {
                about(detail)
                Spacer(minLength: 4)
                buttons()
            }
            .padding(.top, 4)
            page(sender)
        }
        #else
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                name(sender)
                about(detail)
                address(sender)
                page(sender)
            }
            Spacer(minLength: 4)
            buttons()
        }
        #endif
    }

    private func name(_ sender: CleanupSender) -> some View {
        Text(sender.title)
            .fontWeight(.medium)
            .lineLimit(2)
    }

    private func about(_ detail: String) -> some View {
        Text(detail)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func address(_ sender: CleanupSender) -> some View {
        if sender.title != sender.email {
            Text(sender.email)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func page(_ sender: CleanupSender) -> some View {
        if !sender.canUnsubscribe, sender.choice != .keep, let page = sender.pageURL {
            Link("Unsubscribe on their page", destination: page)
                .font(.footnote)
        }
    }

    private func warning(_ senders: [CleanupSender]) -> String {
        let not = senders.filter { !$0.canUnsubscribe }.count
        let rest = not == 0 ? "" : not == 1 ? " One of them can't be left from an app, so its mail will skip your inbox instead." : " \(not) of them can't be left from an app, so their mail will skip your inbox instead."
        return "Tern asks each one to stop. To get their mail again, you'd have to sign up again.\(rest)"
    }

    private func decide(_ sender: CleanupSender, _ decision: CleanupSender.Decision) async {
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
    private func leave(_ senders: [CleanupSender]) async {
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
            note = "\(skipped) didn't accept the unsubscribe, so \(skipped == 1 ? "its" : "their") mail skips your inbox instead."
        }
        await model.refreshAll(quietly: true)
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
