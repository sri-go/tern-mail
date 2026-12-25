import AuthenticationServices
import SwiftUI

// Several Gmail accounts, one on screen at a time. You sign in to Tern once, and the server keeps the
// accounts apart: every request says which one it's for.

/// One of the Gmail accounts in Tern, as the server lists them.
nonisolated struct MailAccount: Codable, Equatable, Identifiable {
    let id: Int
    var email: String
    /// Unread emails in its inbox.
    var unread: Int
    /// Why its last sync failed.
    var problem: String?
}

/// Your sign-in to Tern and the accounts behind it. Each account has an AppModel of its own, so an answer
/// that comes late, or an email you were writing, stays with the account it belongs to.
@Observable
final class Accounts {
    /// The one you sign in to Tern with. It can't be removed, and an older server has only this one.
    nonisolated static let first = 1
    private static let openKey = "openAccount"

    var serverURL: String = UserDefaults.standard.string(forKey: "serverURL") ?? AppModel.defaultServer {
        didSet { UserDefaults.standard.set(serverURL, forKey: "serverURL") }
    }
    private(set) var token: String? = debugToken() ?? Keychain.read("session")
    /// Every account, the first one first. Empty until the server has listed them, and for good if it's
    /// from before it could.
    private(set) var all: [MailAccount] = []
    /// The account on screen.
    private(set) var openId = Accounts.first { didSet { UserDefaults.standard.set(openId, forKey: Self.openKey) } }
    /// Those that have been on screen, and any with something still to send.
    @ObservationIgnored private var models: [Int: AppModel] = [:]
    /// When an account was last added or removed here.
    @ObservationIgnored private var changedAt = Date.distantPast

    init() {
        if token != nil, let saved = OfflineStore.of(Self.first).accounts(), saved.server == serverURL {
            all = saved.accounts
            let last = UserDefaults.standard.integer(forKey: Self.openKey)
            if all.contains(where: { $0.id == last }) { openId = last }
        }
        wakeWaiting()
        Connection.shared.networkIsBack = { [weak self] in Task { await self?.current.reloadIfChanged() } }
        Connection.shared.serverIsBack = { [weak self] in Task { await self?.sendWaiting() } }
    }

    var current: AppModel { model(openId) }
    /// Whether there's anything to switch between.
    var several: Bool { all.count > 1 }
    /// Whether the server can hold more than one.
    var canAdd: Bool { !all.isEmpty }
    /// Unread emails in the accounts that aren't on screen.
    var unreadElsewhere: Int { all.reduce(0) { $1.id == openId ? $0 : $0 + $1.unread } }

    func email(of id: Int) -> String? { all.first { $0.id == id }?.email }

    private func model(_ id: Int) -> AppModel {
        if let known = models[id] { return known }
        let model = AppModel(id, in: self)
        models[id] = model
        return model
    }

    /// Switches to another account, as you left it.
    func open(_ id: Int) {
        guard id != openId, all.contains(where: { $0.id == id }) else { return }
        openId = id
    }

    /// The server's list, which comes along whenever an app asks what changed. One that was asked for
    /// before an account was added or removed here doesn't know of that, so it's dropped.
    func take(_ list: [MailAccount]?, asked: Date = .now) {
        let list = list ?? []
        guard token != nil, asked >= changedAt, list != all else { return }
        let gone = all.filter { known in !list.contains { $0.id == known.id } }
        all = list
        let saved = SavedAccounts(server: serverURL, accounts: list)
        Task { await OfflineStore.of(Self.first).save(saved) }
        for account in gone { forget(account.id) }
        wakeWaiting()
    }

    /// Lets go of an account that's no longer in Tern, and its mail on this device.
    func forget(_ id: Int) {
        guard id != Self.first else { return }
        all.removeAll { $0.id == id }
        changedAt = .now
        if openId == id { openId = Self.first }
        models[id]?.clear()
        models[id] = nil
        Task { await OfflineStore.of(id).wipe(withWaiting: true) }
    }

    // ---------- what waits for a connection ----------

    /// Has every account with something still to send ready to send it, on screen or not.
    private func wakeWaiting() {
        for account in all where models[account.id] == nil && OfflineStore.of(account.id).waiting()?.isEmpty == false { _ = model(account.id) }
    }

    func sendWaiting() async {
        for model in models.values where !model.waiting.isEmpty { await model.sendWaiting() }
    }

    var signOutWarning: String {
        let mail = several ? "The mail of all \(all.count) accounts saved on this device is deleted. It stays in Gmail." : "The mail saved on this device is deleted. It stays in Gmail."
        return models.values.allSatisfy(\.waiting.isEmpty) ? mail : "What you did offline hasn't reached Gmail yet, and signing out deletes it."
    }

    // ---------- signing in and out ----------

    func signIn(code: String, verifier: String) async throws {
        let newToken = try await API(base: serverURL, token: nil).exchange(code: code, verifier: verifier)
        Keychain.save(newToken, for: "session")
        await OfflineStore.wipeAll()
        await OfflineStore.startAll()
        token = newToken
        await current.refreshAll()
    }

    func signOut() async {
        try? await current.api.logout()
        for model in models.values { model.waiting = Waiting() }
        OfflineStore.deleteWaiting()
        clearSession()
    }

    /// Forgets the mail, here and on disk. What still waits to be sent stays, in case the session only
    /// expired and you sign back in.
    func clearSession() {
        Task { await OfflineStore.wipeAll() }
        Keychain.delete("session")
        token = nil
        all = []
        openId = Self.first
        for model in models.values { model.clear() }
        models = models.filter { $0.key == Self.first }
    }

    // ---------- adding and removing ----------

    /// Opens Google's sign-in to add an account, and switches to it.
    func add(through browser: WebAuthenticationSession) async throws {
        guard let id = try await link(through: browser) else { return }
        // Asked for as the first account, since this app doesn't know the new one yet.
        changedAt = .now
        take(try await API(base: serverURL, token: token).changes().accounts)
        open(id)
    }

    /// Signs in to Google again for an account that's already here, also asking for its calendar if
    /// `calendar`. Returns whether it went through, rather than being closed.
    func reconnect(_ id: Int, calendar: Bool = false, through browser: WebAuthenticationSession) async throws -> Bool {
        // A server from before there were several knows only the sign-in to Tern itself.
        guard canAdd else {
            let before = token
            try await current.signIn(through: browser, calendar: calendar)
            return token != before
        }
        guard try await link(for: id, calendar: calendar, through: browser) != nil else { return false }
        Task { await model(id).syncAndReload() }
        return true
    }

    /// Takes an account out of Tern. Nothing changes in Gmail.
    func remove(_ id: Int) async throws {
        do {
            try await API(base: serverURL, token: token).removeAccount(id)
        } catch let error as APIError where error.status == 410 {
            // Another device got there first.
        }
        forget(id)
    }

    /// Google's sign-in in a browser sheet. Returns the account it was for, or nil if you closed it.
    private func link(for id: Int? = nil, calendar: Bool = false, through browser: WebAuthenticationSession) async throws -> Int? {
        let api = API(base: serverURL, token: token)
        guard let url = api.linkURL(try await api.accountLink(for: id), calendar: calendar) else {
            throw APIError(message: "That server address doesn't look right.", status: 0)
        }
        do {
            let callback = try await browser.authenticate(using: url, callback: .customScheme("tern"), preferredBrowserSession: .ephemeral, additionalHeaderFields: [:])
            guard let account = Self.account(in: callback) else { throw APIError(message: "Google's sign-in didn't finish. Try again.", status: 0) }
            return account
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return nil
        }
    }

    static func account(in callback: URL) -> Int? {
        URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "account" }?.value.flatMap { Int($0) }
    }
}

/// The accounts as last listed, so you can switch between them without a connection.
nonisolated struct SavedAccounts: Codable, Sendable {
    var server: String
    var accounts: [MailAccount]
}

// ---------- on screen ----------

/// Gives what's in it the account that's open, and the next one when you switch. A view of its own, so
/// that following the open account is up to a view's body and not to the scene around it.
struct OpenAccount<Content: View>: View {
    let accounts: Accounts
    @ViewBuilder let content: (AppModel) -> Content

    var body: some View {
        let model = accounts.current
        content(model)
            .environment(accounts)
            .environment(model)
            .followsAppearance()
    }
}

extension MailAccount {
    /// Two accounts often start with the same letter, so their squares differ as well.
    enum Square { case filled, outlined, gray }
    var square: Square { [.filled, .outlined, .gray][(id - 1) % 3] }

    /// What to know before switching to it.
    var note: String? {
        if let problem { return problem }
        return unread > 0 ? "\(unread.formatted()) unread" : nil
    }
}

/// An account's first letter in its square.
struct AccountBadge: View {
    let account: MailAccount
    var size: CGFloat = 40

    var body: some View {
        Text(account.email.prefix(1).uppercased())
            .font(.system(size: size * 0.42))
            .foregroundStyle(account.square == .outlined ? Color.ink : .paper)
            .frame(width: size, height: size)
            .background(fill)
            .overlay { if account.square == .outlined { Rectangle().strokeBorder(Color.ink, lineWidth: Look.edge) } }
            .accessibilityHidden(true)
    }

    private var fill: Color {
        switch account.square {
        case .filled: .ink
        case .outlined: .paper
        case .gray: .soft
        }
    }
}

/// The accounts, for a menu: the one on screen has a tick.
struct AccountChoices: View {
    @Environment(Accounts.self) private var accounts

    var body: some View {
        ForEach(accounts.all) { account in
            Toggle(isOn: Binding(get: { account.id == accounts.openId }, set: { _ in accounts.open(account.id) })) {
                Text(account.email)
                if let note = account.note, account.id != accounts.openId { Text(note) }
            }
        }
    }
}

/// Adds a Gmail account through Google's sign-in.
struct AddAccountButton: View {
    var title = "Add Account"
    @Binding var problem: String?
    @Environment(Accounts.self) private var accounts
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var busy = false

    var body: some View {
        Button {
            Task {
                busy = true
                problem = nil
                do { try await accounts.add(through: webAuthenticationSession) } catch { problem = error.localizedDescription }
                busy = false
            }
        } label: { BusyLabel(title: title, busy: busy) }
            .disabled(busy)
    }
}

/// Signs in to Google again for the account on screen, once its permission has run out.
struct SignInAgainButton: View {
    var title = "Sign In Again"
    @Binding var problem: String?
    @Environment(Accounts.self) private var accounts
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var busy = false

    var body: some View {
        Button {
            Task {
                busy = true
                problem = nil
                do { _ = try await accounts.reconnect(accounts.openId, through: webAuthenticationSession) } catch { problem = error.localizedDescription }
                busy = false
            }
        } label: { BusyLabel(title: title, busy: busy) }
            .disabled(busy)
    }
}

/// Removes the account on screen, once you're sure. Not for the first one.
struct RemoveAccountButton: View {
    var title = "Remove Account…"
    @Binding var problem: String?
    @Environment(Accounts.self) private var accounts
    @Environment(AppModel.self) private var model
    @State private var confirming = false
    @State private var busy = false

    var body: some View {
        let email = accounts.email(of: model.accountId) ?? "this account"
        Button(role: .destructive) { confirming = true } label: { BusyLabel(title: title, busy: busy) }
            .disabled(busy)
            .confirmationDialog("Remove \(email) from Tern?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    let id = model.accountId
                    Task {
                        busy = true
                        problem = nil
                        do { try await accounts.remove(id) } catch { problem = error.localizedDescription }
                        busy = false
                    }
                }
            } message: {
                Text("Tern deletes its copy of this mail, your drafts here and the account's settings\(model.waiting.isEmpty ? "" : ", and what you did offline that hasn't reached Gmail yet"). Nothing changes in Gmail.")
            }
    }
}
