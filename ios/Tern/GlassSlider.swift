import SwiftUI

/// One choice on a `GlassSlider`.
struct SliderItem: Identifiable, Hashable {
    let id: String
    /// What VoiceOver says, and what shows when there's no symbol.
    let name: String
    var symbol: String?
}

/// Apple's segmented control, able to be wider than the screen: the thumb and its Liquid Glass are
/// the system's own. Hold the thumb and it lifts into glass and slides with the finger; swipe
/// anywhere else and the bar slides instead, when it doesn't all fit; a tap opens a segment.
///
/// The control takes every touch it's given as a drag of its thumb, so it's only given those that
/// start there. Clear buttons over the other segments take their taps and leave swipes to the
/// scroll view.
struct GlassSlider: View {
    let title: String
    let items: [SliderItem]
    let chosen: String
    let open: (String) -> Void

    @State private var position = ScrollPosition(edge: .leading)
    /// How wide all the segments are together, and how much of that shows.
    @State private var full: CGFloat = 0
    @State private var shown: CGFloat = 0

    var body: some View {
        ScrollView(.horizontal) {
            FillWidth(least: shown) {
                Picker(title, selection: Binding(get: { chosen }, set: { open($0) })) {
                    ForEach(items) { item in
                        if let symbol = item.symbol {
                            Image(systemName: symbol).tag(item.id)
                        } else {
                            Text(item.name).tag(item.id)
                        }
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.large)
            }
            .accessibilityHidden(true)
            .overlay {
                HStack(spacing: 0) {
                    ForEach(items) { item in
                        Button { open(item.id) } label: {
                            Color.clear.contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .allowsHitTesting(item.id != chosen)
                        .accessibilityLabel(item.name)
                        .accessibilityAddTraits(item.id == chosen ? .isSelected : [])
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { full = $0 }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollPosition($position)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { shown = $0 }
        .clipShape(.capsule)
        .glassEffect(.regular, in: .capsule)
        .onChange(of: chosen) { withAnimation(Motion.quick) { reveal() } }
        // The segments arrive after the first look, and can change with new mail.
        .onChange(of: full) { reveal() }
        .sensoryFeedback(.selection, trigger: chosen)
    }

    /// Brings the chosen segment to the middle, or as near as the ends allow, so its neighbours show.
    private func reveal() {
        guard full > shown, let i = items.firstIndex(where: { $0.id == chosen }) else { return }
        let middle = (CGFloat(i) + 0.5) * full / CGFloat(items.count)
        position.scrollTo(x: min(max(middle - shown / 2, 0), full - shown))
    }
}

/// Gives its content the width it asks for, or `least` when that's wider.
private struct FillWidth: Layout {
    let least: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(.unspecified)
        return CGSize(width: max(ideal.width, least), height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
