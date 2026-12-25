import SwiftUI
import WebKit

/// A message's body: the sender's own HTML when there is some, otherwise its plain text.
struct MessageBodyView: View {
    @Environment(AppModel.self) private var model
    let message: Message
    /// The HTML's corner radius; 0 where it runs edge to edge.
    var cornerRadius: CGFloat = 8
    #if os(iOS)
    private static let font = Font.body
    #else
    private static let font = Font.system(size: 14)
    #endif

    var body: some View {
        if message.hasHTML {
            MailHTMLView(id: message.id, html: message.bodyHtml, files: message.attachments ?? [], api: model.api)
                .clipShape(.rect(cornerRadius: cornerRadius))
        } else {
            Text(MailLinkPolicy.linked(message.displayBody))
                .font(Self.font)
                .lineSpacing(3)
                .textSelection(.enabled)
                // All of it, whatever else on the page is still finding its height.
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension EnvironmentValues {
    /// Whether an email is being unfolded by hand, so the room for it opens smoothly. Moving from
    /// one email to the next makes the room at once.
    @Entry var mailUnfolds = false
    /// Whether the email is out of sight until it's drawn. Then it doesn't fade in as well.
    @Entry var mailWaits = false
    /// Where an HTML email leaves its id once it's drawn.
    @Entry var mailsDrawn: Binding<Set<String>>?
}

/// Renders email HTML with scripts off. Its images come only through Tern's server, from the internet or
/// from the email's own files, so senders never see this device's address. Email is written by
/// strangers, so every layer assumes it is hostile.
struct MailHTMLView: View {
    /// The message's id, which its height is remembered under.
    let id: String
    let html: String
    /// The email's files, some of which may be pictures its HTML shows.
    let files: [MailAttachment]
    let api: API
    /// Nil until the page has loaded and been measured, unless this email was open before; it
    /// stays hidden till then, so it fades in at its real size instead of popping in.
    @State private var height: CGFloat?
    @State private var painted = false
    /// It was open before. Then it comes back at once: stepping through emails, a fade on each reads as lag.
    private let seen: Bool
    /// The page the web view shows, built off the main thread once per email and theme.
    @State private var page: MailHTML.Page?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.mailUnfolds) private var unfolds
    @Environment(\.mailWaits) private var waits
    @Environment(\.mailsDrawn) private var drawn

    /// Every email's last height, so opening one again makes room for it in one movement.
    private static var heights: [String: CGFloat] = [:]

    init(id: String, html: String, files: [MailAttachment], api: API) {
        self.id = id
        self.html = html
        self.files = files
        self.api = api
        seen = Self.heights[id] != nil
        _height = State(initialValue: Self.heights[id])
    }

    var body: some View {
        let darkMode = scheme == .dark
        // The room for an unfolding email grows smoothly, while the web view inside goes straight to its
        // full size: WebKit redraws on every size change, so animating the view itself stutters.
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: height ?? 80)
            .overlay(alignment: .top) {
                if let page {
                    MailWebView(document: page.document, dark: page.dark, pictures: EmbeddedPictures(messageId: id, files: files), api: api, unfolds: unfolds, height: $height, painted: $painted)
                        .frame(height: height ?? 80)
                        .transaction(value: height) { $0.animation = nil }
                        .opacity(painted ? 1 : 0)
                        .animation((seen || waits) && !unfolds ? nil : Motion.fade, value: painted)
                }
            }
            .clipped()
            .onChange(of: painted) { if painted { drawn?.wrappedValue.insert(id) } }
            .onChange(of: height) { Self.heights[id] = height }
        .task(id: darkMode) {
            if let hit = MailHTML.cachedPage(id, html, darkMode: darkMode) {
                page = hit
                return
            }
            let (id, html) = (id, html)
            page = await Task.detached(priority: .userInitiated) { MailHTML.page(id, html, darkMode: darkMode) }.value
        }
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
                withAnimation(Motion.fade) { shown = true }
            }
    }
}

/// Turns an email's HTML into the page the web view shows. Pure string work, safe off the main
/// thread; each regex is compiled once.
nonisolated enum MailHTML {
    /// The private scheme the web view uses for images; MailImageLoader answers it. `tern-img://image`
    /// is one from the internet, `tern-img://embedded` one of the email's own files.
    static let imageScheme = "tern-img"

    /// One email's page, and whether it was set dark.
    struct Page: Sendable, Equatable {
        let document: String
        let dark: Bool
    }

    private final class PageBox {
        let page: Page
        init(_ page: Page) { self.page = page }
    }

    /// Built pages, so redraws, reopening an email and the other open message cards don't redo
    /// the regex passes. NSCache is thread-safe; the cost is the page's size.
    nonisolated(unsafe) private static let pages: NSCache<NSString, PageBox> = {
        let cache = NSCache<NSString, PageBox>()
        cache.totalCostLimit = 8 << 20
        return cache
    }()

    /// An email's HTML never changes, so its id stands for it: looking up by the HTML itself would read all of
    /// it each time. The length tells apart a copy from before the server read emails better.
    private static func key(_ id: String, _ html: String, _ darkMode: Bool) -> NSString { "\(darkMode ? "d" : "l")\(html.utf8.count) \(id)" as NSString }

    static func cachedPage(_ id: String, _ html: String, darkMode: Bool) -> Page? {
        pages.object(forKey: key(id, html, darkMode))?.page
    }

    /// The page for this email: in dark mode, mostly-text email turns dark too; designed email
    /// keeps its own colors.
    static func page(_ id: String, _ html: String, darkMode: Bool) -> Page {
        if let hit = cachedPage(id, html, darkMode: darkMode) { return hit }
        let dark = darkMode && !isDesigned(html)
        let page = Page(document: document(html, dark: dark), dark: dark)
        pages.setObject(PageBox(page), forKey: key(id, html, darkMode), cost: page.document.utf8.count)
        return page
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are fixed, so a bad one is a programming error caught on first use.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static let backgroundImage = regex(#"background-image\s*:|\sbackground\s*=\s*["']|background\s*:[^;"'}]*url\("#)
    private static let bgcolor = regex(#"\bbgcolor\s*=\s*["']?([^"'\s>]+)"#)
    private static let blockBackground = regex(#"<(?:body|table|thead|tbody|tr|td|th|div|center|section|header|footer|main)\b[^>]*?\sstyle\s*=\s*(?:"[^"]*?|'[^']*?)\bbackground(?:-color)?\s*:\s*([^;"'!]+)"#)
    private static let styleSheet = regex(#"<style\b[^>]*>([\s\S]*?)</style>"#)
    private static let sheetBackground = regex(#"\bbackground(?:-color)?\s*:\s*([^;}!]+)"#)
    private static let tinyImage = regex(#"<img\b(?=[^>]*\bwidth\s*=\s*["']?[01](?:px)?["'\s/>])(?=[^>]*\bheight\s*=\s*["']?[01](?:px)?["'\s/>])[^>]*>"#)
    private static let ourPixel = regex(#"<img[^>]+/t/[0-9a-f]{32}\.gif[^>]*>"#)
    private static let srcset = regex(#"\ssrcset\s*=\s*("[^"]*"|'[^']*')"#)
    private static let sourceAttribute = regex(#"(\s(?:src|background)\s*=\s*)(["'])\s*((?:(?:https?:)?//|cid:)[^"']+?)\s*\2"#)
    private static let cssURL = regex(#"(url\(\s*)(["']?)((?:(?:https?:)?//|cid:)[^"')\s]+)\2"#)

    private static let forcedColor = regex(#"((?:color|background)\s*:[^;:"'{}<>!]*)!\s*important"#)

    private static func removing(_ regex: NSRegularExpression, from text: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
    }

    /// The email wrapped in a page whose Content-Security-Policy allows inline styles and images
    /// through Tern's proxy only: no scripts, frames, forms, fonts or direct network requests.
    /// `dark` sets mostly-text email in light text on the app's own dark background, the way
    /// Apple Mail does; only pass it for email that isn't `isDesigned`.
    static func document(_ html: String, dark: Bool = false) -> String {
        let csp = "default-src 'none'; style-src 'unsafe-inline'; img-src data: \(imageScheme):; form-action 'none'; base-uri 'none'"
        let colors = dark ? """
        html, body { background: transparent !important; color: #e4e4e4 !important; }
        body, body * { -webkit-text-fill-color: currentcolor !important; }
        body * { color: inherit !important; background-color: transparent !important; border-color: rgba(255, 255, 255, 0.18) !important; }
        a, a * { color: #7fb4ff !important; }
        """ : """
        html { background: #fff; color: #1f1f1f; }
        """
        return """
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <meta name="color-scheme" content="\(dark ? "dark" : "light") only">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        \(colors)
        body { margin: 16px; font: 15px/1.45 -apple-system, system-ui, sans-serif; overflow-wrap: break-word; }
        :where(html:not([\(ownHeight)])) img:where(:not([\(ownHeight)])) { height: auto; }
        img[\(ownRatio)] { aspect-ratio: var(--tern-ratio) !important; }
        :where(html:not([\(ownWidth)])) img:where(:not([\(ownWidth)])) { max-width: 100%; }
        table { max-width: 100%; }
        pre { white-space: pre-wrap; }
        </style>
        """ + proxyingImages(withoutTrackingPixels(dark ? withoutForcedColors(html) : html))
    }

    /// Marks an image, or for a moment the whole page, that may be wider than its container.
    private static let ownWidth = "data-tern-own-width"
    /// Marks an image, or for a moment the whole page, that keeps the height its sender wrote on it.
    private static let ownHeight = "data-tern-own-height"
    /// Marks an image that keeps the proportions its sender wrote on it, whatever its width.
    private static let ownRatio = "data-tern-own-ratio"
    /// On the body of an email drawn smaller to fit: how much smaller, and the style its sender gave the body.
    static let scale = "data-tern-scale"
    private static let keptStyle = "data-tern-kept-style"

    /// Fits the email to the view: the whole of it when it's too wide, then each image. Run it in the
    /// app's own script world as images load, and again whenever the width changes.
    ///
    /// Many emails are laid out in a table of a fixed width, often 600, and on a phone the right of it would
    /// be cut off. Such an email is laid out as wide as it needs and drawn smaller, as in Apple's Mail. It's
    /// scaled rather than zoomed, so everything measured here stays in the email's own sizes. It never gets
    /// smaller than 40%, where nothing can be read any more.
    ///
    /// The page caps images at their container's width so big ones can't spill out. But a table
    /// column counts a capped image as having no width of its own, so a logo in a column the sender
    /// expects it to push open is squeezed to a sliver. This lifts the cap from each image that can
    /// have its own width without spilling out of anything, widening the email or narrowing another
    /// image. Those that do have to shrink keep their proportions, even at a height the sender fixed.
    ///
    /// The page also lets heights follow widths, so a photo that shrinks isn't squashed. Taken alone that
    /// drops the height="20" of a one-dot image stretched into a thin gap, which then grows as tall as it's
    /// wide. So an image goes by the width and height written on it, not by its file's proportions, unless
    /// the sender's own styles say otherwise.
    static let fitScript = """
    (() => { try {
      const mark = "\(ownWidth)", heightMark = "\(ownHeight)", ratioMark = "\(ownRatio)";
      const keptHeight = "data-tern-kept-height", root = document.documentElement;
      const images = [...document.querySelectorAll("img")];
      const body = document.body, scaleMark = "\(scale)", keptStyle = "\(keptStyle)";
      if (!body) return;
      const unscale = () => {
        if (!body.hasAttribute(scaleMark)) return;
        body.setAttribute("style", body.getAttribute(keptStyle) ?? "");
        body.removeAttribute(scaleMark);
        body.removeAttribute(keptStyle);
      };
      unscale();
      // Back to how the sender had it. The heights changed below are kept on the images themselves.
      for (const img of images) {
        for (const name of [mark, heightMark, ratioMark]) img.removeAttribute(name);
        const kept = img.getAttribute(keptHeight);
        if (kept === null) continue;
        img.removeAttribute(keptHeight);
        const [value, priority] = kept.split("!");
        img.style.setProperty("height", value, priority);
      }

      // A percentage isn't a size of its own.
      const written = (img, name) => {
        const value = img.getAttribute(name) ?? "";
        return value.includes("%") ? NaN : parseFloat(value);
      };
      const tall = images.filter(img => written(img, "height") >= 0);
      if (tall.length) {
        root.setAttribute(heightMark, "");
        // Those whose height isn't set by the sender's styles, with the size they'd have in any other app.
        const held = tall.map(img => [img, getComputedStyle(img)])
          .filter(([img, style]) => Math.abs(parseFloat(style.height) - written(img, "height")) < 0.5)
          .map(([img, style]) => [img, parseFloat(style.width), parseFloat(style.height)]);
        root.removeAttribute(heightMark);
        for (const [img, w, h] of held) {
          const across = written(img, "width"), down = written(img, "height"), missing = img.complete && !img.naturalWidth;
          // The placeholder of an image that didn't load is square, whatever proportions it's given.
          if (across > 0 && down > 0 && !missing) {
            img.style.setProperty("--tern-ratio", across + " / " + down);
            img.setAttribute(ratioMark, "");
            continue;
          }
          // With no width written on it, a real picture keeps its own proportions; a dot or a line is a gap.
          const own = img.naturalHeight / img.naturalWidth;
          if (Math.min(img.naturalWidth, img.naturalHeight) <= 2 || Math.abs(h / w / own - 1) < 0.05) img.setAttribute(heightMark, "");
        }
      }

      const room = root.clientWidth, smallest = 0.4;
      if (room > 0 && root.scrollWidth > room + 1) {
        const { marginLeft, marginRight, marginTop } = getComputedStyle(body);
        const [left, right, top] = [marginLeft, marginRight, marginTop].map(v => parseFloat(v) || 0);
        const rightToLeft = getComputedStyle(root).direction === "rtl";
        body.setAttribute(keptStyle, body.getAttribute("style") ?? "");
        const set = (name, value) => body.style.setProperty(name, value, "important");
        // The email's own width, with the margin that it ran over.
        const before = root.scrollWidth, whole = Math.min(before + (rightToLeft ? left : right), room / smallest);
        body.setAttribute(scaleMark, room / whole);
        set("box-sizing", "border-box");
        set("min-width", "0");
        set("max-width", "none");
        set("width", whole - left - right + "px");
        set("margin-left", left + "px");
        set("margin-right", right + "px");
        set("transform-origin", (rightToLeft ? `calc(100% + ${right}px)` : -left + "px") + " " + -top + "px");
        // A part wider than 100% runs over however much room there is, so making the email smaller wouldn't help.
        if (root.scrollWidth / whole > 0.95 * before / room) unscale();
      }
      // Last, as it changes what the page measures.
      const shrink = () => {
        const scale = body.getAttribute(scaleMark);
        if (scale) body.style.setProperty("transform", `scale(${scale})`, "important");
      };
      if (!images.length) return shrink();

      const sizes = () => images.map(img => img.getBoundingClientRect());
      const width = e => e.getBoundingClientRect().width;
      let now = sizes();
      root.setAttribute(mark, "");
      const own = sizes();
      root.removeAttribute(mark);
      const shrunk = images.map((_, i) => i).filter(i => own[i].width > now[i].width + 1);

      const fits = e => {
        let box = e.parentElement;
        while (box && getComputedStyle(box).display.startsWith("inline")) box = box.parentElement;
        if (!box) return true;
        const style = getComputedStyle(box);
        return width(e) <= box.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight) + 1;
      };
      // A hidden element reports the width it was given ("600px", "100%") rather than the one it got.
      const hasSetWidth = table => {
        const value = table.style.getPropertyValue("display"), priority = table.style.getPropertyPriority("display");
        table.style.setProperty("display", "none", "important");
        const set = getComputedStyle(table).width !== "auto";
        table.style.setProperty("display", value, priority);
        return set;
      };
      // Each try lays the page out again, so an email with endless images only gets so many.
      for (const i of shrunk.filter(i => images[i].closest("td, th")).slice(0, 40)) {
        const img = images[i], tables = [];
        for (let t = img.closest("table"); t; t = t.parentElement?.closest("table")) tables.push([t, width(t)]);
        const page = root.scrollWidth;
        img.setAttribute(mark, "");
        const next = sizes();
        if (root.scrollWidth <= page && fits(img)
            && next.every((r, j) => r.width >= now[j].width - 1)
            && tables.every(([t, before]) => width(t) <= before + 1 || (fits(t) && !hasSetWidth(t)))) now = next;
        else img.removeAttribute(mark);
      }

      now = sizes();
      for (const i of shrunk) {
        const height = own[i].height * now[i].width / own[i].width, style = images[i].style;
        if (Math.abs(height - now[i].height) <= 1) continue;
        images[i].setAttribute(keptHeight, style.getPropertyValue("height") + "!" + style.getPropertyPriority("height"));
        style.setProperty("height", height + "px", "important");
      }
      shrink();
    } catch {} })();
    """

    /// Whether the sender designed the email's look: background images, or layout (the page,
    /// tables, cells, blocks, style sheets) painted in colors other than pale ones. Those stay
    /// light in dark mode, since recoloring them breaks the design. Pale panels, highlighted
    /// words and button links don't count; everything else can safely go dark.
    static func isDesigned(_ html: String) -> Bool {
        let ns = html as NSString
        if backgroundImage.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) != nil {
            return true
        }
        // bgcolor only ever sits on the page and on table parts.
        let found = values(in: html, bgcolor)
            // Inline styles on layout blocks.
            + values(in: html, blockBackground)
            // Style sheets, whose rules may paint anything.
            + values(in: html, styleSheet).flatMap { values(in: $0, sheetBackground) }
        return found.contains { !isPale($0) }
    }

    private static func values(in text: String, _ regex: NSRegularExpression) -> [String] {
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespaces).lowercased()
        }
    }

    /// White, near-white tints and the like: backgrounds that read as "the page" and can go dark.
    static func isPale(_ value: String) -> Bool {
        // The color itself: "rgb(…)" whole, else the first word ("#f5f5f5 url(…)" → "#f5f5f5").
        let v = value.hasPrefix("rgb") ? String(value.prefix { $0 != ")" }) + ")" : value.split(separator: " ").first.map(String.init) ?? value
        let neutral: Set = ["transparent", "none", "inherit", "initial", "unset", "currentcolor", "white", "whitesmoke",
                            "snow", "ghostwhite", "ivory", "floralwhite", "seashell", "linen", "oldlace", "aliceblue",
                            "azure", "mintcream", "honeydew", "lavenderblush", "beige", "#fff", "#ffffff"]
        if neutral.contains(v) { return true }
        guard let (r, g, b) = rgb(v) else { return false }
        // HSL lightness: pale tints of any hue sit above about 0.85.
        return (max(r, g, b) + min(r, g, b)) / 2 >= 0.85
    }

    private static func rgb(_ v: String) -> (Double, Double, Double)? {
        if v.hasPrefix("#") {
            var hex = String(v.dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.prefix(3).map { "\($0)\($0)" }.joined() }
            guard hex.count >= 6, let n = UInt32(hex.prefix(6), radix: 16) else { return nil }
            return (Double(n >> 16 & 255) / 255, Double(n >> 8 & 255) / 255, Double(n & 255) / 255)
        }
        if v.hasPrefix("rgb") {
            let parts = v.drop { $0 != "(" }.dropFirst().split(whereSeparator: { ",)/ ".contains($0) }).compactMap { Double($0) }
            guard parts.count >= 3 else { return nil }
            return (parts[0] / 255, parts[1] / 255, parts[2] / 255)
        }
        return nil
    }

    /// Takes "!important" off the sender's colors and backgrounds. On an element's own style it beats
    /// every rule of the page's, so a pale panel would stay pale behind text already set light.
    static func withoutForcedColors(_ html: String) -> String {
        forcedColor.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: (html as NSString).length), withTemplate: "$1")
    }

    /// Drops 1×1 (or 0×0) images, which exist only to report that you opened the email, and Tern's
    /// own read-status pixel, which would count you reading your sent copy as the recipient opening it.
    static func withoutTrackingPixels(_ html: String) -> String {
        removing(ourPixel, from: removing(tinyImage, from: html))
    }

    /// Points every image and background at the private scheme, so the web view can't reach senders. That
    /// goes for `cid:` ones too, which name a file in the email and which the web view can't find itself.
    /// srcset is dropped because a blocked srcset would hide the image instead of falling back to src.
    static func proxyingImages(_ html: String) -> String {
        rewrite(rewrite(removing(srcset, from: html), sourceAttribute), cssURL)
    }

    private static func rewrite(_ html: String, _ regex: NSRegularExpression) -> String {
        let ns = html as NSString
        var out = ""
        var last = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            var address = ns.substring(with: match.range(at: 3)).replacingOccurrences(of: "&amp;", with: "&")
            if address.hasPrefix("//") { address = "https:" + address }
            let ours = address.lowercased().hasPrefix("cid:") ? embeddedURL(String(address.dropFirst(4))) : imageURL(address)
            out += ns.substring(with: match.range(at: 1)) + ns.substring(with: match.range(at: 2)) + ours + ns.substring(with: match.range(at: 2))
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    static func imageURL(_ remote: String) -> String { privateURL("image", "u", remote) }

    /// `contentId` is as the HTML has it.
    static func embeddedURL(_ contentId: String) -> String { privateURL("embedded", "cid", contentId) }

    private static func privateURL(_ host: String, _ name: String, _ value: String) -> String {
        var comps = URLComponents()
        comps.scheme = imageScheme
        comps.host = host
        comps.queryItems = [URLQueryItem(name: name, value: value)]
        // Percent-encode & too, so the HTML attribute stays one value.
        return (comps.string ?? "").replacingOccurrences(of: "&", with: "%26")
    }
}

/// The pictures that came inside an email, which its HTML asks for by content ID.
nonisolated struct EmbeddedPictures: Equatable {
    let messageId: String
    let files: [MailAttachment]

    /// The file an address in the HTML means. There the ID may be percent-encoded, and some senders
    /// don't mind its capitals.
    func partId(for contentId: String) -> String? {
        let wanted = [contentId, contentId.removingPercentEncoding ?? contentId].map(Self.plain)
        return files.first { $0.contentId.map { wanted.contains(Self.plain($0)) } ?? false }?.partId
    }

    private static func plain(_ id: String) -> String {
        id.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t")).lowercased()
    }

    /// The kind of picture a file is, by how it starts: senders often leave the type out or get it wrong.
    /// Nil for anything else, SVG included, as with images from the internet.
    static func type(of data: Data) -> String? {
        let start = [UInt8](data.prefix(12))
        func has(_ text: String, at offset: Int = 0) -> Bool { start.dropFirst(offset).starts(with: text.utf8) }
        if start.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if start.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if has("GIF8") { return "image/gif" }
        if has("RIFF"), has("WEBP", at: 8) { return "image/webp" }
        if has("BM") { return "image/bmp" }
        if has("II*\0") || has("MM\0*") { return "image/tiff" }
        if has("ftyp", at: 4) {
            if has("avif", at: 8) { return "image/avif" }
            if ["heic", "heix", "mif1"].contains(where: { has($0, at: 8) }) { return "image/heic" }
        }
        return nil
    }
}

/// Answers the web view's tern-img: requests by fetching the image through Tern's server.
@MainActor
final class MailImageLoader: NSObject, WKURLSchemeHandler {
    /// Set by the email that's shown, as web views outlive one email.
    var api: API?
    /// Its own pictures. An email can only ask for these, never for another email's.
    var pictures: EmbeddedPictures?
    private var live = Set<ObjectIdentifier>()

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        guard let api, let url = task.request.url,
              let fetch = fetcher(for: url, api)
        else { task.didFailWithError(URLError(.badURL)); return }
        live.insert(id)
        Task {
            do {
                let (data, type) = try await fetch()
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

    /// How to get the image at a private address, or nil if there's none there.
    private func fetcher(for url: URL, _ api: API) -> (() async throws -> (data: Data, type: String))? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if url.host() == "embedded" {
            guard let pictures, let part = item("cid").flatMap(pictures.partId) else { return nil }
            return { try await api.picture(pictures.messageId, part) }
        }
        guard let remote = item("u") else { return nil }
        return { try await api.image(remote) }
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

    private final class Linked {
        let text: AttributedString
        init(_ text: AttributedString) { self.text = text }
    }

    /// Finding links is slow enough on long mail to show, and views ask again on every redraw.
    private static let linkedTexts = {
        let cache = NSCache<NSString, Linked>()
        cache.countLimit = 60
        return cache
    }()

    /// Plain-text mail with its web links and email addresses made clickable.
    static func linked(_ text: String) -> AttributedString {
        if let hit = linkedTexts.object(forKey: text as NSString) { return hit.text }
        let result = findingLinks(text)
        linkedTexts.setObject(Linked(result), forKey: text as NSString)
        return result
    }

    private static func findingLinks(_ text: String) -> AttributedString {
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
    /// Whether the page is set dark, so the view's own controls and scrollbars match it.
    var dark = false
    /// The email's own pictures.
    let pictures: EmbeddedPictures
    let api: API
    var unfolds = false
    @Binding var height: CGFloat?
    @Binding var painted: Bool

    func makeCoordinator() -> Coordinator { Coordinator(height: $height, painted: $painted, unfolds: unfolds) }

    private func makeWebView(context: Context) -> MailWKWebView {
        let view = MailWebPool.take()
        view.images.api = api
        view.images.pictures = pictures
        let coordinator = context.coordinator
        view.navigationDelegate = coordinator
        view.onWidthChange = { [weak view] in if let view { coordinator.measure(view) } }
        return view
    }

    private func update(_ view: MailWKWebView, context: Context) {
        view.images.pictures = pictures
        guard context.coordinator.document != document else { return }
        // Emails' own dark-mode styles assume a dark background, so the view only goes dark
        // when the page does.
        #if os(macOS)
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        #else
        view.overrideUserInterfaceStyle = dark ? .dark : .light
        #endif
        context.coordinator.load(document, in: view)
    }

    private static func dismantle(_ view: MailWKWebView, _ coordinator: Coordinator) {
        coordinator.stop()
        MailWebPool.giveBack(view)
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MailWKWebView { makeWebView(context: context) }
    func updateNSView(_ view: MailWKWebView, context: Context) { update(view, context: context) }
    static func dismantleNSView(_ view: MailWKWebView, coordinator: Coordinator) { dismantle(view, coordinator) }
    #else
    func makeUIView(context: Context) -> MailWKWebView { makeWebView(context: context) }
    func updateUIView(_ view: MailWKWebView, context: Context) { update(view, context: context) }
    static func dismantleUIView(_ view: MailWKWebView, coordinator: Coordinator) { dismantle(view, coordinator) }
    #endif

    final class Coordinator: NSObject, WKNavigationDelegate {
        let height: Binding<CGFloat?>
        let painted: Binding<Bool>
        let unfolds: Bool
        private(set) var document: String?
        /// The load of this email. A web view that showed another one may still report on that.
        private var loading: WKNavigation?
        /// Set once the email itself is laid out; a width change before that measures an empty page.
        private var readable = false
        /// Set once its images are there too.
        private var finished = false
        /// How often the system has ended the process that draws the email.
        private var crashes = 0
        /// One measurement at a time: while a pane is being resized, widths change every frame.
        private var measuring = false
        private var measureAgain = false

        init(height: Binding<CGFloat?>, painted: Binding<Bool>, unfolds: Bool) {
            self.height = height
            self.painted = painted
            self.unfolds = unfolds
        }

        func load(_ document: String, in webView: WKWebView) {
            self.document = document
            readable = false
            finished = false
            loading = webView.loadHTMLString(document, baseURL: nil)
        }

        /// The view is gone, and its web view shows something else from here on.
        func stop() {
            readable = false
            finished = false
            loading = nil
        }

        /// How long an email may wait for its images: enough for those saved on this device.
        private static let imagePatience = Duration.milliseconds(150)
        /// 0 while the email is being read, 1 while images are missing, then 2.
        private static let stateScript = """
        document.readyState === "loading" ? 0 : [...document.images].every(img => img.complete) ? 2 : 1
        """

        /// Shows the email once its text is there. Images from the internet can take seconds, and the
        /// page only counts as finished after the last one; those come in while you read.
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            guard let loading, navigation === loading else { return }
            Task { [weak self, weak webView] in
                let start = ContinuousClock.now
                while let self, let webView, self.loading === navigation, !finished {
                    let state = (try? await webView.evaluateJavaScript(Self.stateScript, in: nil, contentWorld: .defaultClient)) as? Int ?? 0
                    guard self.loading === navigation, !finished else { return }
                    if state == 2 || (state == 1 && ContinuousClock.now - start > Self.imagePatience) {
                        readable = true
                        measure(webView)
                    }
                    // Each image that arrives can make the email taller.
                    try? await Task.sleep(for: .milliseconds(readable ? 200 : 15))
                }
            }
        }

        private func ended(_ navigation: WKNavigation?, in webView: WKWebView) {
            guard let loading, navigation === loading else { return }
            readable = true
            finished = true
            measure(webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ended(navigation, in: webView) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { ended(navigation, in: webView) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { ended(navigation, in: webView) }

        /// The system ends these processes to free memory, which would leave the email blank.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            crashes += 1
            if let document, crashes < 3 { load(document, in: webView) }
        }

        /// Page scripts are off, but the app can still ask the page how tall it is. This runs in
        /// the app's own script world, which the email's content can't see or touch.
        ///
        /// Emails have no doctype, and in such pages the body reports at least the view's own
        /// height, so asking it plainly made the email taller each time its width changed. For the
        /// length of the question the body is a box of its own, as tall as what's in it.
        func measure(_ webView: WKWebView) {
            guard readable else { return }
            guard !measuring else { measureAgain = true; return }
            measuring = true
            webView.evaluateJavaScript(MailHTML.fitScript + Self.measureScript, in: nil, in: .defaultClient) { [weak self, weak webView] result in
                guard let self else { return }
                measuring = false
                if case .success(let value) = result, let h = value as? Double, h > 0, height.wrappedValue != CGFloat(h) {
                    // Only the first height animates; later ones follow a resize as it happens.
                    withAnimation(unfolds && !painted.wrappedValue ? Motion.move : nil) { self.height.wrappedValue = CGFloat(h) }
                }
                guard let webView else { return }
                if measureAgain {
                    measureAgain = false
                    measure(webView)
                } else if !painted.wrappedValue {
                    revealOncePainted(webView)
                }
            }
        }

        static let measureScript = """
        (() => {
          const b = document.body, h = document.documentElement;
          if (!b) return 0;
          const kept = [h, b].map(e => e.getAttribute("style"));
          h.style.setProperty("overflow", "hidden", "important");
          b.style.setProperty("overflow", "hidden", "important");
          b.style.setProperty("height", "max-content", "important");
          b.style.setProperty("min-height", "0", "important");
          const s = getComputedStyle(b);
          const scale = parseFloat(b.getAttribute("\(MailHTML.scale)")) || 1;
          const height = Math.ceil((b.scrollHeight + parseFloat(s.marginTop) + parseFloat(s.marginBottom)) * scale);
          [h, b].forEach((e, i) => kept[i] === null ? e.removeAttribute("style") : e.setAttribute("style", kept[i]));
          return height;
        })()
        """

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

/// Web views to show emails in, all with the same limits: no JavaScript, no stored cookies or cache, and
/// images only through Tern's server. Making one and starting its process takes longer than drawing most
/// emails, so one that's done with its email is emptied and used for the next.
@MainActor
enum MailWebPool {
    /// One store for every email, in memory only. A store each would make WebKit start a new
    /// process for each email opened.
    private static let store = WKWebsiteDataStore.nonPersistent()
    private static var idle: [MailWKWebView] = []
    private static let guardian = Idle()
    private static var made = 0
    #if os(macOS)
    private static let limit = 2
    #else
    private static let limit = 1
    #endif

    static func take() -> MailWKWebView { idle.popLast() ?? make() }

    /// Gets them ready before the first email is opened. The Mac shows one email while it draws the next,
    /// so it uses two.
    static func warmUp() {
        while made < limit { giveBack(make()) }
    }

    static func giveBack(_ view: MailWKWebView) {
        view.onWidthChange = nil
        view.images.api = nil
        view.images.pictures = nil
        // Never without one: an email may try to go elsewhere at any time, and only this says no.
        view.navigationDelegate = guardian
        view.stopLoading()
        guard idle.count < limit else { return }
        view.loadHTMLString("", baseURL: nil)
        idle.append(view)
    }

    static func empty() { idle = [] }

    private static func make() -> MailWKWebView {
        made += 1
        let images = MailImageLoader()
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = store
        config.setURLSchemeHandler(images, forURLScheme: MailHTML.imageScheme)
        let view = MailWKWebView(images: images, configuration: config)
        // The page paints its own background: white for designed email, none for email set dark,
        // which then sits on the card's own color.
        #if os(macOS)
        view.setValue(false, forKey: "drawsBackground")
        #else
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        #endif
        return view
    }

    /// Minds the web views that show nothing: they only ever load an empty page.
    private final class Idle: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            action.navigationType == .other && action.request.url?.absoluteString == "about:blank" ? .allow : .cancel
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            idle.removeAll { $0 === webView }
        }
    }
}

/// Lets scrolling pass through to the message list on the Mac, and re-measures when the width changes.
final class MailWKWebView: WKWebView {
    let images: MailImageLoader

    init(images: MailImageLoader, configuration: WKWebViewConfiguration) {
        self.images = images
        super.init(frame: .zero, configuration: configuration)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not made from a file.") }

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
