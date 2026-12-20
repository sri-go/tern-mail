import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var newToken: String?
    @State private var confirmRotate = false
    @State private var confirmSignOut = false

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
                        }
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
            .confirmationDialog("Make a new agent token?", isPresented: $confirmRotate, titleVisibility: .visible) {
                Button("Make new token", role: .destructive) {
                    Task { newToken = await model.rotateAgentToken() }
                }
            } message: {
                Text("Agents using the old token stop working until you give them the new one.")
            }
            .confirmationDialog("Sign out of Tern?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) {
                    Task { await model.signOut() }
                }
            }
        }
    }
}
