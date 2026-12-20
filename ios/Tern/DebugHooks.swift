#if DEBUG
import Foundation

/// Hooks for automated screenshots on the build machine. They exist only in Debug builds.
/// Launch with `-demoSignIn YES` to sign in to a demo server without the browser sheet,
/// and `-startTab review|settings|search` to open on another tab.
enum DebugHooks {
    static var wantsDemoSignIn: Bool { UserDefaults.standard.bool(forKey: "demoSignIn") }

    static var startTab: AppTab? {
        switch UserDefaults.standard.string(forKey: "startTab") {
        case "review": .review
        case "settings": .settings
        case "search": .search
        default: nil
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    /// The demo server answers /auth/login?app= with a redirect straight to tern://signed-in?code=…
    static func demoSignIn(_ model: AppModel) async {
        let pkce = PKCE()
        guard let url = model.api.signInURL(challenge: pkce.challenge) else { return }
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        guard let (_, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse,
              let location = http.value(forHTTPHeaderField: "Location"),
              let code = URLComponents(string: location)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { return }
        try? await model.signIn(code: code, verifier: pkce.verifier)
    }
}
#endif
