import AppKit
import AuthenticationServices
import SwiftUI

/// Tern › Settings (⌘,): the account, the sorter's switches, read status and the agent connection.
struct MacSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var newToken: String?
    @State private var editingSplits = false
<<<<<<< HEAD
    @State private var signature = RichTextControl()
=======
    @State private var confirmRotate = false
>>>>>>> origin/main

    var body: some View {
        Form {
            Section("Account") {
                if let account = model.account {
                    LabeledContent("Signed in as", value: account.email)
                    if account.demo {
                        Text("Demo inbox. Nothing reaches Gmail.")
                            .foregroundStyle(.secondary)
                    }
                    if let synced = account.lastSyncAt {
                        LabeledContent("Last synced", value: Fmt.relative(synced))
                    }
                }
                HStack {
                    Button("Sync Now") { Task { await model.syncAndReload() } }
                    Button("Sign Out", role: .destructive) { Task { await model.signOut() } }
                }
                .disabled(!model.signedIn)
            }

            Section {
                Toggle("Sort new mail", isOn: Binding(
                    get: { model.sorter?.enabled ?? false },
                    set: { value in Task { await model.setSorter(enabled: value) } }
                ))
                Toggle("Archive the noise", isOn: Binding(
                    get: { model.sorter?.archiveNoise ?? false },
                    set: { value in Task { await model.setSorter(archiveNoise: value) } }
                ))
            } header: {
                Text("Sorting")
            } footer: {
                Text(sorterFooter)
                    .foregroundStyle(.secondary)
            }
            .disabled(model.sorter == nil)

            Section {
                LabeledContent("Splits") {
                    Text(splitNames)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button("Edit Splits…") { editingSplits = true }
                    .disabled(!model.signedIn)
            } header: {
                Text("Inbox")
            } footer: {
                Text("Split the inbox into tabs by label. A thread shows in the first split it matches; the Inbox tab holds the rest.")
                    .foregroundStyle(.secondary)
            }
            .sheet(isPresented: $editingSplits) {
                NavigationStack { SplitsEditor() }
                    .environment(model)
                    .frame(width: 520, height: 560)
            }

            Section {
                if model.signedIn { SignatureEditor(control: signature) }
            } header: {
                Text("Signature")
            } footer: {
                Text(SignatureEditor.help)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Read status", isOn: Binding(
                    get: { model.readStatusOn ?? true },
                    set: { value in Task { await model.setReadStatus(value) } }
                ))
            } header: {
                Text("Sent mail")
            } footer: {
                Text("Mail you send carries a hidden image, and Tern shows when it was opened. It's a hint: some mail apps load images before anyone reads, and others block them.")
                    .foregroundStyle(.secondary)
            }
            .disabled(model.readStatusOn == nil)

            Section {
                UndoSendPicker()
            } footer: {
                Text("How long Tern holds a message after you press Send, so you can take it back.")
                    .foregroundStyle(.secondary)
            }

            Section("Connect an agent") {
                LabeledContent("Endpoint") {
                    Text(model.serverURL + "/mcp")
                        .textSelection(.enabled)
                }
                Button(model.account?.mcpTokenSet == true ? "Make a New Agent Token" : "Make an Agent Token") {
                    if model.account?.mcpTokenSet == true { confirmRotate = true } else { Task { newToken = await model.rotateAgentToken() } }
                }
                .disabled(!model.signedIn)
                .confirmationDialog("Make a new agent token?", isPresented: $confirmRotate) {
                    Button("Make New Token", role: .destructive) {
                        Task { newToken = await model.rotateAgentToken() }
                    }
                } message: {
                    Text("Agents using the old token stop working until you give them the new one.")
                }
                if let newToken {
                    HStack {
                        Text(newToken)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(newToken, forType: .string)
                        }
                    }
                    Text("Shown once. A new token replaces the old one. Agents can read, sort and draft; only you can send.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .task { if model.signedIn { await model.loadSorter() } }
    }

    private var splitNames: String {
        let names = model.splits.filter { !$0.isOther }.map(\.name)
        return names.isEmpty ? "None" : names.joined(separator: ", ")
    }

    private var sorterFooter: String {
        var text = "Labels new mail as Needs reply, Travel, Receipts, Newsletters, Notifications or Promos. Mail Gmail already put in a tab is filed by that tab. Every change shows in Review, with Undo."
        switch model.sorter?.claude {
        case "demo": text += " In the demo, simple word rules stand in for Claude."
        case "missing": text += " Only Gmail's tabs are used until the server has an ANTHROPIC_API_KEY secret."
        default: break
        }
        if let error = model.sorter?.lastError { text += " Last error: \(error)" }
        return text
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
        let pkce = PKCE()
        guard let url = model.api.signInURL(challenge: pkce.challenge) else {
            error = "That server address doesn't look right."
            return
        }
        do {
            let callback = try await webAuthenticationSession.authenticate(
                using: url,
                callback: .customScheme("tern"),
                preferredBrowserSession: .ephemeral,
                additionalHeaderFields: [:]
            )
            let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "code" }?.value
            guard let code else {
                error = "Sign-in didn't finish. Try again."
                return
            }
            try await model.signIn(code: code, verifier: pkce.verifier)
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            // The person closed the sign-in sheet.
        } catch {
            self.error = error.localizedDescription
        }
    }
}
