import SwiftUI

/// Rich text the way the server keeps it: plain text, plus which stretches are bold, a link and so
/// on. Positions count UTF-16 units, as NSString does. Lists are lines that start with "• " or "1. ".
nonisolated struct Mark: Codable, Hashable {
    enum Style: String, Codable { case bold, italic, underline, strike, link }
    var start: Int
    var end: Int
    var style: Style
    /// Where a link goes.
    var href: String?

    var json: [String: Any] {
        var out: [String: Any] = ["start": start, "end": end, "style": style.rawValue]
        if let href { out["href"] = href }
        return out
    }
}

nonisolated struct RichText: Codable, Hashable {
    var text = ""
    var marks: [Mark] = []

    var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// For showing it in a Text view.
    var attributed: AttributedString {
        var out = AttributedString(text)
        for mark in marks {
            let from = String.Index(utf16Offset: mark.start, in: text), to = String.Index(utf16Offset: min(mark.end, text.utf16.count), in: text)
            guard from < to, let a = AttributedString.Index(from, within: out), let b = AttributedString.Index(to, within: out) else { continue }
            switch mark.style {
            case .bold: add(.stronglyEmphasized, to: &out, a..<b)
            case .italic: add(.emphasized, to: &out, a..<b)
            case .underline: out[a..<b].swiftUI.underlineStyle = Text.LineStyle.single
            case .strike: out[a..<b].swiftUI.strikethroughStyle = Text.LineStyle.single
            case .link: out[a..<b].link = mark.href.flatMap(URL.init(string:))
            }
        }
        return out
    }

    private func add(_ intent: InlinePresentationIntent, to text: inout AttributedString, _ range: Range<AttributedString.Index>) {
        // Bold and italic share one attribute, so each adds to what's there.
        for (old, part) in text[range].runs[\.inlinePresentationIntent] {
            text[part].inlinePresentationIntent = (old ?? []).union(intent)
        }
    }

    /// Turns what someone typed for a link into an address that works, or nil if it can't be one.
    static func link(_ typed: String) -> String? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        let lower = text.lowercased()
        if ["http://", "https://", "mailto:", "tel:"].contains(where: { lower.hasPrefix($0) }) { return URL(string: text)?.absoluteString }
        if text.contains("@"), !text.contains("/") { return URL(string: "mailto:\(text)")?.absoluteString }
        return text.contains(".") ? URL(string: "https://\(text)")?.absoluteString : nil
    }
}

/// The start of a line that makes it an item in a list.
nonisolated struct ListPrefix {
    enum Kind { case bullet, number }
    let kind: Kind
    /// How many UTF-16 units it takes up.
    let length: Int
    /// What the next line of the list starts with.
    let next: String

    static let bullet = "• "

    init?(_ line: String) {
        if line.hasPrefix(Self.bullet) {
            (kind, length, next) = (.bullet, 2, Self.bullet)
        } else if let match = line.prefixMatch(of: #/([0-9]{1,3})\. /#), let number = Int(match.1) {
            (kind, length, next) = (.number, match.0.utf16.count, "\(number + 1). ")
        } else {
            return nil
        }
    }
}
