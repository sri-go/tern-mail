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
        VStack(alignment: .leading, spacing: 24) {
            Spacer()
            TernName(height: 104)
            Text("Your agents sort and draft. Only you send.")
                .foregroundStyle(.softer)
            Spacer()
            if let error {
                Text(error)
                    .font(.tern(.footnote))
                    .foregroundStyle(Color.problem)
            }
            Button {
                Task { await signIn() }
            } label: {
                BusyLabel(title: "Sign in", busy: busy)
            }
            .buttonStyle(.square(.filled, wide: true))
            .disabled(busy)
            VStack(alignment: .leading, spacing: 12) {
                Button { withAnimation(Motion.quick) { showServer.toggle() } } label: {
                    HStack(spacing: 6) {
                        Text("Server")
                        LineIcon(showServer ? "chevron.up" : "chevron.down", size: 18)
                    }
                    .frame(minHeight: 32)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                if showServer {
                    TextField("https://", text: $model.serverURL)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(12)
                        .overlay(Rectangle().strokeBorder(Color.line, lineWidth: Look.line))
                }
            }
        }
        .frame(maxWidth: 440)
        .padding(Look.margin)
        .frame(maxWidth: .infinity)
        .background(Color.paper)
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
