import SwiftUI

/// Rich text the way the server keeps it: plain text, plus which stretches are bold, a link and so
/// on. Positions count UTF-16 units, as NSString does. Lists are lines that start with "• " or "1. ".
nonisolated struct Mark: Codable, Hashable {
    enum Style: String, Codable {
        case bold, italic, underline, strike, link, font, size, color, highlight
        /// One from a newer server. It's left alone, rather than keeping every draft from loading.
        case unknown

        init(from decoder: Decoder) throws {
            self = Style(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }
    var start: Int
    var end: Int
    var style: Style
    /// Where a link goes.
    var href: String?
    /// Which font, size, color or highlight, as `Looks` names them.
    var value: String?

    var json: [String: Any] {
        var out: [String: Any] = ["start": start, "end": end, "style": style.rawValue]
        if let href { out["href"] = href }
        if let value { out["value"] = value }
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
            guard let range = range(mark.start, mark.end, in: out) else { continue }
            switch mark.style {
            case .underline: out[range].swiftUI.underlineStyle = Text.LineStyle.single
            case .strike: out[range].swiftUI.strikethroughStyle = Text.LineStyle.single
            case .link: out[range].link = mark.href.flatMap(URL.init(string:))
            case .color: out[range].swiftUI.foregroundColor = Looks.color(mark.value)?.shown
            case .highlight: out[range].swiftUI.backgroundColor = Looks.highlight(mark.value)?.shown
            case .bold, .italic, .font, .size, .unknown: break
            }
        }
        // These are one attribute, so each stretch with any of them gets its own font.
        let lettering: Set<Mark.Style> = [.bold, .italic, .font, .size]
        let lettered = marks.filter { lettering.contains($0.style) }
        let cuts = Set(lettered.flatMap { [$0.start, $0.end] }).sorted()
        for (start, end) in zip(cuts, cuts.dropFirst()) {
            let on = lettered.filter { $0.start <= start && $0.end >= end }
            let family = on.first { $0.style == .font }?.value, size = on.first { $0.style == .size }?.value
            guard !on.isEmpty, let range = range(start, end, in: out) else { continue }
            let font = Looks.font(Timeless.body, family: family, size: size,
                                  bold: on.contains { $0.style == .bold }, italic: on.contains { $0.style == .italic })
            out[range].swiftUI.font = Font(font as CTFont)
        }
        return out
    }

    private func range(_ start: Int, _ end: Int, in styled: AttributedString) -> Range<AttributedString.Index>? {
        let length = text.utf16.count
        guard start >= 0, start < min(end, length) else { return nil }
        let from = String.Index(utf16Offset: start, in: text), to = String.Index(utf16Offset: min(end, length), in: text)
        guard let a = AttributedString.Index(from, within: styled), let b = AttributedString.Index(to, within: styled), a < b else { return nil }
        return a..<b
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
