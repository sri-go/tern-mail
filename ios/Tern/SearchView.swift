import SwiftUI

/// Search, over the list it was pulled down from: a field with the keyboard up, filters to tap under it,
/// your last searches, and what it finds.
struct SearchScreen: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void
    @State private var query = debugSearchText()
    @State private var path: [ThreadSummary] = []
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack(path: $path) {
            SearchResults(query: MailQuery.ready(query), typed: query, again: again)
            .scrollDismissesKeyboard(.immediately)
            .safeAreaBar(edge: .top) { bar }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ThreadSummary.self) { ThreadDetailView(thread: $0) }
            .task {
                // Back from an email, what was found matters more than the keyboard.
                guard query.isEmpty else { return }
                // iOS can turn the field down while the screen is still coming in, so ask until it takes.
                for _ in 0..<20 where !typing {
                    typing = true
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        .task { await model.loadSearchHelp() }
        // Results show while you type, so a search counts once you've used one of them.
        .onChange(of: path) { before, now in
            if now.count > before.count { model.remember(search: query) }
        }
    }

    /// Runs an earlier search. It's whole, so the keyboard makes room for what it finds.
    private func again(_ search: String) {
        query = search
        model.remember(search: search)
        typing = false
        // The field can keep the keyboard when its text changes in the same moment.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var bar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    TextField("Search mail", text: $query)
                        .focused($typing)
                        // Or iOS brings the keyboard back with the results, over what was found.
                        .disabled(!path.isEmpty)
                        .submitLabel(.search)
                        .onSubmit { model.remember(search: query) }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityAddTraits(.isSearchField)
                    if !query.isEmpty {
                        Button {
                            query = ""
                            typing = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear")
                    }
                }
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .frame(minHeight: 44)
                .glassEffect(.regular.interactive(), in: .capsule)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 16)
            SearchChips(query: query) { suggestion in
                if model.recentSearches.contains(suggestion.text) { return again(suggestion.text) }
                query = suggestion.text
                typing = true
            }
        }
        .padding(.bottom, 8)
    }
}

/// What could come next in the search, in one row to slide along: whatever the word being typed is the
/// start of, then the common filters.
private struct SearchChips: View {
    @Environment(AppModel.self) private var model
    let query: String
    let choose: (SearchSuggestion) -> Void

    var body: some View {
        let suggestions = suggestions
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(suggestions) { suggestion in
                        Button { choose(suggestion) } label: {
                            Label(suggestion.title, systemImage: suggestion.icon)
                                .font(.subheadline)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .background(.fill.tertiary, in: .capsule)
                                // Taller than it looks, for the finger.
                                .padding(.vertical, 4)
                                .contentShape(.rect)
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityHint(suggestion.ready ? "Adds it to the search" : "Then type what to look for")
                    }
                }
            }
            .contentMargins(.horizontal, 16)
            .scrollIndicators(.hidden)
            // Kept when there's nothing to offer, so what's below stays put.
            .frame(minHeight: 44)
            // The best ones are at the start.
            .onChange(of: suggestions.first?.id) { _, first in
                if let first { scroller.scrollTo(first, anchor: .leading) }
            }
        }
    }

    private var suggestions: [SearchSuggestion] {
        let matches = SearchSuggestion.matches(query, people: model.contacts, labels: model.labels, limit: 6)
            + SearchSuggestion.recent(model.recentSearches, for: query, limit: query.isEmpty ? 0 : 2)
        var seen: Set<String> = []
        return (matches + SearchSuggestion.filters(for: query)).filter { seen.insert($0.id).inserted }
    }
}

/// What the search field finds, or your last searches before you type.
private struct SearchResults: View {
    @Environment(AppModel.self) private var model
    /// What can be searched for, without a filter that's still being typed.
    let query: String
    let typed: String
    let again: (String) -> Void
    @State private var results: [ThreadSummary] = []
    @State private var searched = false
    @State private var problem: String?

    var body: some View {
        List {
            if query.isEmpty {
                if typed.isEmpty, !model.recentSearches.isEmpty { recent }
            } else {
                ForEach(results) { thread in
                    NavigationLink(value: thread) {
                        ThreadRow(thread: thread)
                    }
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if query.isEmpty {
                if typed.isEmpty, model.recentSearches.isEmpty {
                    ContentUnavailableView("Search your mail", systemImage: "magnifyingglass", description: Text("Find a sender, a subject or words in a message."))
                }
            } else if let problem, results.isEmpty {
                ContentUnavailableView("Couldn't search", systemImage: "exclamationmark.triangle", description: Text(problem))
            } else if searched && results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .task(id: query) {
            guard !query.isEmpty else {
                results = []
                searched = false
                problem = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            if let quick = await model.quickSearch(query), !Task.isCancelled, !quick.isEmpty {
                results = quick
                searched = true
            }
            // Gmail is asked once the typing stops: each such search can copy mail in.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let full = await model.search(query)
            guard !Task.isCancelled else { return }
            switch full {
            case .success(let found):
                results = found
                problem = nil
            case .failure(let error):
                // What this server already had stays up.
                problem = error.message
            }
            searched = true
        }
    }

    private var recent: some View {
        Section {
            ForEach(model.recentSearches.prefix(10), id: \.self) { search in
                Button { again(search) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "clock")
                            .foregroundStyle(.secondary)
                        Text(search)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 28)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .swipeActions {
                    Button("Remove", role: .destructive) { model.forget(search: search) }
                }
            }
        } header: {
            HStack {
                Text("Recent")
                Spacer()
                Button("Clear") { model.forget() }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                    .accessibilityLabel("Clear recent searches")
            }
        }
    }
}

/// How far the list is being pulled down to search, for the bar that shows it.
@Observable
final class SearchPull {
    /// Only while a finger pulls it, or lets go of a pull: a flick that bounces off the top shows no bar.
    fileprivate(set) var distance: CGFloat = 0
    /// Letting go now opens search.
    fileprivate(set) var ready = false

    /// The list gives less and less past its top, so this is about twice as far for the finger.
    static let enough: CGFloat = 48
}

extension View {
    /// Runs `open` when the list is pulled down well past its top and let go.
    func pullToSearch(_ pull: SearchPull, enabled: Bool, open: @escaping () -> Void) -> some View {
        modifier(PullToSearch(pull: pull, enabled: enabled, open: open))
    }
}

private struct PullToSearch: ViewModifier {
    let pull: SearchPull
    let enabled: Bool
    let open: () -> Void
    @State private var touched = false
    /// The finger came down with the list at its top, so this is a pull and not a scroll that ends there.
    @State private var fromTop = false

    func body(content: Content) -> some View {
        content
            // An empty list can be pulled too.
            .scrollBounceBehavior(.always)
            .onScrollGeometryChange(for: CGFloat.self) { max(0, Self.past($0)) } action: { before, now in
                show(now)
                // A quick pull lets go early and the list gets there by itself.
                if now > SearchPull.enough, before <= SearchPull.enough, fromTop, !touched { search() }
            }
            .onScrollPhaseChange { before, now, context in
                let past = Self.past(context.geometry)
                if now == .interacting, before != .interacting { fromTop = past > -1 }
                touched = now == .interacting
                if before == .interacting, !touched, past > SearchPull.enough { search() }
                if now == .idle { fromTop = false }
                show(past)
            }
            // Turned to another page in the middle of a pull.
            .onDisappear {
                if touched || fromTop { show(0) }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: pull.ready) { $1 }
            // VoiceOver has no bar to find, and can't pull.
            .accessibilityAction(named: "Search") { search() }
    }

    private func show(_ past: CGFloat) {
        let distance = enabled && (touched || fromTop) ? max(0, past) : 0
        if pull.distance != distance { pull.distance = distance }
        let ready = touched && distance > SearchPull.enough
        if pull.ready != ready { pull.ready = ready }
    }

    private func search() {
        fromTop = false
        show(0)
        if enabled { open() }
    }

    /// How far the list is pulled past its top. Less than zero once it's scrolled.
    private static func past(_ area: ScrollGeometry) -> CGFloat {
        -(area.contentOffset.y + area.contentInsets.top)
    }
}

/// The search bar that a pull brings in, in the space it opens between the buttons and the title.
struct PulledBar: View {
    let pull: SearchPull

    /// The navigation bar's buttons, which the space opens under.
    private static let buttons: CGFloat = 54
    private static let height: CGFloat = 44

    var body: some View {
        if pull.distance > 0 {
            // Clear until there's nearly room for it, so it never covers the title.
            let shown = min(1, max(0, (pull.distance - 24) / (SearchPull.enough - 24)))
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                Text(pull.ready ? "Release to search" : "Pull to search")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: Self.height)
            .background(.fill.tertiary, in: .capsule)
            .scaleEffect(min(1, pull.distance / Self.height))
            .opacity(shown)
            .padding(.horizontal, 16)
            .offset(y: Self.buttons + (pull.distance - Self.height) / 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
