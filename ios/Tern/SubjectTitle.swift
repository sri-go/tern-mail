#if os(iOS)
import SwiftUI

/// The subject at the top of an open email. Opened from its row, it grows from the words there, each finding its
/// own place; going back, they return.
struct SubjectTitle: View {
    let subject: String
    /// 0 with the words on the row, 1 with them here.
    let grown: CGFloat
    /// Where the row has the subject, on the screen.
    let row: CGRect?
    /// Where this is on the screen, once it's known.
    let placed: (CGRect) -> Void
    /// Where it is on the screen.
    @State private var frame = CGRect.zero

    /// A long subject is set smaller, so it still leaves room for the email.
    private var size: CGFloat { subject.count > 70 ? 28 : subject.count > 34 ? 36 : TypeSize.subject }

    var body: some View {
        words
            .bigTitle(size)
            .lineSpacing(-2)
            .fixedSize(horizontal: false, vertical: true)
            .textRenderer(WordFlight(grown: row == nil ? 1 : grown, starts: starts, space: (" " as NSString).size(withAttributes: rowFont).width,
                                     scale: UIFont.preferredFont(forTextStyle: .body).pointSize / size))
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                // Before the page is put on the screen, it's measured around the screen's corner.
                guard $0.minX >= 0 else { return }
                frame = $0
                placed($0)
            }
            .accessibilityAddTraits(.isHeader)
    }

    private var words: Text {
        let parts = subject.split(separator: " ", omittingEmptySubsequences: true)
        return parts.enumerated().reduce(Text(verbatim: "")) { text, part in
            let (i, word) = part
            return Text("\(text)\(Text(verbatim: i == 0 ? String(word) : " " + word).customAttribute(WordNumber(number: i)))")
        }
    }

    private var rowFont: [NSAttributedString.Key: Any] { [.font: UIFont.preferredFont(forTextStyle: .body)] }

    /// The left end and the middle of each word on the row, from this title's own corner.
    private var starts: [CGPoint] {
        guard let row, frame != .zero else { return [] }
        var before = ""
        return subject.split(separator: " ", omittingEmptySubsequences: true).map { word in
            let x = (before as NSString).size(withAttributes: rowFont).width
            before += before.isEmpty ? String(word) : " " + word
            // What didn't fit on the row comes from the end of it.
            return CGPoint(x: row.minX - frame.minX + min(x, row.width), y: row.midY - frame.minY)
        }
    }
}

private struct WordNumber: TextAttribute {
    let number: Int
}

private struct WordFlight: TextRenderer, Animatable {
    var grown: CGFloat
    let starts: [CGPoint]
    /// How wide a space is on the row.
    let space: CGFloat
    let scale: CGFloat

    var animatableData: CGFloat {
        get { grown }
        set { grown = newValue }
    }

    /// The words fly in from outside the title.
    var displayPadding: EdgeInsets {
        grown < 1 && !starts.isEmpty ? EdgeInsets(top: 300, leading: 40, bottom: 900, trailing: 40) : EdgeInsets()
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for (i, run) in line.enumerated() {
                guard grown < 1, let word = run[WordNumber.self], starts.indices.contains(word.number) else {
                    context.draw(run)
                    continue
                }
                let home = run.typographicBounds.rect
                var start = starts[word.number]
                // A word comes with the space before it, but one that starts a line has left it on the line above.
                if i == 0, word.number > 0 { start.x += space }
                let left = 1 - grown, size = scale + (1 - scale) * grown
                var place = context
                place.translateBy(x: home.minX + (start.x - home.minX) * left, y: home.midY + (start.y - home.midY) * left)
                place.scaleBy(x: size, y: size)
                place.translateBy(x: -home.minX, y: -home.midY)
                place.draw(run)
            }
        }
    }
}
#endif
