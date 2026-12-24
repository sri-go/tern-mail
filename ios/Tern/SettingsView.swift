import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @Environment(\.dismiss) private var dismiss
    @State private var newToken: String?
    @State private var confirmRotate = false
    @State private var confirmSignOut = false
    /// Why adding, removing or signing in to an account didn't work.
    @State private var accountProblem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    LabeledContent("Signed in as", value: model.account?.email ?? "…")
                    if model.account?.demo == true {
                        Text("This is the demo: a made-up inbox. Nothing you send leaves it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        LabeledContent("Gmail", value: model.account?.gmailConnected == true ? "Connected" : "Not connected")
                        if let at = model.account?.lastSyncAt {
                            LabeledContent("Last synced", value: Fmt.relative(at))
                        }
                        if let problem = model.account?.lastSyncError {
                            Text(problem)
                                .font(.footnote)
                                .foregroundStyle(.red)
                            if accounts.canAdd { SignInAgainButton(title: "Sign in again", problem: $accountProblem) }
                        }
                    }
                }

                Section {
                    AppearancePicker()
                } footer: {
                    Text("System matches your iPhone. This is for every account, on this iPhone only.")
                }

                if accounts.canAdd { accountsSection }

                if let sorter = model.sorter {
                    Section {
                        Toggle("Sort new mail", isOn: Binding(
                            get: { sorter.enabled },
                            set: { on in Task { await model.setSorter(enabled: on) } }
                        ))
                        Toggle(isOn: Binding(
                            get: { sorter.archiveNoise },
                            set: { on in Task { await model.setSorter(archiveNoise: on) } }
                        )) {
                            Text("Archive the noise")
                            Text("Newsletters, notifications and promos leave the inbox. Starred mail stays.")
                        }
                        SorterModelPicker()
                        if let lessons = sorter.lessons {
                            NavigationLink {
                                LessonsPage()
                            } label: {
                                LabeledContent("Corrections", value: lessons.isEmpty ? "None" : "\(lessons.count)")
                            }
                        }
                        if let problem = sorter.lastError {
                            Text(problem)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    } header: {
                        Text("Sorting")
                    } footer: {
                        Text(sorterFooter(sorter))
                    }
                }

                if let count = model.cleanupCount {
                    Section {
                        NavigationLink {
                            CleanupView()
                        } label: {
                            LabeledContent("Clean up", value: count == 0 ? "" : count == 1 ? "1 sender" : "\(count) senders")
                        }
                    } footer: {
                        Text("Unsubscribe from mail you never open, or have it skip your inbox.")
                    }
                }

                if let replies = model.replies {
                    Section {
                        Toggle(isOn: Binding(
                            get: { replies.ahead },
                            set: { on in Task { await model.setReplies(ahead: on) } }
                        )) {
                            Text("Draft replies ahead of time")
                            if replies.ahead, model.sorter?.enabled == false { Text("Needs Sort new mail, which is off.") }
                        }
                        ReplyModelPicker()
                        if replies.ahead, let problem = replies.lastError {
                            Text(problem)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    } header: {
                        Text("Replies")
                    } footer: {
                        Text("\(RepliesStatus.aheadNote) \(replies.modelNote)")
                    }
                }

                Section {
                    NavigationLink {
                        SplitsEditor()
                    } label: {
                        LabeledContent("Inbox splits", value: splitsSummary)
                    }
                } footer: {
                    Text("Split the inbox into tabs by label, like Important or Newsletters.")
                }

                Section {
                    NavigationLink {
                        SignaturePage()
                    } label: {
                        LabeledContent("Signature", value: signatureSummary)
                    }
                }

                Section {
                    NavigationLink {
                        CalendarChoices().navigationTitle("Calendars").navigationBarTitleDisplayMode(.inline)
                    } label: {
                        LabeledContent("Apple Calendar", value: model.calendar.apple.isOn ? "On" : "Off")
                    }
                } footer: {
                    Text("Its events show in Tern's calendar. They're read on this iPhone and never sent anywhere.")
                }

                if let on = model.readStatusOn {
                    Section {
                        Toggle("Read status", isOn: Binding(
                            get: { on },
                            set: { value in Task { await model.setReadStatus(value) } }
                        ))
                    } header: {
                        Text("Sent mail")
                    } footer: {
                        Text("Mail you send carries a hidden image, and Tern shows when it was opened. It's a hint: some mail apps load images before anyone reads, and others block them.")
                    }
                }

                if model.undoSend != nil {
                    Section {
                        UndoSendPicker()
                    } footer: {
                        Text("How long Tern holds a message after you press Send, so you can take it back.")
                    }
                }

                Section {
                    if let newToken {
                        Text(newToken)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                        Button("Copy token") {
                            UIPasteboard.general.string = newToken
                            model.show("Copied", actionId: nil)
                        }
                    }
                    Button(model.account?.mcpTokenSet == true ? "Make a new agent token" : "Make an agent token") {
                        if model.account?.mcpTokenSet == true { confirmRotate = true } else { Task { newToken = await model.rotateAgentToken() } }
                    }
                } header: {
                    Text("Agents")
                } footer: {
                    Text("Agents connect to \(model.serverURL)/mcp with this token. They can sort, label and draft, but never send. The token shows once.")
                }

                Section("Server") {
                    LabeledContent("Address", value: model.serverURL)
                }

                Section {
                    Button("Sign out", role: .destructive) {
                        confirmSignOut = true
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await model.loadSorter() }
            .confirmationDialog("Make a new agent token?", isPresented: $confirmRotate, titleVisibility: .visible) {
                Button("Make new token", role: .destructive) {
                    Task { newToken = await model.rotateAgentToken() }
                }
            } message: {
                Text("Agents using the old token stop working until you give them the new one.")
            }
            .confirmationDialog("Sign out of Tern?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    Task { await accounts.signOut() }
                }
            } message: {
                Text(accounts.signOutWarning)
            }
        }
    }

    private var accountsSection: some View {
        Section {
            if accounts.several {
                ForEach(accounts.all) { account in
                    Button { accounts.open(account.id) } label: {
                        HStack(spacing: 12) {
                            AccountBadge(account: account, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.email)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if account.id != accounts.openId, let note = account.note {
                                    Text(note)
                                        .font(.footnote)
                                        .foregroundStyle(account.problem == nil ? Color.secondary : Color.red)
                                }
                            }
                            Spacer(minLength: 0)
                            if account.id == accounts.openId {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                                    .fontWeight(.semibold)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(account.id == accounts.openId ? .isSelected : [])
                }
            }
            AddAccountButton(title: "Add account", problem: $accountProblem)
            if model.accountId != Accounts.first { RemoveAccountButton(title: "Remove this account", problem: $accountProblem) }
            if let accountProblem {
                Text(accountProblem)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Accounts")
        } footer: {
            Text(accounts.several ? "You can also switch by tapping the title above your mail. The settings below are this account's own." : "Add another Gmail account and switch between the two. Each has its own inbox and settings.")
        }
    }

    private var signatureSummary: String {
        guard let signature = model.signature else { return "" }
        return signature.isBlank ? "None" : signature.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    private var splitsSummary: String {
        let n = model.splits.filter { !$0.isOther }.count
        return n == 0 ? "Off" : "\(n)"
    }

    private func sorterFooter(_ sorter: SorterStatus) -> String {
        let what = "Tern labels new mail: Needs reply, Travel, Receipts, Newsletters, Notifications and Promos. To fix a wrong one, change the email's category, and Tern learns from it."
        return what + " " + sorter.modelNote
    }
}
