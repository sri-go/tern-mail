import SwiftUI

/// The bar along the bottom: Review, Inbox and the split or section you used last, all in reach
/// without scrolling, and a button that lists every one of them.
struct SectionBar: View {
    @Environment(AppModel.self) private var model
    @Binding var reviewing: Bool
    /// The last place besides Inbox, kept for the next launch.
    @AppStorage("lastPlace") private var last = ""
    @State private var listing = false

    private static let review = "tern:review"

    private var chosen: String { reviewing ? Self.review : model.place }

    var body: some View {
        HStack(spacing: 10) {
            // Names too long to fit beside their counts go without them; the list has the counts.
            ViewThatFits(in: .horizontal) {
                slider(counts: true)
                slider(counts: false)
            }
            .frame(maxWidth: .infinity)
            .glassEffect(.regular, in: .capsule)
            .sensoryFeedback(.selection, trigger: chosen)
            listButton
        }
        .onChange(of: model.place, initial: true) {
            if model.place != "inbox" { last = model.place }
        }
        .task {
            guard debugStartScreen() == "sections" else { return }
            try? await Task.sleep(for: .seconds(4))
            listing = true
        }
    }

    /// Apple's segmented control: hold the thumb and it lifts into glass and slides with the finger.
    private func slider(counts: Bool) -> some View {
        let places = model.inboxPlaces.prefix(1) + [model.thirdPlace(last: last)].compactMap { $0 }
        return Picker("Section", selection: Binding(get: { chosen }, set: { open($0) })) {
            Image(systemName: model.pendingCount > 0 ? "text.bubble.fill" : "text.bubble")
                .accessibilityLabel(model.pendingCount > 0 ? "Review, \(model.pendingCount)" : "Review")
                .tag(Self.review)
            ForEach(places) { place in
                // Counts only on the lists you clear.
                Text(counts && place.inInbox && place.count > 0 ? "\(place.name) \(place.count.formatted())" : place.name)
                    .tag(place.id)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
    }

    private var listButton: some View {
        Button {
            listing = true
        } label: {
            Image(systemName: "list.bullet")
                .font(.body.weight(.medium))
                .frame(width: 48, height: 48)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("All Sections")
        .popover(isPresented: $listing) {
            PlaceList(chosen: chosen, review: Self.review) { id in
                listing = false
                open(id)
            }
            .presentationCompactAdaptation(.popover)
        }
    }

    private func open(_ id: String) {
        reviewing = id == Self.review
        Task {
            if id == Self.review { await model.loadReview() } else { await model.open(place: id) }
        }
    }
}

/// Everywhere the bar can go, each with how much is in it.
private struct PlaceList: View {
    @Environment(AppModel.self) private var model
    let chosen: String
    let review: String
    let open: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                row(review, "Review", icon: "text.bubble", count: model.pendingCount)
                // Under headings, since a split and a mailbox can share a name.
                if !model.splits.isEmpty { heading("Inbox") }
                ForEach(model.inboxPlaces) { row($0.id, $0.name, icon: $0.icon, count: $0.count) }
                if !model.splits.isEmpty { heading("All Mail") }
                ForEach(model.otherPlaces) { row($0.id, $0.name, icon: $0.icon, count: $0.count) }
            }
            .padding(.vertical, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 268)
    }

    private func heading(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
                .padding(.vertical, 6)
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.horizontal, 20)
    }

    private func row(_ id: String, _ name: String, icon: String, count: Int) -> some View {
        Button { open(id) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .frame(width: 24)
                Text(name)
                    .fontWeight(id == chosen ? .semibold : .regular)
                    .lineLimit(1)
                if id == chosen {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 8)
                if count > 0 {
                    Text(count.formatted())
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count > 0 ? "\(name), \(count)" : name)
        .accessibilityAddTraits(id == chosen ? [.isButton, .isSelected] : .isButton)
    }
}
