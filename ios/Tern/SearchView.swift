import SwiftUI

/// What the search field finds, over the list it was pulled down from.
struct SearchResults: View {
    @Environment(AppModel.self) private var model
    let query: String
    @State private var results: [ThreadSummary] = []
    @State private var searched = false
    @State private var problem: String?

    var body: some View {
        List(results) { thread in
            NavigationLink(value: thread) {
                ThreadRow(thread: thread)
            }
        }
        .listStyle(.plain)
        .overlay {
            if let problem, results.isEmpty {
                ContentUnavailableView("Couldn't search", systemImage: "exclamationmark.triangle", description: Text(problem))
            } else if searched && results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if !searched {
                ContentUnavailableView("Search your mail", systemImage: "magnifyingglass", description: Text("Find a sender, a subject or words in a message."))
            }
        }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else {
                results = []
                searched = false
                problem = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            if let quick = await model.quickSearch(q), !Task.isCancelled, !quick.isEmpty {
                results = quick
                searched = true
            }
            // Gmail is asked once the typing stops: each such search can copy mail in.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            let full = await model.search(q)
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
}

extension View {
    /// Runs `open` when the list is pulled down well past its top and let go there. `ready` is true
    /// while letting go would do it, for the search field to say so.
    func pullToSearch(ready: Binding<Bool>, enabled: Bool, open: @escaping () -> Void) -> some View {
        modifier(PullToSearch(ready: ready, enabled: enabled, open: open))
    }
}

private struct PullToSearch: ViewModifier {
    @Binding var ready: Bool
    let enabled: Bool
    let open: () -> Void
    @State private var far = false
    @State private var touched = false

    func body(content: Content) -> some View {
        content
            // An empty list can be pulled too.
            .scrollBounceBehavior(.always)
            .onScrollGeometryChange(for: Bool.self) { Self.isFar($0) } action: { far = $1 }
            .onScrollPhaseChange { before, now, context in
                touched = now == .interacting
                // Only where the finger let go: a list that bounces off its top by itself doesn't count.
                if enabled, before == .interacting, now != .interacting, Self.isFar(context.geometry) { open() }
            }
            .onChange(of: enabled && touched && far) { ready = $1 }
            .sensoryFeedback(.impact(weight: .light), trigger: ready) { $1 }
    }

    /// The list gives less and less past its top, so this is about twice as far for the finger.
    private static func isFar(_ area: ScrollGeometry) -> Bool {
        area.contentOffset.y + area.contentInsets.top < -60
    }
}
