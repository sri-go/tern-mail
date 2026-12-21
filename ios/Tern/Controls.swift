import SwiftUI

// Small pieces the Mac and the phone share.

/// The labels on an email, as small capsules on one line. A long name is cut short rather than
/// wrapping inside its capsule, and past `limit` the rest are a count.
struct LabelChips: View {
    let names: [String]
    var limit = 3

    var body: some View {
        // "+1" takes about the room of the label it hides, so one over the limit still shows.
        let shown = names.count > limit + 1 ? Array(names.prefix(limit)) : names
        HStack(spacing: 4) {
            ForEach(shown, id: \.self) { name in
                Text(name)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .foregroundStyle(Color.accentColor)
                    .background(Color.accentColor.opacity(0.14), in: .capsule)
            }
            if shown.count < names.count {
                Text("+\(names.count - shown.count)")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityLabel("and \(names.count - shown.count) more labels")
            }
        }
        .font(.caption2.weight(.medium))
        .lineLimit(1)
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
        ContentUnavailableView {
            Label("Couldn't load your mail", systemImage: "exclamationmark.triangle")
        } description: {
            Text(problem)
        } actions: {
            Button("Try Again", action: retry)
        }
    }
}
