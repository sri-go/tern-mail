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
    /// What the Mac's sidebar and ⌘K call it.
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

#if os(iOS)
/// Clean Up as a sheet of its own.
struct CleanupScreen: View {
    var body: some View {
        NavigationStack { CleanupView(root: true) }
            .paperSheet()
    }
}
#endif

/// Clean Up as a page: the phone's own, and the one Settings opens.
struct CleanupView: View {
    /// It's the sheet itself, not a page of the phone's Settings.
    var root = false
    @Environment(AppModel.self) private var model
    @State private var desk = CleanupDesk()
    /// Whose emails are showing.
    @State private var opened: CleanupSender?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                #if os(iOS)
                ScreenTitle(title: "Clean Up", line: false)
                #else
                Text("Clean Up")
                    .bigTitle(38)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, Look.margin)
                    .padding(.top, 20)
                    .padding(.bottom, 14)
                #endif
                CleanupList(desk: desk) { opened = $0 }
            }
            .padding(.bottom, 24)
        }
        .scrollEdgeEffectHidden(true, for: .all)
        .background(Color.paper)
        .paperPage("Clean Up", root: root) { EmptyView() }
        .modifier(CleanupLoading(desk: desk) { opened = $0 })
        .modifier(CleanupRefusal(desk: desk, shown: opened == nil))
        .navigationDestination(item: $opened) { CleanupMailPage(opened: $0, desk: desk) }
    }
}

/// Gets the senders, and keeps asking while the server is still going through them.
struct CleanupLoading: ViewModifier {
    @Environment(AppModel.self) private var model
    let desk: CleanupDesk
    let open: (CleanupSender) -> Void

    func body(content: Content) -> some View {
        content.task {
            await model.loadCleanup()
            #if DEBUG
            if debugStartScreen() == "cleaned", let cleanup = model.cleanup {
                // Unsubscribe from All, and one that's taken back.
                await desk.leave(cleanup.suggestions.filter(\.neverOpened), model: model)
                if let skipped = cleanup.suggestions.first(where: { !$0.neverOpened }) {
                    await desk.decide(skipped, .archive, model: model)
                    await model.undecide(skipped)
                }
                // And then the rest, so that it's all clean.
                for sender in model.cleanup?.suggestions ?? [] { await desk.decide(sender, .keep, model: model) }
            }
            if let screen = debugStartScreen(), screen.hasPrefix("sender-"), let first = model.cleanup?.suggestions.first { open(first) }
            #endif
            // The first look takes the server a few rounds.
            while !Task.isCancelled, model.cleanup?.looking == true {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                if desk.busy.isEmpty { await model.loadCleanup() }
            }
        }
    }
}

/// The switch, the senders to go through and the ones you've handled. The Mac's middle column holds only this.
struct CleanupList: View {
    @Environment(AppModel.self) private var model
    let desk: CleanupDesk
    /// The one whose emails are beside the list, on the Mac.
    var selected: String?
    let open: (CleanupSender) -> Void
    @State private var confirmAll = false

    #if os(iOS)
    private static let top: CGFloat = 4
    #else
    /// Under the line of the title.
    private static let top: CGFloat = 16
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let cleanup = model.cleanup {
                let never = cleanup.suggestions.filter(\.neverOpened)
                let skipped = cleanup.suggestions.filter { !$0.neverOpened }
                Toggle(isOn: Binding(get: { cleanup.auto }, set: { on in Task { await model.setCleanup(auto: on) } })) {
                    Text("Clean up by itself")
                    Text("Skips senders you never open")
                        .font(.tern(.footnote))
                }
                .help("New mail from senders you never open skips the inbox. Undo it in Review. Receipts, trips and starred mail always stay.")
                .padding(.horizontal, Look.margin)
                .padding(.top, Self.top)
                .padding(.bottom, 18)
                Rule()
                if cleanup.looking {
                    note { ProgressView().controlSize(.small) } text: { "Going through who emails you. This takes a while the first time." }
                    Rule()
                } else if cleanup.suggestions.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cleanup.decided.isEmpty ? "Nothing to clean up" : "All clean")
                            .smallHeading()
                        Text(cleanup.decided.isEmpty ? "Senders you never open show up here." : "Nobody left that you never open.")
                            .font(.tern(.footnote))
                            .foregroundStyle(.softer)
                    }
                    .padding(.horizontal, Look.margin)
                    .padding(.vertical, 20)
                    Rule()
                }
                if !never.isEmpty {
                    part("You never open") { all(never) } rows: { ForEach(never) { row($0) } }
                }
                if !skipped.isEmpty {
                    part("You often skip") { EmptyView() } rows: { ForEach(skipped) { row($0) } }
                }
                if let problem = desk.note {
                    note { EmptyView() } text: { problem }
                    Rule()
                }
                if !cleanup.decided.isEmpty { handled(cleanup) }
                Text("Counted over the last six months. Receipts, trips and starred mail always stay in your inbox.")
                    .font(.tern(.footnote))
                    .foregroundStyle(.softer)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Look.margin)
                    .padding(.vertical, 18)
            } else if let problem = model.cleanupProblem {
                LoadProblem(problem: problem) { Task { await model.loadCleanup() } }
                    .padding(Look.margin)
            } else {
                LoadingIndicator()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func part<Beside: View, Rows: View>(_ title: String, @ViewBuilder beside: () -> Beside, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .smallHeading()
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                beside()
            }
            .padding(.horizontal, Look.margin)
            .padding(.top, 18)
            .padding(.bottom, 8)
            rows()
            Color.clear.frame(height: 12)
            Rule()
        }
    }

    private func note<Icon: View>(@ViewBuilder icon: () -> Icon, text: () -> String) -> some View {
        HStack(spacing: 10) {
            icon()
            Text(text())
                .font(.tern(.footnote))
                .foregroundStyle(.softer)
        }
        .padding(.horizontal, Look.margin)
        .padding(.vertical, 18)
    }

    /// The way to be rid of them all at once, or how far that is.
    @ViewBuilder
    private func all(_ never: [CleanupSender]) -> some View {
        if let progress = desk.progress {
            Text("\(progress.done) of \(progress.of)")
                .font(.tern(.footnote))
                .foregroundStyle(.softer)
        } else if never.count > 1 {
            Button("Unsubscribe from all") { confirmAll = true }
                .font(.tern(.footnote))
                .buttonStyle(.plain)
                .foregroundStyle(.softer)
                .disabled(!desk.busy.isEmpty)
                .confirmationDialog("Unsubscribe from \(never.count) senders?", isPresented: $confirmAll, titleVisibility: .visible) {
                    Button("Unsubscribe from All", role: .destructive) { Task { await desk.leave(never, model: model) } }
                } message: {
                    Text(warning(never))
                }
        }
    }

    @ViewBuilder
    private func handled(_ cleanup: Cleanup) -> some View {
        let shown = desk.showsHandled(in: cleanup)
        Button { withAnimation(Motion.move) { desk.handled = !shown } } label: {
            HStack(spacing: 6) {
                Text("Handled")
                Text(cleanup.decided.count.formatted())
                    .foregroundStyle(Color.soft)
                Spacer(minLength: 0)
                LineIcon("chevron.right", size: 16)
                    .foregroundStyle(Color.soft)
                    .rotationEffect(.degrees(shown ? 90 : 0))
            }
            .smallHeading()
            .padding(.horizontal, Look.margin)
            .padding(.vertical, 16)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Handled, \(cleanup.decided.count)")
        .accessibilityValue(shown ? "Shown" : "Hidden")
        if shown { ForEach(cleanup.decided) { row($0) } }
        Rule()
            .padding(.top, shown ? 12 : 0)
    }

    private func row(_ sender: CleanupSender) -> some View {
        CleanupRow(sender: sender, desk: desk, on: sender.id == selected) { open(sender) }
            .id(sender.id)
    }

    private func warning(_ senders: [CleanupSender]) -> String {
        let not = senders.filter { !$0.canUnsubscribe }.count
        let rest = not == 0 ? "" : not == 1 ? " One of them can't be left from an app, so its mail will be auto-archived instead." : " \(not) of them can't be left from an app, so their mail will be auto-archived instead."
        return "Tern asks each one to stop. To get their mail again, you'd have to sign up again.\(rest)"
    }
}

/// What's being decided, shared by the list and a sender's own page.
@Observable
final class CleanupDesk {
    /// Whether the ones you've handled are unfolded. Nil until you've chosen: they are when there's nothing else to see.
    var handled: Bool?

    func showsHandled(in cleanup: Cleanup) -> Bool { handled ?? cleanup.suggestions.isEmpty }

    /// The senders in the order they're listed, which the Mac's arrow keys go through.
    func listed(_ cleanup: Cleanup) -> [CleanupSender] {
        cleanup.suggestions.filter(\.neverOpened) + cleanup.suggestions.filter { !$0.neverOpened } + (showsHandled(in: cleanup) ? cleanup.decided : [])
    }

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

struct CleanupRefusal: ViewModifier {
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

/// A sender in the list. On the Mac what to do about them is beside it, on the phone it's under their name.
private struct CleanupRow: View {
    @Environment(AppModel.self) private var model
    let sender: CleanupSender
    let desk: CleanupDesk
    /// Their emails are beside the list.
    let on: Bool
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(sender.title)
                            .lineLimit(1)
                        Group {
                            #if os(iOS)
                            // In full, however long: it's what tells a sender apart.
                            if sender.choice == nil, sender.title != sender.email { Text(sender.email) }
                            #endif
                            Text(sender.choice == nil ? sender.opened : sender.outcome)
                        }
                        .font(.tern(.footnote))
                        .foregroundStyle(.softer)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows their emails")
                .accessibilityAddTraits(on ? .isSelected : [])
                beside
            }
            #if os(iOS)
            if sender.choice == nil, !desk.busy.contains(sender.id) {
                HStack(spacing: 8) { CleanupChoices(sender: sender, desk: desk, filled: false) }
            }
            #endif
        }
        .padding(.horizontal, Look.margin)
        .padding(.vertical, Self.gap)
        .chosenRow(on)
        // The gaps and the squares open it too.
        .onTapGesture(perform: open)
    }

    #if os(iOS)
    private static let gap: CGFloat = 13
    #else
    private static let gap: CGFloat = 9
    #endif

    @ViewBuilder
    private var beside: some View {
        if desk.busy.contains(sender.id) {
            ProgressView().controlSize(.small)
        } else if sender.choice != nil {
            CleanupUndo(sender: sender, desk: desk)
                .font(.tern(.footnote))
                .buttonStyle(.plain)
                .foregroundStyle(.softer)
                .fixedSize()
                .disabled(desk.progress != nil)
        } else {
            EmailSquares(sender: sender)
        }
    }
}

/// What you can do about a sender's mail, side by side.
private struct CleanupChoices: View {
    @Environment(AppModel.self) private var model
    let sender: CleanupSender
    let desk: CleanupDesk
    /// Unsubscribe is the main button of its page. In a list that would be one in every row.
    let filled: Bool

    var body: some View {
        Group {
            if sender.canUnsubscribe {
                Button("Unsubscribe") { decide(.unsubscribed) }
                    .buttonStyle(.square(filled ? .filled : .outlined, small: true))
                    .accessibilityLabel("Unsubscribe from \(sender.title)")
            }
            Button("Auto-archive") { decide(.archive) }
                .accessibilityLabel("Auto-archive mail from \(sender.title)")
            Button("Keep") { decide(.keep) }
                .accessibilityLabel("Keep \(sender.title)")
        }
        .buttonStyle(.square(small: true))
        .fixedSize()
        .disabled(desk.progress != nil)
    }

    private func decide(_ decision: CleanupSender.Decision) {
        Task { await desk.decide(sender, decision, model: model) }
    }
}

/// Takes back what you decided.
private struct CleanupUndo: View {
    @Environment(AppModel.self) private var model
    let sender: CleanupSender
    let desk: CleanupDesk

    var body: some View {
        if sender.choice == .unsubscribed {
            // Nothing takes back what they were told, only what Tern does with their mail.
            Button("Stop archiving") { Task { await desk.decide(sender, .keep, model: model) } }
                .accessibilityLabel("Let mail from \(sender.title) into the inbox")
        } else {
            Button("Undo") { Task { await model.undecide(sender) } }
                .accessibilityLabel("Undo for \(sender.title)")
        }
    }
}

/// A small square for each email of a sender's, filled in for the ones you opened.
private struct EmailSquares: View {
    let sender: CleanupSender
    private static let most = 8

    var body: some View {
        let shown = min(sender.received, Self.most)
        // As much of it filled as you opened, and never none if you opened any.
        let read = sender.received - sender.unopened
        let filled = read == 0 ? 0 : max(1, Int((Double(read) / Double(max(sender.received, 1)) * Double(shown)).rounded()))
        HStack(spacing: 4) {
            ForEach(0..<shown, id: \.self) { i in
                Rectangle()
                    .fill(i < filled ? Color.brightPine : Color.clear)
                    .strokeBorder(i < filled ? Color.brightPine : Color.soft, lineWidth: Look.line)
                    .frame(width: 11, height: 11)
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// One sender as a page you go into.
private struct CleanupMailPage: View {
    let opened: CleanupSender
    let desk: CleanupDesk
    @State private var reading: ThreadSummary?

    var body: some View {
        CleanupMailView(opened: opened, desk: desk) { reading = $0 }
            .paperPage(opened.title)
            .navigationDestination(item: $reading) { CleanupEmailView(thread: $0).paperPage($0.sender) }
    }
}

/// A sender, what to do about their mail, and their emails, to see what you'd be hiding before you decide.
struct CleanupMailView: View {
    @Environment(AppModel.self) private var model
    let opened: CleanupSender
    let desk: CleanupDesk
    let read: (ThreadSummary) -> Void
    @State private var mail: CleanupMail?
    @State private var problem: String?

    #if os(iOS)
    private static let side = Look.margin
    #else
    /// As in an open email.
    private static let side = MacReadingPane.side
    #endif

    var body: some View {
        // As it stands now, since deciding here changes it.
        let sender = model.cleanup.flatMap { all in (all.suggestions + all.decided).first { $0.id == opened.id } } ?? opened
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(sender.title)
                        .bigTitle(TypeSize.subject)
                        .lineLimit(3)
                        .minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 8)
                    Group {
                        if sender.title != sender.email { Text(sender.email).textSelection(.enabled) }
                        Text(sender.choice == nil ? "\(sender.opened) in six months" : sender.outcome)
                    }
                    .foregroundStyle(.softer)
                    if !sender.canUnsubscribe, sender.choice != .keep, let page = sender.pageURL {
                        Link("Unsubscribe on their page", destination: page)
                            .padding(.top, 10)
                    }
                    HStack(spacing: 8) { buttons(sender) }
                        .frame(minHeight: 36)
                        .padding(.top, 18)
                    if let note = desk.note ?? (sender.choice == nil ? "Auto-archive keeps their mail out of your inbox and tells them nothing. Unsubscribe also asks them to stop. You'd still find it in All mail." : nil) {
                        Text(note)
                            .font(.tern(.footnote))
                            .foregroundStyle(.softer)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 14)
                    }
                }
                .padding(.horizontal, Self.side)
                .padding(.bottom, 26)
                Rule()
                emails(sender)
                    .padding(.horizontal, Self.side)
                    .padding(.vertical, 22)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollEdgeEffectHidden(true, for: .all)
        .background(Color.paper)
        .modifier(CleanupRefusal(desk: desk, shown: true))
        .task {
            if mail == nil { await load() }
            if debugStartScreen() == "sender-email", let first = mail?.threads.first { read(first) }
        }
    }

    @ViewBuilder
    private func buttons(_ sender: CleanupSender) -> some View {
        if desk.busy.contains(sender.id) {
            ProgressView().controlSize(.small)
        } else if sender.choice != nil {
            CleanupUndo(sender: sender, desk: desk)
                .buttonStyle(.square(small: true))
                .fixedSize()
                .disabled(desk.progress != nil)
        } else {
            CleanupChoices(sender: sender, desk: desk, filled: true)
        }
    }

    @ViewBuilder
    private func emails(_ sender: CleanupSender) -> some View {
        if let mail {
            VStack(alignment: .leading, spacing: 0) {
                Text(mail.threads.count < sender.received ? "\(mail.threads.count) of \(sender.received.formatted()) emails" : "Their emails")
                    .smallHeading()
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 8)
                if mail.threads.isEmpty {
                    Text("Nothing from them in the last six months.")
                        .foregroundStyle(.softer)
                } else {
                    ForEach(mail.threads) { row($0, stays: mail.spared.contains($0.id)) }
                    Text("A dot means you haven't opened it. Reading one here doesn't count as opening it.")
                        .font(.tern(.footnote))
                        .foregroundStyle(.softer)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                }
            }
        } else if let problem {
            LoadProblem(problem: problem) { Task { await load() } }
        } else {
            LoadingIndicator()
                .frame(maxWidth: .infinity)
        }
    }

    private func row(_ thread: ThreadSummary, stays: Bool) -> some View {
        Button { read(thread) } label: {
            HStack(spacing: 12) {
                MailMark(needsYou: false, unread: thread.unread)
                    .accessibilityLabel("Not opened")
                    .accessibilityHidden(!thread.unread)
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if stays {
                    Text("Stays in your inbox")
                        .font(.tern(.caption))
                        .foregroundStyle(.softer)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.wash)
                        .fixedSize()
                }
                Text(Fmt.short(thread.lastMessageAt))
                    .foregroundStyle(.softer)
                    .fixedSize()
            }
            .frame(minHeight: Self.line)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
    }

    #if os(iOS)
    private static let line: CGFloat = 44
    #else
    private static let line: CGFloat = 34
    #endif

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
struct CleanupEmailView: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary
    @State private var detail: ThreadDetail?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .heading()
                if let detail {
                    ForEach(detail.messages) { message in
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(message.sender)
                                    .font(.tern(.subheadline))
                                Text(Fmt.long(message.date))
                                    .font(.tern(.caption))
                                    .foregroundStyle(.softer)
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
            .padding(Look.margin)
        }
        .background(Color.paper)
        .scrollEdgeEffectHidden(true, for: .all)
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
    #if os(iOS)
    private static let font = Font.tern(.footnote)
    #else
    private static let font = Font.tern(size: 13)
    #endif
    @Environment(AppModel.self) private var model
    let open: () -> Void

    var body: some View {
        let count = model.cleanupCount ?? 0
        HStack(spacing: 8) {
            Text("You often skip mail from \(count == 1 ? "1 sender" : "\(count.formatted()) senders")")
                .font(CleanupHint.font)
                .foregroundStyle(.softer)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Clean Up", action: open)
                .buttonStyle(.square(small: true))
                .fixedSize()
            IconButton("xmark", "Close", size: 18) { withAnimation(Motion.move) { model.cleanupClosed = count } }
        }
        .padding(.leading, Look.margin)
        .padding(.trailing, Look.margin - 13)
        .padding(.vertical, 10)
    }
}
