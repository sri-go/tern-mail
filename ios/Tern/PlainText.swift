import Foundation

nonisolated enum PlainText {
    /// Turns an HTML email into readable plain text without rendering it.
    static func fromHTML(_ html: String) -> String {
        var s = html
        // Drop whole blocks that hold no readable text.
        for tag in ["style", "script", "head", "title"] {
            s = s.replacingOccurrences(of: "<\(tag)[^>]*>[\\s\\S]*?</\(tag)>", with: "", options: [.regularExpression, .caseInsensitive])
        }
        // Line breaks for block elements, then strip every remaining tag.
        s = s.replacingOccurrences(of: "<(br|/p|/div|/li|/tr|/h[1-6])[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<li[^>]*>", with: "• ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&rsquo;": "’", "&lsquo;": "‘", "&rdquo;": "”", "&ldquo;": "“", "&mdash;": "—", "&ndash;": "–", "&hellip;": "…"]
        for (entity, char) in entities { s = s.replacingOccurrences(of: entity, with: char) }
        s = s.replacingOccurrences(of: "[ \\t]+\\n", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where the earlier emails quoted below an answer start. The same rules as the Worker's (src/worker/replies.ts).
    private static let history = [
        // "On Tue, Dec 22, 2026 at 9:14 AM Dan <dan@example.org> wrote:", which can wrap onto a second line.
        "(?m)^[ \\t>]*On [^\\n]{4,200}(\\n[^\\n]{0,200})?\\bwrote:[ \\t]*$",
        "(?im)^[ \\t]*-{2,}[ \\t]*(Original|Forwarded) message[ \\t]*-{2,}",
        "(?m)^[ \\t]*\\*?From:\\*? [^\\n]+\\n[ \\t]*\\*?(Sent|Date|To):",
    ]

    /// An email's text without the earlier emails quoted below it. One that answers between the quoted lines stays whole.
    static func withoutHistory(_ text: String) -> String {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n")
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cut = history.compactMap({ text.range(of: $0, options: .regularExpression)?.lowerBound }).min() else { return whole }
        let above = text[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
        let between = text[cut...].range(of: "(?m)^[ \\t]*>[^\\n]*\\n(?:[ \\t]*\\n)*[ \\t]*[^>\\s]", options: .regularExpression) != nil
        return above.isEmpty || between ? whole : above
    }
}
