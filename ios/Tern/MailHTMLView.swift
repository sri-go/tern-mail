import SwiftUI
import WebKit

/// A message's body: the sender's own HTML when there is some, otherwise its plain text.
struct MessageBodyView: View {
    @Environment(AppModel.self) private var model
    let message: Message
    /// The HTML's corner radius; 0 where it runs to the edges of its card.
    var cornerRadius: CGFloat = 8

    var body: some View {
        if message.hasHTML {
            MailHTMLView(html: message.bodyHtml, api: model.api)
                .clipShape(.rect(cornerRadius: cornerRadius))
        } else {
            Text(MailLinkPolicy.linked(message.displayBody))
                .font(.body)
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Renders email HTML with scripts off. Its images come only through Tern's server, so senders
/// never see this device's address. Email is written by strangers, so every layer assumes it is hostile.
struct MailHTMLView: View {
    let html: String
    let api: API
    /// Nil until the page has loaded and been measured; it stays hidden till then, so it fades
    /// in at its real size instead of popping in and jumping to its height.
    @State private var height: CGFloat?
    @State private var painted = false

    var body: some View {
        MailWebView(document: MailHTML.document(html), api: api, height: $height, painted: $painted)
            .frame(maxWidth: .infinity)
            .frame(height: height ?? 80)
            .opacity(painted ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: painted)
    }
}

/// A spinner that shows only if loading takes long enough to notice, so quick loads don't flash.
struct LoadingIndicator: View {
    @State private var shown = false

    var body: some View {
        ProgressView()
            .opacity(shown ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                withAnimation(.easeIn(duration: 0.2)) { shown = true }
            }
    }
}

enum MailHTML {
    /// The private scheme the web view uses for images; MailImageLoader answers it.
    static let imageScheme = "tern-img"

    /// The email wrapped in a page whose Content-Security-Policy allows inline styles and images
    /// through Tern's proxy only: no scripts, frames, forms, fonts or direct network requests.
    static func document(_ html: String) -> String {
        let csp = "default-src 'none'; style-src 'unsafe-inline'; img-src data: \(imageScheme):; form-action 'none'; base-uri 'none'"
        return """
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="color-scheme" content="light only">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        html { background: #fff; color: #1f1f1f; }
        body { margin: 16px; font: 15px/1.45 -apple-system, system-ui, sans-serif; overflow-wrap: break-word; }
        img { max-width: 100%; height: auto; }
        table { max-width: 100%; }
        pre { white-space: pre-wrap; }
        </style>
        """ + proxyingImages(withoutTrackingPixels(html))
    }

    /// Drops 1×1 (or 0×0) images, which exist only to report that you opened the email, and Tern's
    /// own read-status pixel, which would count you reading your sent copy as the recipient opening it.
    static func withoutTrackingPixels(_ html: String) -> String {
        let tiny = #"<img\b(?=[^>]*\bwidth\s*=\s*["']?[01](?:px)?["'\s/>])(?=[^>]*\bheight\s*=\s*["']?[01](?:px)?["'\s/>])[^>]*>"#
        let ours = #"<img[^>]+/t/[0-9a-f]{32}\.gif[^>]*>"#
        return html
            .replacingOccurrences(of: tiny, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: ours, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Points every image and background at the private scheme, so the web view can't reach senders.
    /// srcset is dropped because a blocked srcset would hide the image instead of falling back to src.
    static func proxyingImages(_ html: String) -> String {
        var s = html.replacingOccurrences(of: #"\ssrcset\s*=\s*("[^"]*"|'[^']*')"#, with: "", options: [.regularExpression, .caseInsensitive])
        s = rewrite(s, pattern: #"(\s(?:src|background)\s*=\s*)(["'])\s*((?:https?:)?//[^"']+?)\s*\2"#)
        s = rewrite(s, pattern: #"(url\(\s*)(["']?)((?:https?:)?//[^"')\s]+)\2"#)
        return s
    }

    private static func rewrite(_ html: String, pattern: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return html }
        let ns = html as NSString
        var out = ""
        var last = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            var remote = ns.substring(with: match.range(at: 3)).replacingOccurrences(of: "&amp;", with: "&")
            if remote.hasPrefix("//") { remote = "https:" + remote }
            out += ns.substring(with: match.range(at: 1)) + ns.substring(with: match.range(at: 2)) + imageURL(remote) + ns.substring(with: match.range(at: 2))
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    static func imageURL(_ remote: String) -> String {
        var comps = URLComponents()
        comps.scheme = imageScheme
        comps.host = "image"
        comps.queryItems = [URLQueryItem(name: "u", value: remote)]
        // Percent-encode & too, so the HTML attribute stays one value.
        return (comps.string ?? "").replacingOccurrences(of: "&", with: "%26")
    }
}

/// Answers the web view's tern-img: requests by fetching the image through Tern's server.
@MainActor
final class MailImageLoader: NSObject, WKURLSchemeHandler {
    let api: API
    private var live = Set<ObjectIdentifier>()

    init(api: API) { self.api = api }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        guard let url = task.request.url,
              let remote = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "u" })?.value
        else { task.didFailWithError(URLError(.badURL)); return }
        live.insert(id)
        Task {
            do {
                let (data, type) = try await api.image(remote)
                // The web view may have cancelled the load meanwhile; answering then would crash.
                guard live.remove(id) != nil else { return }
                let mime = type.split(separator: ";").first.map { String($0).trimmingCharacters(in: .whitespaces) }
                task.didReceive(URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            } catch {
                guard live.remove(id) != nil else { return }
                task.didFailWithError(error)
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        live.remove(ObjectIdentifier(task))
    }
}

enum MailLinkPolicy {
    /// Whether a link someone clicked inside an email should open outside Tern. Every other
    /// navigation is cancelled, so the web view only ever shows the email itself.
    /// Web links and email addresses only: never `javascript:`, `file:`, `data:` or schemes that
    /// would launch some other app on the sender's say-so.
    static func opensExternally(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https": return !(url.host ?? "").isEmpty
        case "mailto": return true
        default: return false
        }
    }

    /// Plain-text mail with its web links and email addresses made clickable.
    static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return result }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, opensExternally(url),
                  let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].link = url
        }
        return result
    }
}

#if os(macOS)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

/// The WKWebView behind MailHTMLView: no JavaScript, no stored cookies or cache, sized to its content.
struct MailWebView: PlatformViewRepresentable {
    let document: String
    let api: API
    @Binding var height: CGFloat?
    @Binding var painted: Bool

    func makeCoordinator() -> Coordinator { Coordinator(height: $height, painted: $painted) }

    private func makeWebView(context: Context) -> MailWKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(MailImageLoader(api: api), forURLScheme: MailHTML.imageScheme)
        let view = MailWKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        let coordinator = context.coordinator
        view.onWidthChange = { [weak view] in if let view { coordinator.measure(view) } }
        // Emails' own dark-mode styles assume a dark background; the card is always white.
        #if os(macOS)
        view.appearance = NSAppearance(named: .aqua)
        #else
        view.overrideUserInterfaceStyle = .light
        view.scrollView.isScrollEnabled = false
        #endif
        return view
    }

    private func update(_ view: MailWKWebView, context: Context) {
        guard context.coordinator.loaded != document else { return }
        context.coordinator.loaded = document
        view.loadHTMLString(document, baseURL: nil)
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MailWKWebView { makeWebView(context: context) }
    func updateNSView(_ view: MailWKWebView, context: Context) { update(view, context: context) }
    #else
    func makeUIView(context: Context) -> MailWKWebView { makeWebView(context: context) }
    func updateUIView(_ view: MailWKWebView, context: Context) { update(view, context: context) }
    #endif

    final class Coordinator: NSObject, WKNavigationDelegate {
        let height: Binding<CGFloat?>
        let painted: Binding<Bool>
        var loaded: String?
        /// Set once the email itself has loaded; a width change before that measures an empty page.
        var finished = false

        init(height: Binding<CGFloat?>, painted: Binding<Bool>) {
            self.height = height
            self.painted = painted
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true; measure(webView) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { finished = true; measure(webView) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { finished = true; measure(webView) }

        /// Page scripts are off, but the app can still ask the page how tall it is. This runs in
        /// the app's own script world, which the email's content can't see or touch.
        func measure(_ webView: WKWebView) {
            let script = "(() => { const b = document.body; if (!b) return 0; const s = getComputedStyle(b); return Math.ceil(b.scrollHeight + parseFloat(s.marginTop) + parseFloat(s.marginBottom)); })()"
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self, weak webView] result in
                guard let self else { return }
                if case .success(let value) = result, let h = value as? Double, h > 0 {
                    height.wrappedValue = CGFloat(h)
                }
                if finished, !painted.wrappedValue, let webView { revealOncePainted(webView) }
            }
        }

        /// WebKit reports a page finished before it has drawn it, and draws the rest only once the
        /// view has grown to the measured height. Waiting two animation frames after that means
        /// the fade-in shows the email, not an empty box.
        private func revealOncePainted(_ webView: WKWebView) {
            Task { @MainActor [painted] in
                try? await Task.sleep(for: .milliseconds(30))
                _ = try? await webView.callAsyncJavaScript(
                    "await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)))",
                    contentWorld: .defaultClient
                )
                painted.wrappedValue = true
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            // The email itself, loaded from a string.
            if action.navigationType == .other, url.absoluteString == "about:blank" { return .allow }
            if action.navigationType == .linkActivated, MailLinkPolicy.opensExternally(url) {
                await MainActor.run { Self.openOutside(url) }
            }
            return .cancel
        }

        @MainActor private static func openOutside(_ url: URL) {
            #if os(macOS)
            NSWorkspace.shared.open(url)
            #else
            UIApplication.shared.open(url)
            #endif
        }
    }
}

/// Lets scrolling pass through to the message list on the Mac, and re-measures when the width changes.
final class MailWKWebView: WKWebView {
    var onWidthChange: (() -> Void)?
    private var lastWidth: CGFloat = 0

    #if os(macOS)
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
    override func layout() { super.layout(); widthMayHaveChanged() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); widthMayHaveChanged() }
    #endif

    private func widthMayHaveChanged() {
        guard abs(bounds.width - lastWidth) > 1 else { return }
        lastWidth = bounds.width
        onWidthChange?()
    }
}
