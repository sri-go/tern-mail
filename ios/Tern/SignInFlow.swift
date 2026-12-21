import AuthenticationServices
import SwiftUI

extension AppModel {
    /// Signs in on the server's page in a browser sheet and keeps the session token it hands back.
    /// `calendar` also asks Google for the calendar. Closing the sheet changes nothing.
    func signIn(through browser: WebAuthenticationSession, calendar: Bool = false) async throws {
        let pkce = PKCE()
        guard let url = api.signInURL(challenge: pkce.challenge, calendar: calendar) else {
            throw APIError(message: "That server address doesn't look right.", status: 0)
        }
        do {
            let callback = try await browser.authenticate(
                using: url,
                callback: .customScheme("tern"),
                preferredBrowserSession: .ephemeral,
                additionalHeaderFields: [:]
            )
            let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "code" }?.value
            guard let code else { throw APIError(message: "Sign-in didn't finish. Try again.", status: 0) }
            try await signIn(code: code, verifier: pkce.verifier)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            // The person closed the sheet. Nothing to say.
        }
    }
}
