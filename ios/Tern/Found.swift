import SwiftUI

/// The words of an email around what was searched for, with that underlined.
enum Found {
    static func around(_ query: String, in text: String) -> AttributedString {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Without the filters, such as from:, which aren't in the text.
        let words = query.split(whereSeparator: \.isWhitespace).filter { !$0.contains(":") }
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { $0.count > 1 }
        let hits = words.compactMap { flat.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) }
        guard let first = hits.min(by: { $0.lowerBound < $1.lowerBound }) else { return AttributedString(flat) }
        var shown = flat[...]
        // From a few words before it, so it's on the line.
        if flat.distance(from: flat.startIndex, to: first.lowerBound) > 24 {
            let near = flat.index(first.lowerBound, offsetBy: -18)
            shown = flat[(flat[near...].firstIndex(of: " ").map { flat.index(after: $0) } ?? near)...]
        }
        var out = AttributedString(String(shown))
        for word in words {
            if let range = out.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
                out[range].underlineStyle = .single
            }
        }
        return out
    }
}
