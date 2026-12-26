import SwiftUI

// Small pieces the Mac and the phone share.

/// The color of a label, so you know it before you read it. The person's own labels are gray.
struct LabelColors {
    let words: Color
    let ground: Color
    /// The small square in front of its name.
    let square: Color

    private init(words: Looks.ColorChoice, ground: Color, square: Color) { (self.words, self.ground, self.square) = (words.shown, ground, square) }

    static func of(_ name: String) -> LabelColors { SortCategory.allCases.first { $0.name == name }.flatMap { sorted[$0] } ?? plain }

    private static let plain = LabelColors(words: .init("gray", 0x5C5C5C, 0xB5B0A8), ground: .wash, square: Looks.ColorChoice("gray", 0xA19D97, 0x8E8B86).shown)
    private static let sorted: [SortCategory: LabelColors] = [
        .needsReply: LabelColors(words: .init("red", 0xC2260A, 0xFF9A82), ground: .paleRed, square: .needsYou),
        .travel: LabelColors(words: .init("blue", 0x1F6F9F, 0x9CCFEA), ground: .paleSea, square: .brightSea),
        .receipts: LabelColors(words: .init("yellow", 0x80560B, 0xE6B862), ground: .paleSand, square: .sand),
        .newsletters: LabelColors(words: .init("green", 0x1F5A41, 0x8CC9AA), ground: .palePine, square: .brightPine),
        .promos: LabelColors(words: .init("plum", 0x84446F, 0xDDA3C9), ground: Looks.ColorChoice("pale plum", 0xF6E9F1, 0x382833).shown,
                             square: Looks.ColorChoice("plum", 0xA65C8E, 0xCC8DB6).shown),
    ]
}

/// One label in its color.
struct LabelTag: View {
    let name: String

    var body: some View {
        let colors = LabelColors.of(name)
        Text(name)
            .font(Self.font)
            .foregroundStyle(colors.words)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(colors.ground)
            .fixedSize()
            .accessibilityLabel("Label: \(name)")
    }

    #if os(iOS)
    static let font = Font.tern(.caption)
    #else
    static let font = Font.tern(size: 11.5)
    #endif
}

/// In front of a label's name in a list of places.
struct LabelSquare: View {
    let name: String

    var body: some View {
        Rectangle()
            .fill(LabelColors.of(name).square)
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}

/// The labels on an email, on one line. A long name is cut short, and past `limit` the rest are a count.
struct LabelChips: View {
    let names: [String]
    var limit = 3

    var body: some View {
        // "+1" takes about the room of the label it hides, so one over the limit still shows.
        let shown = names.count > limit + 1 ? Array(names.prefix(limit)) : names
        HStack(spacing: 6) {
            ForEach(shown, id: \.self) { LabelTag(name: $0) }
            if shown.count < names.count {
                Text("+\(names.count - shown.count)")
                    .font(LabelTag.font)
                    .foregroundStyle(.softer)
                    .fixedSize()
                    .accessibilityLabel("and \(names.count - shown.count) more labels")
            }
        }
    }
}

/// A button's words, with a spinner over them while it works. The words keep their room, so the
/// button and what's beside it stay put.
struct BusyLabel: View {
    let title: String
    let busy: Bool

    var body: some View {
        Text(title)
            .opacity(busy ? 0 : 1)
            .overlay { if busy { ProgressView().controlSize(.small) } }
    }
}

/// What an empty list says when its mail couldn't be loaded, instead of claiming there is none.
struct LoadProblem: View {
    let problem: String
    let retry: () -> Void

    var body: some View {
        EmptyNote("Couldn't load your mail", problem) {
            Button("Try Again", action: retry)
        }
    }
}
