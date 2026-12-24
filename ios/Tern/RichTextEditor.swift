import SwiftUI

#if os(macOS)
import AppKit
typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
typealias PlatformTextView = NSTextView
#else
import UIKit
typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
typealias PlatformTextView = UITextView
#endif

/// Where you write an email: a text box that can hold bold, italics, links, lists, fonts and colors.
/// `control` runs it from outside: the format buttons, and putting the cursor in it.
struct RichTextEditor: View {
    @Binding var content: RichText
    @Bindable var control: RichTextControl
    /// Files dropped on the text.
    var onFiles: (([URL]) -> Void)?
    var onEscape: (() -> Void)?
    /// On the phone, which gives it room to tap before there's much in it. The Mac uses a frame.
    var minHeight: CGFloat = 0
    /// On the Mac: only as tall as the text, up to the room there is, and then it scrolls.
    var hugs = false

    var body: some View {
        RichTextView(content: $content, control: control, onFiles: onFiles, onEscape: onEscape, minHeight: minHeight, hugs: hugs)
            .alert(control.editingLink ? "Edit link" : "Add link", isPresented: $control.asking) {
                TextField("example.com", text: $control.address)
                    #if os(iOS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                Button("Save") { control.saveLink() }
                    .keyboardShortcut(.defaultAction)
                if control.editingLink { Button("Remove link", role: .destructive) { control.removeLink() } }
                Button("Cancel", role: .cancel) { control.focus() }
            }
    }
}

/// How the text looks while you write it, and how to read the marks back out of it.
private enum Styling {
    #if os(macOS)
    static var base: NSFont { .systemFont(ofSize: 14) }
    static let color = NSColor.textColor
    static let lineSpacing: CGFloat = 3
    #else
    static var base: UIFont { .preferredFont(forTextStyle: .body) }
    static let color = UIColor.label
    static let lineSpacing: CGFloat = 0
    #endif
    static var plain: [NSAttributedString.Key: Any] { [.font: base, .foregroundColor: color, .paragraphStyle: paragraph(indent: 0)] }

    /// The styles that are on or off.
    static let toggles: [Mark.Style] = [.bold, .italic, .underline, .strike, .link]
    /// The styles with a choice to them. The text carries the choice's name under a key of its own;
    /// the font and colors it shows in follow from that, in `dress`.
    static let choices: [Mark.Style] = [.font, .size, .color, .highlight]
    private static func key(_ style: Mark.Style) -> NSAttributedString.Key { NSAttributedString.Key("Tern.\(style.rawValue)") }

    static func choice(_ style: Mark.Style, _ attributes: [NSAttributedString.Key: Any]) -> String? { attributes[key(style)] as? String }

    private static func paragraph(indent: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.headIndent = indent
        style.lineSpacing = lineSpacing
        return style
    }

    /// What the system swaps in for characters the font lacks, such as emoji, is kept under `font`;
    /// the font that was asked for is here.
    private static let askedFont = NSAttributedString.Key("NSOriginalFont")
    /// What text pasted from elsewhere can bring that an email here doesn't keep.
    private static let unwanted: [NSAttributedString.Key] = [.shadow, .kern, .baselineOffset, .strokeWidth, .strokeColor, .attachment]

    private static func font(bold: Bool, italic: Bool, _ attributes: [NSAttributedString.Key: Any]) -> PlatformFont {
        Looks.font(base, family: choice(.font, attributes), size: choice(.size, attributes), bold: bold, italic: italic)
    }

    private static func textColor(_ attributes: [NSAttributedString.Key: Any]) -> PlatformColor {
        Looks.color(choice(.color, attributes))?.color ?? color
    }

    /// Puts text in the font and colors its choices call for.
    private static func dress(_ attributes: [NSAttributedString.Key: Any], bold: Bool, italic: Bool) -> [NSAttributedString.Key: Any] {
        var out = attributes
        out[askedFont] = nil
        out[.font] = font(bold: bold, italic: italic, attributes)
        out[.foregroundColor] = textColor(attributes)
        out[.backgroundColor] = Looks.highlight(choice(.highlight, attributes))?.color
        return out
    }

    static func has(_ style: Mark.Style, _ attributes: [NSAttributedString.Key: Any]) -> Bool {
        switch style {
        case .bold, .italic:
            guard let used = (attributes[askedFont] ?? attributes[.font]) as? PlatformFont else { return false }
            let traits = used.fontDescriptor.symbolicTraits
            #if os(macOS)
            return traits.contains(style == .bold ? .bold : .italic)
            #else
            // With Bold Text on in the phone's settings, ordinary text is bold too.
            return traits.contains(style == .bold ? .traitBold : .traitItalic) && used.fontName != base.fontName
            #endif
        case .underline: return (attributes[.underlineStyle] as? Int ?? 0) != 0
        case .strike: return (attributes[.strikethroughStyle] as? Int ?? 0) != 0
        case .link: return attributes[.link] != nil
        case .font, .size, .color, .highlight: return choice(style, attributes) != nil
        case .unknown: return false
        }
    }

    static func setting(_ style: Mark.Style, _ on: Bool, href: String? = nil, value: String? = nil, in attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        var out = attributes
        switch style {
        case .bold, .italic:
            out = dress(attributes, bold: style == .bold ? on : has(.bold, attributes), italic: style == .italic ? on : has(.italic, attributes))
        case .underline: out[.underlineStyle] = on ? NSUnderlineStyle.single.rawValue : nil
        case .strike: out[.strikethroughStyle] = on ? NSUnderlineStyle.single.rawValue : nil
        case .link: out[.link] = on ? href.flatMap(URL.init(string:)) : nil
        case .font, .size, .color, .highlight:
            out[key(style)] = on ? value : nil
            out = dress(out, bold: has(.bold, attributes), italic: has(.italic, attributes))
        case .unknown: break
        }
        return out
    }

    static func styled(_ content: RichText) -> NSAttributedString {
        let out = NSMutableAttributedString(string: content.text, attributes: plain)
        for mark in content.marks {
            let range = NSIntersectionRange(NSRange(location: mark.start, length: max(0, mark.end - mark.start)), NSRange(location: 0, length: out.length))
            if range.length > 0 { set(mark.style, true, href: mark.href, value: mark.value, in: out, range) }
        }
        tidy(out)
        return out
    }

    static func set(_ style: Mark.Style, _ on: Bool, href: String? = nil, value: String? = nil, in text: NSMutableAttributedString, _ range: NSRange) {
        var changes: [(NSRange, [NSAttributedString.Key: Any])] = []
        text.enumerateAttributes(in: range) { attributes, part, _ in
            changes.append((part, setting(style, on, href: href, value: value, in: attributes)))
        }
        for (part, attributes) in changes { text.setAttributes(attributes, range: part) }
    }

    static func read(_ text: NSAttributedString) -> RichText {
        var marks: [Mark] = []
        /// Each style's latest mark, by its place in `marks`, so that neighbours join up.
        var latest: [Mark.Style: Int] = [:]
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            for style in toggles + choices where has(style, attributes) {
                var href: String?
                if style == .link {
                    href = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
                    guard href != nil else { continue }
                }
                let value = choices.contains(style) ? choice(style, attributes) : nil
                if let i = latest[style], marks[i].end == range.location, marks[i].href == href, marks[i].value == value {
                    marks[i].end = NSMaxRange(range)
                } else {
                    latest[style] = marks.count
                    marks.append(Mark(start: range.location, end: NSMaxRange(range), style: style, href: href, value: value))
                }
            }
        }
        return RichText(text: text.string, marks: marks)
    }

    /// Brings pasted text into line with the rest, and hangs list items off their bullets. It only
    /// touches what's out of line, so typing changes nothing here.
    static func tidy(_ text: NSMutableAttributedString) {
        var changes: [(NSRange, [NSAttributedString.Key: Any])] = []
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            let bold = has(.bold, attributes), italic = has(.italic, attributes)
            let wanted = font(bold: bold, italic: italic, attributes)
            let used = (attributes[askedFont] ?? attributes[.font]) as? PlatformFont
            let linked = attributes[.link] != nil
            // Links are underlined anyway, so one that was pasted with an underline doesn't keep it.
            guard used != wanted || (attributes[.foregroundColor] as? PlatformColor) != textColor(attributes)
                || (attributes[.backgroundColor] as? PlatformColor) != Looks.highlight(choice(.highlight, attributes))?.color || unwanted.contains(where: { attributes[$0] != nil })
                || (linked && has(.underline, attributes)) else { return }
            var next = attributes
            for key in unwanted { next[key] = nil }
            if linked { next[.underlineStyle] = nil }
            changes.append((range, dress(next, bold: bold, italic: italic)))
        }
        for (range, attributes) in changes { text.setAttributes(attributes, range: range) }

        let string = text.string as NSString
        var at = 0
        while at < string.length {
            let line = string.lineRange(for: NSRange(location: at, length: 0))
            at = NSMaxRange(line)
            let indent = ListPrefix(string.substring(with: line)).map { ceil(text.attributedSubstring(from: NSRange(location: line.location, length: $0.length)).size().width) } ?? 0
            let now = text.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
            guard abs((now?.headIndent ?? 0) - indent) > 0.5 || (now?.lineSpacing ?? 0) != lineSpacing else { continue }
            text.addAttribute(.paragraphStyle, value: paragraph(indent: indent), range: line)
        }
    }
}

/// Runs one RichTextEditor from outside it.
@Observable
final class RichTextControl {
    /// The styles at the cursor, or across everything selected.
    private(set) var active: Set<Mark.Style> = []
    /// The font, size, color and highlight there, by name. One that's the usual, or mixed, isn't in it.
    private(set) var chosen: [Mark.Style: String] = [:]
    private(set) var list: ListPrefix.Kind?
    fileprivate(set) var focused = false
    /// Asking where a link should go.
    var asking = false
    var address = ""
    private(set) var editingLink = false

    @ObservationIgnored fileprivate weak var view: PlatformTextView?
    @ObservationIgnored fileprivate var changed: () -> Void = {}
    @ObservationIgnored fileprivate var wantsFocus = false
    @ObservationIgnored private var linkRange = NSRange()

    /// Puts the cursor in the text, as soon as it's on screen.
    func focus() {
        guard let view, view.window != nil else {
            wantsFocus = true
            return
        }
        wantsFocus = false
        #if os(macOS)
        view.window?.makeFirstResponder(view)
        #else
        view.becomeFirstResponder()
        #endif
    }

    // ---------- styles ----------

    func toggle(_ style: Mark.Style) {
        guard let view else { return }
        let on = !active.contains(style)
        let range = selection
        if range.length == 0 {
            // Nothing selected: it applies to what you type next.
            view.typingAttributes = Styling.setting(style, on, in: view.typingAttributes)
        } else {
            restyle(range) { Styling.set(style, on, in: $0, range) }
        }
        refresh()
    }

    /// Sets the font, size, color or highlight, or puts back the usual one with nil.
    func choose(_ style: Mark.Style, _ value: String?) {
        guard let view else { return }
        let range = selection
        if range.length == 0 {
            view.typingAttributes = Styling.setting(style, value != nil, value: value, in: view.typingAttributes)
        } else {
            restyle(range) { Styling.set(style, value != nil, value: value, in: $0, range) }
        }
        refresh()
    }

    private func restyle(_ range: NSRange, _ work: (NSMutableAttributedString) -> Void) {
        guard let view, let storage else { return }
        #if os(macOS)
        // Asking first is what lets ⌘Z take the change back.
        guard view.shouldChangeText(in: range, replacementString: nil) else { return }
        #endif
        storage.beginEditing()
        work(storage)
        storage.endEditing()
        #if os(macOS)
        view.didChangeText()
        #else
        changed()
        #endif
    }

    /// Reads the styles at the cursor again, for the buttons.
    fileprivate func refresh() {
        guard let view, let storage else { return }
        let range = selection
        var styles = Set(Styling.toggles)
        var values: [Mark.Style: String] = [:]
        if range.length == 0 {
            styles = styles.filter { Styling.has($0, view.typingAttributes) }
            styles.remove(.link)
            if link(at: range.location) != nil { styles.insert(.link) }
            for style in Styling.choices { values[style] = Styling.choice(style, view.typingAttributes) }
        } else {
            for style in Styling.choices { values[style] = Styling.choice(style, storage.attributes(at: range.location, effectiveRange: nil)) }
            storage.enumerateAttributes(in: range) { attributes, _, _ in
                styles = styles.filter { Styling.has($0, attributes) }
                values = values.filter { Styling.choice($0.key, attributes) == $0.value }
            }
        }
        if chosen != values { chosen = values }
        if active != styles { active = styles }
        let kind = ListPrefix(line(at: range.location).text)?.kind
        if list != kind { list = kind }
    }

    /// Typing right after a link shouldn't make the link longer.
    fileprivate func leaveLink() {
        guard let view, view.typingAttributes[.link] != nil else { return }
        let range = selection
        if range.length == 0, link(at: range.location) == nil { view.typingAttributes[.link] = nil }
    }

    // ---------- links ----------

    /// The link the cursor is inside of, not just at the edge of.
    private func link(at position: Int) -> NSRange? {
        guard let storage, position > 0, position < storage.length else { return nil }
        var range = NSRange()
        guard storage.attribute(.link, at: position, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) != nil,
              range.location < position else { return nil }
        return range
    }

    func askForLink() {
        guard let storage else { return }
        let range = selection
        linkRange = range.length == 0 ? link(at: range.location) ?? range : range
        let current = linkRange.length > 0 ? storage.attribute(.link, at: linkRange.location, effectiveRange: nil) : nil
        editingLink = current != nil
        address = (current as? URL)?.absoluteString ?? current as? String ?? ""
        // Text that is an address already is most likely where it should go.
        if current == nil, linkRange.length > 0 {
            let text = (storage.string as NSString).substring(with: linkRange)
            if RichText.link(text) != nil { address = text }
        }
        asking = true
    }

    func saveLink() {
        defer { focus() }
        guard let storage, let href = RichText.link(address), NSMaxRange(linkRange) <= storage.length else { return }
        var range = linkRange
        if range.length == 0 {
            let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            replace(range, with: text)
            range.length = (text as NSString).length
        }
        restyle(range) { Styling.set(.link, true, href: href, in: $0, range) }
        select(NSRange(location: NSMaxRange(range), length: 0))
    }

    func removeLink() {
        defer { focus() }
        guard let storage, NSMaxRange(linkRange) <= storage.length else { return }
        let range = linkRange
        restyle(range) { Styling.set(.link, false, in: $0, range) }
    }

    // ---------- lists ----------

    /// Makes the selected lines a list, or plain lines again if they all are one already.
    func toggle(_ kind: ListPrefix.Kind) {
        guard let storage else { return }
        let string = storage.string as NSString
        let selected = selection
        var starts: [Int] = []
        var at = string.lineRange(for: NSRange(location: selected.location, length: 0)).location
        repeat {
            starts.append(at)
            at = NSMaxRange(string.lineRange(for: NSRange(location: at, length: 0)))
        } while at < NSMaxRange(selected) && at < string.length
        let old = starts.map { ListPrefix(line(at: $0).text) }
        let removing = old.allSatisfy { $0?.kind == kind }
        var first = 0, total = 0
        // From the bottom up, so the lines still to do stay where they were.
        for (i, start) in starts.enumerated().reversed() {
            let prefix = removing ? "" : kind == .bullet ? ListPrefix.bullet : "\(i + 1). "
            let length = old[i]?.length ?? 0
            replace(NSRange(location: start, length: length), with: prefix)
            first = (prefix as NSString).length - length
            total += first
        }
        let start = max(starts[0], selected.location + first)
        select(NSRange(location: start, length: max(0, NSMaxRange(selected) + total - start)))
        refresh()
    }

    /// Steps in as you type: "- " starts a list, Return carries it on, and Return on an empty item
    /// or Delete right after a bullet ends it. Returns whether it took care of the edit.
    fileprivate func intercept(_ range: NSRange, _ typed: String) -> Bool {
        guard let view, let storage, view.undoManager?.isUndoing != true, view.undoManager?.isRedoing != true, NSMaxRange(range) <= storage.length else { return false }
        let line = line(at: range.location)
        let before = range.location - line.start
        let prefix = ListPrefix(line.text)
        switch typed {
        case " ":
            guard range.length == 0, before == 1, line.text.hasPrefix("-") || line.text.hasPrefix("*") else { return false }
            replace(NSRange(location: line.start, length: 1), with: ListPrefix.bullet)
            return true
        case "\n":
            guard let prefix, before >= prefix.length else { return false }
            if range.length == 0, (line.text as NSString).substring(from: prefix.length).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                replace(NSRange(location: line.start, length: prefix.length), with: "")
            } else {
                replace(range, with: "\n" + prefix.next)
            }
            return true
        case "":
            guard let prefix, range.length == 1, NSMaxRange(range) == line.start + prefix.length, selection.length == 0 else { return false }
            replace(NSRange(location: line.start, length: prefix.length), with: "")
            return true
        default:
            return false
        }
    }

    // ---------- the text view ----------

    private func line(at position: Int) -> (start: Int, text: String) {
        guard let string = storage?.string as NSString?, position <= string.length else { return (0, "") }
        let range = string.lineRange(for: NSRange(location: position, length: 0))
        return (range.location, string.substring(with: range))
    }

    private var storage: NSTextStorage? { view?.textStorage }

    #if os(macOS)
    private var selection: NSRange { view?.selectedRange() ?? NSRange() }

    private func select(_ range: NSRange) { view?.setSelectedRange(range) }

    private func replace(_ range: NSRange, with text: String) { view?.insertText(text, replacementRange: range) }
    #else
    private var selection: NSRange { view?.selectedRange ?? NSRange() }

    private func select(_ range: NSRange) { view?.selectedRange = range }

    private func replace(_ range: NSRange, with text: String) {
        guard let view, let from = view.position(from: view.beginningOfDocument, offset: range.location),
              let to = view.position(from: from, offset: range.length), let place = view.textRange(from: from, to: to) else { return }
        view.replace(place, withText: text)
        changed()
    }
    #endif
}

/// What both platforms' text views share: passing edits on to SwiftUI, and changes from it back.
fileprivate class RichTextCoordinator: NSObject {
    fileprivate var parent: RichTextView
    /// What the view holds, as SwiftUI last knew it.
    private var current = RichText()
    fileprivate var loading = false

    fileprivate init(_ parent: RichTextView) { self.parent = parent }

    /// Shows `content` if it isn't what's there already, such as a draft that has just arrived.
    fileprivate func load(_ content: RichText, into view: PlatformTextView, first: Bool = false) {
        guard first || content != current else { return }
        loading = true
        current = content
        let storage: NSTextStorage? = view.textStorage
        storage?.setAttributedString(Styling.styled(content))
        view.typingAttributes = Styling.plain
        // Undo would put back pieces of text that are no longer there.
        if let storage { view.undoManager?.removeAllActions(withTarget: storage) }
        view.undoManager?.removeAllActions(withTarget: view)
        #if os(macOS)
        // Coming back to an email, you carry on where the text ends.
        if first, let storage, storage.length > 0 {
            view.setSelectedRange(NSRange(location: storage.length, length: 0))
            // In the same font and color, too.
            var last = storage.attributes(at: storage.length - 1, effectiveRange: nil)
            last[.link] = nil
            view.typingAttributes = last
            // Not while SwiftUI is still putting the view up.
            DispatchQueue.main.async { [control = parent.control] in control.refresh() }
        }
        #endif
        loading = false
    }

    fileprivate func edited(_ view: PlatformTextView, composing: Bool) {
        // Mid-way through an accent or a Japanese word the text isn't final, and touching it would break it off.
        guard !loading, !composing else { return }
        let storage: NSTextStorage? = view.textStorage
        guard let storage else { return }
        storage.beginEditing()
        Styling.tidy(storage)
        storage.endEditing()
        let now = Styling.read(storage)
        guard now != current else { return }
        current = now
        parent.content = now
    }

    fileprivate func moved() {
        guard !loading else { return }
        parent.control.leaveLink()
        parent.control.refresh()
    }
}

#if os(macOS)
private struct RichTextView: NSViewRepresentable {
    @Binding var content: RichText
    let control: RichTextControl
    let onFiles: (([URL]) -> Void)?
    let onEscape: (() -> Void)?
    let minHeight: CGFloat
    let hugs: Bool

    func makeCoordinator() -> MacCoordinator { MacCoordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = WritingView(frame: .zero)
        view.control = control
        view.delegate = context.coordinator
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.drawsBackground = false
        view.isRichText = true
        view.importsGraphics = false
        view.usesFontPanel = false
        view.usesRuler = false
        view.allowsUndo = true
        view.isContinuousSpellCheckingEnabled = true
        view.allowedWritingToolsResultOptions = .plainText
        view.setAccessibilityLabel("Message")
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        control.view = view
        context.coordinator.load(content, into: view, first: true)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? WritingView else { return }
        context.coordinator.parent = self
        view.onFiles = onFiles
        control.view = view
        context.coordinator.load(content, into: view)
        view.isEditable = context.environment.isEnabled
    }

    /// As tall as its text when it's up to it to decide, which is how the reply box grows.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        if let height = proposal.height, !hugs { return CGSize(width: width, height: height) }
        guard let view = nsView.documentView as? NSTextView, let storage = view.textStorage else { return nil }
        let text = NSMutableAttributedString(attributedString: storage)
        // An empty last line counts too.
        if text.length == 0 || text.string.hasSuffix("\n") { text.append(NSAttributedString(string: " ", attributes: Styling.plain)) }
        let inner = width - 2 * (view.textContainer?.lineFragmentPadding ?? 5)
        let box = text.boundingRect(with: CGSize(width: max(inner, 1), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: width, height: min(ceil(box.height) + 4, proposal.height ?? .infinity))
    }
}

fileprivate final class MacCoordinator: RichTextCoordinator, NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        guard let view = notification.object as? NSTextView else { return }
        edited(view, composing: view.hasMarkedText())
        parent.control.refresh()
    }

    func textViewDidChangeSelection(_ notification: Notification) { moved() }

    func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
        guard !loading, !view.hasMarkedText(), let text else { return true }
        return !parent.control.intercept(range, text)
    }

    func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.cancelOperation(_:)), let escape = parent.onEscape else { return false }
        escape()
        return true
    }
}

private final class WritingView: NSTextView {
    var control: RichTextControl?
    var onFiles: (([URL]) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { control?.focused = true }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { control?.focused = false }
        return ok
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, control?.wantsFocus == true { DispatchQueue.main.async { [control] in control?.focus() } }
    }

    /// Asked before the menus, so ⌘B makes text bold here rather than showing the sidebar.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let keys = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let control, isEditable, window?.firstResponder === self, let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        switch (keys, key) {
        case (.command, "b"): control.toggle(.bold)
        case (.command, "i"): control.toggle(.italic)
        case (.command, "u"): control.toggle(.underline)
        case ([.command, .shift], "x"): control.toggle(.strike)
        case ([.command, .shift], "8"), ([.command, .shift], "*"): control.toggle(.bullet)
        case ([.command, .shift], "7"), ([.command, .shift], "&"): control.toggle(.number)
        // With nothing selected ⌘K stays the command palette.
        case (.command, "k") where selectedRange().length > 0: control.askForLink()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // Fonts and colors go by name here, which the formats other apps read have no place for. So text
    // copied or moved within Tern takes its own format along, and pastes just as it was.

    private static let own = NSPasteboard.PasteboardType("dev.tern.rich-text")

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.own] + super.writablePasteboardTypes }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [Self.own] + super.readablePasteboardTypes }

    override func preferredPasteboardType(from available: [NSPasteboard.PasteboardType], restrictedToTypesFrom allowed: [NSPasteboard.PasteboardType]?) -> NSPasteboard.PasteboardType? {
        if available.contains(Self.own), allowed?.contains(Self.own) ?? true { return Self.own }
        return super.preferredPasteboardType(from: available, restrictedToTypesFrom: allowed)
    }

    override func writeSelection(to board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == Self.own else { return super.writeSelection(to: board, type: type) }
        guard let textStorage, let data = try? JSONEncoder().encode(Styling.read(textStorage.attributedSubstring(from: selectedRange()))) else { return false }
        return board.setData(data, forType: type)
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == Self.own else { return super.readSelection(from: board, type: type) }
        guard let data = board.data(forType: type), let content = try? JSONDecoder().decode(RichText.self, from: data), let textStorage else { return false }
        // `insertText` would put all of it in the style at the cursor.
        let range = rangeForUserTextChange
        guard range.location != NSNotFound, shouldChangeText(in: range, replacementString: content.text) else { return false }
        textStorage.replaceCharacters(in: range, with: Styling.styled(content))
        didChangeText()
        setSelectedRange(NSRange(location: range.location + (content.text as NSString).length, length: 0))
        return true
    }

    // Files dropped on the text are attached; the text view would type out their paths.

    private func files(_ sender: any NSDraggingInfo) -> [URL] {
        guard onFiles != nil else { return [] }
        return sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + [.fileURL] }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        files(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let dropped = files(sender)
        guard !dropped.isEmpty else { return super.performDragOperation(sender) }
        onFiles?(dropped)
        return true
    }
}
#else
private struct RichTextView: UIViewRepresentable {
    @Binding var content: RichText
    let control: RichTextControl
    let onFiles: (([URL]) -> Void)?
    let onEscape: (() -> Void)?
    let minHeight: CGFloat
    let hugs: Bool

    func makeCoordinator() -> PhoneCoordinator { PhoneCoordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = WritingView(frame: .zero)
        view.control = control
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        // It grows with its text, and the form around it scrolls.
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.allowedWritingToolsResultOptions = .plainText
        view.accessibilityLabel = "Message"
        control.view = view
        control.changed = { [weak view, weak coordinator = context.coordinator] in
            if let view { coordinator?.textViewDidChange(view) }
        }
        context.coordinator.load(content, into: view, first: true)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        control.view = view
        context.coordinator.load(content, into: view)
        view.isEditable = context.environment.isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: max(minHeight, uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }
}

fileprivate final class PhoneCoordinator: RichTextCoordinator, UITextViewDelegate {
    func textViewDidChange(_ view: UITextView) {
        edited(view, composing: view.markedTextRange != nil)
        parent.control.refresh()
        view.invalidateIntrinsicContentSize()
        // After the form has made room for the new line.
        DispatchQueue.main.async { Self.reveal(view) }
    }

    func textViewDidChangeSelection(_ view: UITextView) { moved() }

    func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !loading, view.markedTextRange == nil else { return true }
        return !parent.control.intercept(range, text)
    }

    /// Keeps the line being written above the keyboard.
    private static func reveal(_ view: UITextView) {
        guard view.isFirstResponder, let caret = view.selectedTextRange?.end,
              let form = sequence(first: view.superview, next: { $0?.superview }).lazy.compactMap({ $0 as? UIScrollView }).first else { return }
        let rect = view.caretRect(for: caret)
        guard !rect.isInfinite, !rect.isNull else { return }
        form.scrollRectToVisible(form.convert(rect, from: view).insetBy(dx: 0, dy: -24), animated: false)
    }
}

private final class WritingView: UITextView {
    var control: RichTextControl?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { control?.focused = true }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { control?.focused = false }
        return ok
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, control?.wantsFocus == true { DispatchQueue.main.async { [control] in control?.focus() } }
    }
}
#endif

// ---------- the buttons ----------

/// The format buttons: beside the text on the Mac, above the keyboard on the phone.
struct FormatBar: View {
    let control: RichTextControl
    /// Closer together, to share a line with other buttons on the phone.
    var tight = false

    var body: some View {
        HStack(spacing: tight ? 0 : Self.spacing) {
            button("Bold", "bold", keys: "⌘B", on: control.active.contains(.bold)) { control.toggle(.bold) }
            button("Italic", "italic", keys: "⌘I", on: control.active.contains(.italic)) { control.toggle(.italic) }
            button("Underline", "underline", keys: "⌘U", on: control.active.contains(.underline)) { control.toggle(.underline) }
            button("Strikethrough", "strikethrough", keys: "⇧⌘X", on: control.active.contains(.strike)) { control.toggle(.strike) }
            Divider().frame(height: 16).padding(.horizontal, tight ? 3 : 0)
            button("Bulleted list", "list.bullet", keys: "⇧⌘8", on: control.list == .bullet) { control.toggle(.bullet) }
            button("Numbered list", "list.number", keys: "⇧⌘7", on: control.list == .number) { control.toggle(.number) }
            Divider().frame(height: 16).padding(.horizontal, tight ? 3 : 0)
            button("Link", "link", keys: "⌘K with text selected", on: control.active.contains(.link)) { control.askForLink() }
        }
        .buttonStyle(.plain)
    }

    #if os(macOS)
    private static let spacing: CGFloat = 2
    private static let size = CGSize(width: 26, height: 22)
    #else
    private static let spacing: CGFloat = 4
    private static let size = CGSize(width: 40, height: 40)
    #endif

    private func button(_ name: String, _ icon: String, keys: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .foregroundStyle(on ? Color.accentColor : Color.secondary)
                .frame(width: tight ? 34 : Self.size.width, height: Self.size.height)
                .background(on ? Color.accentColor.opacity(0.15) : Color.clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .help("\(name) (\(keys))")
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The same buttons as a menu, where there's no room for a row of them.
struct FormatMenu: View {
    let control: RichTextControl

    var body: some View {
        Menu {
            item("Bold", "bold", on: control.active.contains(.bold)) { control.toggle(.bold) }
            item("Italic", "italic", on: control.active.contains(.italic)) { control.toggle(.italic) }
            item("Underline", "underline", on: control.active.contains(.underline)) { control.toggle(.underline) }
            item("Strikethrough", "strikethrough", on: control.active.contains(.strike)) { control.toggle(.strike) }
            Divider()
            choices("Font", .font, usual: "Default", Looks.fonts.map { ($0.id, $0.name) })
            choices("Size", .size, usual: "Normal", Looks.sizes.map { ($0.id, $0.name) })
            choices("Text color", .color, usual: "Default", Looks.colors.map { ($0.id, $0.name) })
            choices("Highlight", .highlight, usual: "None", Looks.highlights.map { ($0.id, $0.name) })
            Divider()
            item("Bulleted list", "list.bullet", on: control.list == .bullet) { control.toggle(.bullet) }
            item("Numbered list", "list.number", on: control.list == .number) { control.toggle(.number) }
            Divider()
            Button("Link…", systemImage: "link") { control.askForLink() }
        } label: {
            Label("Format", systemImage: "textformat")
                .labelStyle(.iconOnly)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Format: ⌘B bold, ⌘I italic, ⌘U underline")
        .accessibilityLabel("Format")
    }

    private func choices(_ title: String, _ style: Mark.Style, usual: String, _ all: [(id: String, name: String)]) -> some View {
        Picker(title, selection: Binding(get: { control.chosen[style] }, set: { control.choose(style, $0) })) {
            Text(usual).tag(String?.none)
            ForEach(all, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
        }
        .pickerStyle(.menu)
    }

    private func item(_ name: String, _ icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { _ in action() })) { Label(name, systemImage: icon) }
    }
}
