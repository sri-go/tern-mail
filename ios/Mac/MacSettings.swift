import AppKit
import AuthenticationServices
import SwiftUI

/// Tern › Settings (⌘,): a page for each kind of setting, with cards like the composer's.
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
    @Environment(\.colorScheme) private var scheme
    /// Opens where you left it.
    @AppStorage("settingsPage") private var page = Page.account
    /// Held here, since it shows only once and you may look at another page before copying it.
    @State private var newToken: String?

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding<Page?>(get: { page }, set: { if let new = $0 { page = new } })) {
                ForEach(Page.allCases) { Label($0.title, systemImage: $0.icon) }
            }
            .listStyle(.sidebar)
            .frame(width: 190)
            Divider()
                .ignoresSafeArea()
            Group {
                if model.signedIn {
                    // Each page starts at its top.
                    ScrollView { current }
                        .scrollBounceBehavior(.basedOnSize)
                        .id(page)
                } else {
                    ContentUnavailableView("You're signed out", systemImage: "person.crop.circle",
                                           description: Text("Sign in from Tern's main window to change your settings."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(MacComposeColors.page(scheme))
        }
        .frame(width: 780, height: 540)
        .task(id: model.signedIn) {
            if model.signedIn { await model.loadSorter() } else { newToken = nil }
        }
    }

    private var current: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(page.title)
                .font(.system(size: 26))
                .padding(.horizontal, 24)
                .accessibilityAddTraits(.isHeader)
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
    @State private var syncing = false
    @State private var confirmSignOut = false

    var body: some View {
        SettingsCard {
            if let account = model.account {
                HStack(spacing: 14) {
                    Text(account.email.prefix(1).uppercased())
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.accentColor.gradient, in: .circle)
                        .accessibilityHidden(true)
                    SettingsRow(account.email, status(account), problem: account.lastSyncError) {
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
            }
            SettingsRow("Server", model.serverURL)
            SettingsRow("Sign out", model.signOutWarning) {
                Button("Sign Out…") { confirmSignOut = true }
                    .confirmationDialog("Sign out of Tern?", isPresented: $confirmSignOut) {
                        Button("Sign Out", role: .destructive) { Task { await model.signOut() } }
                    } message: {
                        Text(model.signOutWarning)
                    }
            }
        }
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

    var body: some View {
        SettingsCard {
            SettingsRow("Sort new mail", sorting, problem: model.sorter?.lastError) {
                Toggle("Sort new mail", isOn: Binding(
                    get: { model.sorter?.enabled ?? false },
                    set: { value in Task { await model.setSorter(enabled: value) } }
                ))
            }
            SettingsRow("Archive the noise", "Newsletters, notifications and promos leave the inbox. Starred mail stays.") {
                Toggle("Archive the noise", isOn: Binding(
                    get: { model.sorter?.archiveNoise ?? false },
                    set: { value in Task { await model.setSorter(archiveNoise: value) } }
                ))
            }
        }
        .disabled(model.sorter == nil)
        SettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow("Splits", "Tabs across the top of your inbox, by label. A thread shows in the first one it matches, and the Inbox tab holds the rest.") {
                    Button("Edit…") { editingSplits = true }
                        .accessibilityLabel("Edit splits")
                }
                if !splits.isEmpty {
                    LabelChips(names: splits, limit: 5)
                        .padding(.bottom, 16)
                }
            }
        }
        .sheet(isPresented: $editingSplits) {
            NavigationStack { SplitsEditor() }
                .environment(model)
                .frame(width: 520, height: 560)
        }
    }

    private var splits: [String] { model.splits.filter { !$0.isOther }.map(\.name) }

    private var sorting: String {
        let text = "Labels it Needs reply, Travel, Receipts, Newsletters, Notifications or Promos. Every change shows in Review, with Undo."
        switch model.sorter?.claude {
        case "demo": return text + " In the demo, simple word rules stand in for Claude."
        case "missing": return text + " Only Gmail's tabs are used until the server has an ANTHROPIC_API_KEY secret."
        default: return text
        }
    }
}

private struct WritingPage: View {
    @Environment(AppModel.self) private var model
    @State private var signature = RichTextControl()

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                SettingsRow("Signature", SignatureEditor.help)
                SignatureEditor(control: signature)
                    .padding(.bottom, 14)
            }
        }
        SettingsCard {
            SettingsRow("Undo send", "How long Tern holds a message after you press Send, so you can take it back.") {
                UndoSendPicker()
                    .fixedSize()
            }
            SettingsRow("Read status", "Mail you send carries a hidden image, and Tern shows when it was opened. It's a hint: some mail apps load images before anyone reads, and others block them.") {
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
            SettingsRow("Address", address) {
                CopyButton(text: address)
            }
            SettingsRow("Token", hasToken ? "Agents sign in with it. Making a new one stops the old one working." : "Agents sign in with it.") {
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
    let title: String
    let detail: String
    let problem: String?
    let control: Control

    init(_ title: String, _ detail: String, problem: String? = nil, @ViewBuilder control: () -> Control = { EmptyView() }) {
        (self.title, self.detail, self.problem, self.control) = (title, detail, problem, control())
    }

    var body: some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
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
