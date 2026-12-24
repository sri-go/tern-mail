import AppKit
import AuthenticationServices
import SwiftUI

/// Everything Settings holds, by name: a row is titled with it, and search finds and points to it.
private enum Setting: String, CaseIterable, Identifiable {
    case account = "Account"
    case otherAccounts = "More accounts"
    case removeAccount = "Remove account"
    case appearance = "Appearance"
    case appleCalendar = "Apple Calendar"
    case server = "Server"
    case signOut = "Sign out"
    case sorting = "Sort new mail"
    case sortWith = "Sort with"
    case lessons = "Corrections"
    case noise = "Archive the noise"
    case cleanup = "Clean up"
    case splits = "Splits"
    case signature = "Signature"
    case draftAhead = "Draft replies ahead of time"
    case writeWith = "Write with"
    case undoSend = "Undo send"
    case readStatus = "Read status"
    case agentAddress = "Address"
    case agentToken = "Token"

    var id: Self { self }

    var page: MacSettingsView.Page {
        switch self {
        case .account, .otherAccounts, .removeAccount, .appearance, .appleCalendar, .server, .signOut: .account
        case .sorting, .sortWith, .lessons, .noise, .cleanup, .splits: .inbox
        case .signature, .draftAhead, .writeWith, .undoSend, .readStatus: .writing
        case .agentAddress, .agentToken: .agents
        }
    }

    /// Other words you might look for it by.
    private var keywords: String {
        switch self {
        case .account: "email gmail sync refresh signed in"
        case .otherAccounts: "add another second gmail email switch multiple"
        case .removeAccount: "delete disconnect gmail email"
        case .appearance: "dark mode light theme night system colors"
        case .appleCalendar: "calendars icloud exchange events google"
        case .server: "url address worker"
        case .signOut: "log out logout"
        case .sorting: "sorter sorting labels ai needs reply travel receipts newsletters notifications promos"
        case .sortWith: "ai model claude anthropic openai gpt sorter sorting"
        case .lessons: "teach train learn sorter sorting category wrong forget"
        case .noise: "newsletters notifications promos skip inbox"
        case .cleanup: "unsubscribe never open senders newsletters archive automatic"
        case .splits: "tabs split inbox labels"
        case .signature: "name footer sign off formatting"
        case .draftAhead: "ai write written answer automatic voice style learn"
        case .writeWith: "ai model claude anthropic openai gpt replies drafts voice"
        case .undoSend: "delay cancel unsend seconds sent mail"
        case .readStatus: "receipts opened tracking pixel seen sent mail"
        case .agentAddress: "mcp endpoint url connect claude"
        case .agentToken: "mcp key secret password connect claude"
        }
    }

    /// Those with every word typed at the start of one of theirs, the ones it's in the name of first.
    static func matching(_ text: String, in accounts: Accounts) -> [Setting] {
        let allCases = allCases.filter {
            switch $0 {
            case .otherAccounts: accounts.canAdd
            case .removeAccount: accounts.openId != Accounts.first
            case .cleanup: accounts.current.cleanupCount != nil
            default: true
            }
        }
        let typed = words(text)
        guard !typed.isEmpty else { return [] }
        func holds(_ names: String) -> Bool {
            let names = words(names)
            return typed.allSatisfy { word in names.contains { $0.hasPrefix(word) } }
        }
        let named = allCases.filter { holds($0.rawValue) }
        return named + allCases.filter { !named.contains($0) && holds("\($0.rawValue) \($0.page.title) \($0.keywords)") }
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

extension EnvironmentValues {
    /// The setting that search just took you to.
    @Entry fileprivate var foundSetting: Setting?
}

extension FocusedValues {
    /// Puts the cursor in Settings' search field, while that window is in front.
    @Entry var searchSettings: (() -> Void)?
}

/// Tern › Settings (⌘,): a page for each kind of setting, with cards like the composer's, and a
/// search field that takes you to one.
struct MacSettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case account, inbox, writing, agents
        var id: Self { self }
        var title: String { rawValue.capitalized }
        var icon: String {
            switch self {
            case .account: "person.crop.circle"
            case .inbox: "tray"
            case .writing: "square.and.pencil"
            case .agents: "sparkles"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @Environment(\.colorScheme) private var scheme
    /// Opens where you left it.
    @AppStorage("settingsPage") private var page = Page.account
    /// Held here, since it shows only once and you may look at another page before copying it.
    @State private var newToken: String?
    @State private var text = ""
    /// Which match the arrows are on.
    @State private var selection = 0
    @FocusState private var searching: Bool
    /// Where search last took you. Counted, so the same setting can be pointed out again.
    @State private var jump: (setting: Setting, count: Int)?
    @State private var lit: Setting?

    var body: some View {
        HStack(spacing: 0) {
            side
                .frame(width: 210)
                .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
            Divider()
                .ignoresSafeArea()
            Group {
                if model.signedIn {
                    ScrollViewReader { scroller in
                        // Each page starts at its top.
                        ScrollView { current }
                            .scrollBounceBehavior(.basedOnSize)
                            .id(page)
                            .environment(\.foundSetting, lit)
                            .task(id: jump?.count) { await point(scroller) }
                    }
                } else {
                    ContentUnavailableView("You're signed out", systemImage: "person.crop.circle",
                                           description: Text("Sign in from Tern's main window to change your settings."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MacComposeColors.page(scheme))
        }
        .frame(width: 800, height: 540)
        .focusedSceneValue(\.searchSettings) { searching = true }
        .task(id: model.signedIn) {
            if model.signedIn { await model.loadSorter() } else { newToken = nil }
        }
        // Starts fresh the next time it opens.
        .onDisappear {
            text = ""
            jump = nil
            lit = nil
        }
        #if DEBUG
        // For screenshots: `-settingsSearch undo` searches and goes to the first match.
        .task {
            guard let wanted = UserDefaults.standard.string(forKey: "settingsSearch") else { return }
            text = wanted
            try? await Task.sleep(for: .seconds(1))
            open(Setting.matching(wanted, in: accounts), at: 0)
        }
        #endif
    }

    // ---------- the side ----------

    private var side: some View {
        let found = Setting.matching(text, in: accounts)
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search settings", text: $text)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit { open(found, at: selection) }
                    .onKeyPress(.downArrow) { move(1, in: found) }
                    .onKeyPress(.upArrow) { move(-1, in: found) }
                    .onKeyPress(.escape) {
                        guard !text.isEmpty else { return .ignored }
                        text = ""
                        return .handled
                    }
                if !text.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { text = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 8))
            .padding(EdgeInsets(top: 10, leading: 12, bottom: 8, trailing: 12))
            if text.trimmingCharacters(in: .whitespaces).isEmpty {
                List(selection: Binding<Page?>(get: { page }, set: { if let new = $0 { page = new } })) {
                    ForEach(Page.allCases) { Label($0.title, systemImage: $0.icon) }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            } else {
                matches(found)
            }
        }
        .onChange(of: text) { selection = 0 }
    }

    @ViewBuilder
    private func matches(_ found: [Setting]) -> some View {
        if found.isEmpty {
            Text("No settings found")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.top, 12)
            Spacer(minLength: 0)
        } else {
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(found.enumerated()), id: \.element) { i, setting in
                            Button { open(found, at: i) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: setting.page.icon)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 18)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(setting.rawValue)
                                            .font(.system(size: 13))
                                        Text(setting.page.title)
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(i == selection ? 0.09 : 0), in: .rect(cornerRadius: 8))
                                .contentShape(.rect)
                            }
                            .buttonStyle(PressStyle(shrinks: false))
                            .accessibilityAddTraits(i == selection ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: selection) { if found.indices.contains(selection) { scroller.scrollTo(found[selection]) } }
            }
        }
    }

    /// The arrows, from the search field: through the matches, or the pages before you've typed.
    private func move(_ delta: Int, in found: [Setting]) -> KeyPress.Result {
        if text.isEmpty, let i = Page.allCases.firstIndex(of: page) {
            page = Page.allCases[min(max(i + delta, 0), Page.allCases.count - 1)]
            return .handled
        }
        guard !found.isEmpty else { return .ignored }
        selection = min(max(selection + delta, 0), found.count - 1)
        return .handled
    }

    /// Goes to a match's page and points it out. The matches stay, to try another.
    private func open(_ found: [Setting], at i: Int) {
        guard found.indices.contains(i) else { return }
        selection = i
        page = found[i].page
        jump = (found[i], (jump?.count ?? 0) + 1)
    }

    /// Scrolls to the setting and lights it up for a moment.
    private func point(_ scroller: ScrollViewProxy) async {
        guard let setting = jump?.setting else { return }
        lit = nil
        do {
            // Its page may only now be appearing.
            try await Task.sleep(for: .milliseconds(80))
            scroller.scrollTo(setting, anchor: .center)
            withAnimation(Motion.fade) { lit = setting }
            #if DEBUG
            // Stays on for its screenshot.
            if UserDefaults.standard.string(forKey: "settingsSearch") != nil { return }
            #endif
            try await Task.sleep(for: .seconds(1.6))
            withAnimation(.easeInOut(duration: 0.6)) { lit = nil }
        } catch {}
    }

    // ---------- the page ----------

    private var current: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(page.title)
                    .font(.system(size: 26))
                    .accessibilityAddTraits(.isHeader)
                // Each account has its own.
                if page != .account, let email = model.sendsFrom {
                    Text(email)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 24)
            switch page {
            case .account: AccountPage()
            case .inbox: InboxPage()
            case .writing: WritingPage()
            case .agents: AgentsPage(newToken: $newToken)
            }
        }
        .padding(EdgeInsets(top: 4, leading: 32, bottom: 32, trailing: 32))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// ---------- pages ----------

private struct AccountPage: View {
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @State private var syncing = false
    /// Why adding, removing or signing in to an account didn't work.
    @State private var problem: String?
    @State private var confirmSignOut = false
    @State private var choosingCalendars = false

    var body: some View {
        SettingsCard {
            if let account = model.account {
                HStack(spacing: 14) {
                    AccountBadge(account: MailAccount(id: model.accountId, email: account.email, unread: 0))
                    SettingsRow(.account, title: account.email, status(account), problem: account.lastSyncError) {
                        if accounts.canAdd, account.lastSyncError != nil { SignInAgainButton(problem: $problem) }
                        Button {
                            Task {
                                syncing = true
                                await model.syncAndReload()
                                syncing = false
                            }
                        } label: { BusyLabel(title: "Sync Now", busy: syncing) }
                            .disabled(syncing)
                    }
                }
                .found(.account)
            }
            if accounts.canAdd {
                SettingsRow(.otherAccounts, moreAccounts, problem: problem) {
                    AddAccountButton(title: "Add Account…", problem: $problem)
                }
                ForEach(accounts.all.filter { $0.id != model.accountId }) { other in
                    HStack(spacing: 14) {
                        AccountBadge(account: other, size: 28)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(other.email)
                                .font(.system(size: 14))
                            if let note = other.note {
                                Text(note)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(other.problem == nil ? Color.secondary : Color.red)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 0)
                        Button("Switch") { accounts.open(other.id) }
                            .accessibilityLabel("Switch to \(other.email)")
                    }
                    .padding(.vertical, 11)
                }
            }
            if model.accountId != Accounts.first {
                SettingsRow(.removeAccount, "Takes this account's mail and settings out of Tern. Nothing changes in Gmail.") {
                    RemoveAccountButton(title: "Remove…", problem: $problem)
                }
            }
            SettingsRow(.appearance, "System matches your Mac. This is for every account, on this Mac only.") {
                AppearancePicker()
                    .fixedSize()
            }
            SettingsRow(.appleCalendar, "Show its events in Tern's calendar. They're read on this Mac and never sent anywhere.") {
                Button("Choose…") { choosingCalendars = true }
                    .accessibilityLabel("Choose calendars")
                    .popover(isPresented: $choosingCalendars, arrowEdge: .bottom) {
                        CalendarChoices()
                            .frame(width: 340, height: 420)
                    }
            }
            SettingsRow(.server, model.serverURL)
            SettingsRow(.signOut, accounts.signOutWarning) {
                Button("Sign Out…") { confirmSignOut = true }
                    .confirmationDialog("Sign out of Tern?", isPresented: $confirmSignOut) {
                        Button("Sign Out", role: .destructive) { Task { await accounts.signOut() } }
                    } message: {
                        Text(accounts.signOutWarning)
                    }
            }
        }
    }

    private var moreAccounts: String {
        let what = "Each Gmail account has its own inbox, settings and agents."
        return accounts.several ? "\(what) Switch with ⌃1, ⌃2 and so on, or from the top of the window." : "\(what) You switch between them."
    }

    private func status(_ account: AccountStatus) -> String {
        if account.demo { return "Demo inbox. Nothing reaches Gmail." }
        if !account.gmailConnected { return "Not connected to Gmail" }
        return account.lastSyncAt.map { "Synced \(Fmt.relative($0))" } ?? "Not synced yet"
    }
}

private struct InboxPage: View {
    @Environment(AppModel.self) private var model
    @State private var editingSplits = false
    @State private var showingLessons = false
    @State private var cleaning = false

    var body: some View {
        SettingsCard {
            SettingsRow(.sorting, "Labels it Needs reply, Travel, Receipts, Newsletters, Notifications or Promos. To fix a wrong one, change the email's category.", problem: model.sorter?.lastError) {
                Toggle("Sort new mail", isOn: Binding(
                    get: { model.sorter?.enabled ?? false },
                    set: { value in Task { await model.setSorter(enabled: value) } }
                ))
            }
            if let sorter = model.sorter, sorter.model != nil, sorter.providers != nil {
                SettingsRow(.sortWith, sorter.modelNote) {
                    SorterModelPicker()
                        .fixedSize()
                }
            }
            if let lessons = model.sorter?.lessons {
                SettingsRow(.lessons, LessonsPage.help) {
                    Button(lessons.isEmpty ? "None yet" : "Show \(lessons.count)…") { showingLessons = true }
                        .disabled(lessons.isEmpty)
                }
            }
            SettingsRow(.noise, "Newsletters, notifications and promos leave the inbox. Starred mail stays.") {
                Toggle("Archive the noise", isOn: Binding(
                    get: { model.sorter?.archiveNoise ?? false },
                    set: { value in Task { await model.setSorter(archiveNoise: value) } }
                ))
            }
        }
        .disabled(model.sorter == nil)
        if model.cleanupCount != nil {
            SettingsCard {
                SettingsRow(.cleanup, "Unsubscribe from mail you never open, or have it skip your inbox by itself.") {
                    Button("Open…") { cleaning = true }
                        .accessibilityLabel("Open Clean Up")
                }
            }
            .sheet(isPresented: $cleaning) { MacCleanupSheet().environment(model) }
        }
        SettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow(.splits, "Tabs across the top of your inbox, by label. A thread shows in the first one it matches, and the Inbox tab holds the rest.") {
                    Button("Edit…") { editingSplits = true }
                        .accessibilityLabel("Edit splits")
                }
                if !splits.isEmpty {
                    LabelChips(names: splits, limit: 5)
                        .padding(.bottom, 16)
                }
            }
            .found(.splits)
        }
        .sheet(isPresented: $showingLessons) {
            NavigationStack { LessonsPage() }
                .environment(model)
                .frame(width: 520, height: 480)
        }
        .sheet(isPresented: $editingSplits) {
            NavigationStack { SplitsEditor() }
                .environment(model)
                .frame(width: 520, height: 560)
        }
    }

    private var splits: [String] { model.splits.filter { !$0.isOther }.map(\.name) }
}

private struct WritingPage: View {
    @Environment(AppModel.self) private var model
    @State private var signature = RichTextControl()

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow(.signature, SignatureEditor.help)
                SignatureEditor(control: signature)
                    .padding(.bottom, 14)
            }
            .found(.signature)
        }
        if let replies = model.replies {
            SettingsCard {
                SettingsRow(.draftAhead, RepliesStatus.aheadNote + (model.sorter?.enabled == false ? " Needs Sort new mail, which is off." : ""),
                            problem: replies.ahead ? replies.lastError : nil) {
                    Toggle("Draft replies ahead of time", isOn: Binding(
                        get: { replies.ahead },
                        set: { value in Task { await model.setReplies(ahead: value) } }
                    ))
                }
                SettingsRow(.writeWith, replies.modelNote) {
                    ReplyModelPicker()
                        .fixedSize()
                }
            }
        }
        SettingsCard {
            SettingsRow(.undoSend, "How long Tern holds a message after you press Send, so you can take it back.") {
                UndoSendPicker()
                    .fixedSize()
            }
            SettingsRow(.readStatus, "Mail you send carries a hidden image, and Tern shows when it was opened. It's a hint: some mail apps load images before anyone reads, and others block them.") {
                Toggle("Read status", isOn: Binding(
                    get: { model.readStatusOn ?? true },
                    set: { value in Task { await model.setReadStatus(value) } }
                ))
            }
            .disabled(model.readStatusOn == nil)
        }
    }
}

private struct AgentsPage: View {
    @Environment(AppModel.self) private var model
    @Binding var newToken: String?
    @State private var confirmRotate = false

    var body: some View {
        let hasToken = model.account?.mcpTokenSet == true
        let address = model.serverURL + "/mcp"
        SettingsCard {
            SettingsRow(.agentAddress, address) {
                CopyButton(text: address)
            }
            SettingsRow(.agentToken, hasToken ? "Agents sign in with it. Making a new one stops the old one working." : "Agents sign in with it.") {
                Button(hasToken ? "Make a New Token…" : "Make a Token") {
                    if hasToken { confirmRotate = true } else { makeToken() }
                }
                .confirmationDialog("Make a new agent token?", isPresented: $confirmRotate) {
                    Button("Make New Token", role: .destructive, action: makeToken)
                } message: {
                    Text("Agents using the old token stop working until you give them the new one.")
                }
            }
            if let newToken {
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(newToken)
                            .font(.system(size: 12.5, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("Copy it now. It shows only once.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    // A new one hasn't been copied yet.
                    CopyButton(text: newToken).id(newToken)
                }
                .padding(.vertical, 15)
            }
        }
        Text("Agents can read, sort and draft. Only you can send.")
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 24)
    }

    private func makeToken() {
        Task { if let made = await model.rotateAgentToken() { newToken = made } }
    }
}

// ---------- pieces ----------

/// A card like the composer's, with a line between its rows.
private struct SettingsCard<Rows: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: rows) { rows in
                ForEach(rows) { row in
                    if row.id != rows.first?.id { Divider() }
                    row
                }
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            MacComposeColors.card(scheme)
                .clipShape(.rect(cornerRadius: 10))
                .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.08), radius: 8, y: 3)
        }
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)).allowsHitTesting(false))
    }
}

/// A setting's name with what it does under it, and its switch or button on the right.
private struct SettingsRow<Control: View>: View {
    let setting: Setting
    let title: String
    let detail: String
    let problem: String?
    let control: Control

    init(_ setting: Setting, title: String? = nil, _ detail: String, problem: String? = nil, @ViewBuilder control: () -> Control = { EmptyView() }) {
        (self.setting, self.title, self.detail, self.problem, self.control) = (setting, title ?? setting.rawValue, detail, problem, control())
    }

    var body: some View {
        HStack(spacing: 28) {
            // Room for the found setting's line between the two.
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .overlay(alignment: .bottom) { FoundLine(setting: setting) }
                Text(detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let problem {
                    Text(problem)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            control
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(.vertical, 15)
        .found(setting, partOfMore: [.account, .splits, .signature].contains(setting))
    }
}

/// The light behind the setting that search took you to, which is also what it scrolls to.
private struct FoundMark: ViewModifier {
    @Environment(\.foundSetting) private var found
    let setting: Setting

    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor.opacity(found == setting ? 0.16 : 0))
                .padding(.horizontal, -14)
                .padding(.vertical, 5)
                .id(setting)
        }
    }
}

/// A squiggly line that draws itself under the found setting's name, then fades with the light.
private struct FoundLine: View {
    @Environment(\.foundSetting) private var found
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let setting: Setting
    /// How much of the line is drawn. It stays whole while it fades, rather than drawing back.
    @State private var drawn: CGFloat = 0

    var body: some View {
        Squiggle()
            .trim(from: 0, to: drawn)
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .frame(height: 2.5)
            // Just under the letters, in the gap above the text that explains the setting.
            .offset(y: 3)
            .opacity(found == setting ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: found == setting, initial: true) {
                guard found == setting else { return }
                drawn = reduceMotion ? 1 : 0
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { drawn = 1 }
            }
    }
}

/// A gentle wave across the whole width, starting and ending at rest on its middle.
private struct Squiggle: Shape {
    func path(in rect: CGRect) -> Path {
        // Whole waves of about 8 points, so both ends look the same under any name.
        let waves = max(1, (rect.width / 8).rounded())
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            for x in stride(from: 0.5, through: rect.width, by: 0.5) {
                let y = rect.midY - sin(x / rect.width * waves * 2 * .pi) * rect.height / 2
                path.addLine(to: CGPoint(x: rect.minX + x, y: y))
            }
        }
    }
}

private extension View {
    /// Lights up when search takes you to `setting`. A row that's only part of what the setting shows
    /// leaves that to the whole of it.
    @ViewBuilder
    func found(_ setting: Setting, partOfMore: Bool = false) -> some View {
        if partOfMore { self } else { modifier(FoundMark(setting: setting)) }
    }
}

/// Says so once it has copied.
private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// Signing in opens the server's sign-in page in a browser sheet; the session token goes
/// to the keychain.
struct MacSignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 22) {
            Image(systemName: "bird.fill")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(Color.accentColor.gradient, in: .rect(cornerRadius: 20))
            VStack(spacing: 6) {
                Text("Tern")
                    .font(.largeTitle.bold())
                Text("Your agents sort and draft. Only you send.")
                    .foregroundStyle(.secondary)
            }
            TextField("Server", text: $model.serverURL)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            Button {
                Task { await signIn() }
            } label: {
                BusyLabel(title: "Sign In", busy: busy).frame(width: 120)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(busy)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func signIn() async {
        error = nil
        busy = true
        defer { busy = false }
        do {
            try await model.signIn(through: webAuthenticationSession)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
