import Foundation

/// Hooks for automated screenshots on the build machine. They do nothing in Release builds.
/// Launch with `-demoSignIn YES` to sign in to a demo server without the browser sheet,
/// and `-startTab review|settings|search` to open on another tab.
func debugStartTab() -> AppTab? {
    #if DEBUG
    switch UserDefaults.standard.string(forKey: "startTab") {
    case "review": return .review
    case "settings": return .settings
    case "search": return .search
    default: return nil
    }
    #else
    return nil
    #endif
}

func debugDemoSignIn(_ model: AppModel) async {
    #if DEBUG
    guard !model.signedIn, UserDefaults.standard.bool(forKey: "demoSignIn") else { return }
    let pkce = PKCE()
    guard let url = model.api.signInURL(challenge: pkce.challenge) else { return }
    let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    do {
        let (_, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse,
              let location = http.value(forHTTPHeaderField: "Location"),
              let code = URLComponents(string: location)?.queryItems?.first(where: { $0.name == "code" })?.value
        else { return }
        try await model.signIn(code: code, verifier: pkce.verifier)
    } catch {
        return
    }
    #endif
}

/// Stops URLSession from following the redirect, so the tern:// address can be read.
final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                willPerformHTTPRedirection response: HTTPURLResponse,
                                newRequest request: URLRequest,
                                completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
