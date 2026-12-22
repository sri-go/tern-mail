import Foundation

/// Hooks for automated screenshots on the build machine. They do nothing in Release builds.
/// Launch with `-demoSignIn YES` to sign in to a demo server without the browser sheet,
/// and `-startTab review|settings|search|compose|calendar|invite|select|sections|offline` to open on another tab.
func debugStartScreen() -> String? {
    #if DEBUG
    return UserDefaults.standard.string(forKey: "startTab")
    #else
    return nil
    #endif
}

/// `-startPlace` opens the mail on a split ("split:<id>") or mailbox, once the splits have loaded.
func debugStartPlace() -> String? {
    #if DEBUG
    return UserDefaults.standard.string(forKey: "startPlace")
    #else
    return nil
    #endif
}

/// `-debugToken` starts signed in, so a relaunch without a connection needs no saved sign-in.
func debugToken() -> String? {
    #if DEBUG
    return UserDefaults.standard.string(forKey: "debugToken")
    #else
    return nil
    #endif
}

/// `-startTab offline`, with the server off: marks an email done, stars one and answers one.
func debugWorkOffline(_ model: AppModel) async {
    #if DEBUG
    guard debugStartScreen() == "offline" else { return }
    try? await Task.sleep(for: .seconds(3))
    if let thread = model.threads.first(where: { $0.id == "demo-invoice" }) { await model.perform(.star, on: thread) }
    if let thread = model.threads.first(where: { $0.id == "demo-recruiter" }) { await model.perform(.archive, on: thread) }
    guard var reply = try? await model.replyContext(for: "demo-landlord", all: false) else { return }
    reply.body = "Written without a connection."
    let writer = DraftWriter(reply, model: model)
    _ = await writer.send()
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

/// A message with a signature, Bcc and formatting, for the composer's screenshots.
func debugCompose(_ model: AppModel, open: @escaping (DraftWriter) -> Void) {
    #if DEBUG
    Task {
        _ = await model.setSignature(RichText(text: "Sam Rivera\nNorthpeak", marks: [Mark(start: 0, end: 10, style: .bold), Mark(start: 11, end: 20, style: .link, href: "https://northpeak.example")]))
        let body = "Hi Ana,\n\nTwo things before Friday:\n• Send Leo the new estimates for the mobile work, with the extra week he asked about\n• Book the room\n\nThe plan is here.\n\nSee you there!"
        func mark(_ text: String, _ style: Mark.Style, _ href: String? = nil, value: String? = nil) -> Mark {
            let range = (body as NSString).range(of: text)
            return Mark(start: range.location, end: NSMaxRange(range), style: style, href: href, value: value)
        }
        var context = ComposeContext()
        context.to = "Ana Ruiz <ana@northpeak.example>"
        context.bcc = "Leo Martin <leo@northpeak.example>"
        context.subject = "Before Friday"
        context.body = body
        context.marks = [mark("before Friday", .bold), mark("before Friday", .highlight, value: "yellow"),
                         mark("new estimates", .color, value: "red"), mark("new", .italic), mark("here", .link, "https://northpeak.example/plan"),
                         mark("See you there!", .font, value: "georgia"), mark("See you there!", .size, value: "large")]
        open(DraftWriter(context, model: model))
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
