import AuthenticationServices
import UIKit
import SwiftUI

struct SignInView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var busy = false
    @State private var error: String?
    @State private var showServer = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 28) {
            Spacer()
            VStack(spacing: 20) {
                TernName(height: 88)
                Text("Your agents sort and draft. Only you send.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Spacer()
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Color.problem)
                    .multilineTextAlignment(.center)
            }
            Button {
                Task { await signIn() }
            } label: {
                BusyLabel(title: "Sign in", busy: busy)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.filled)
            .controlSize(.large)
            .disabled(busy)

            DisclosureGroup("Server", isExpanded: $showServer) {
                TextField("https://", text: $model.serverURL)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(Color(.secondarySystemBackground), in: .rect)
                    .padding(.top, 8)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(28)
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
