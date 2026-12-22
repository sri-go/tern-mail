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
    /// Runs `open` when the list is pulled down well past its top and let go. `ready` is true while
    /// letting go would do it, for the search field to say so.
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
    /// The finger came down with the list at its top, so this is a pull and not a scroll that ends there.
    @State private var fromTop = false

    func body(content: Content) -> some View {
        content
            // An empty list can be pulled too.
            .scrollBounceBehavior(.always)
            .onScrollGeometryChange(for: Bool.self) { Self.past($0) > Self.enough } action: { _, now in
                far = now
                // A quick pull lets go early and the list gets there by itself.
                if now, fromTop, !touched { search() }
            }
            .simultaneousGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { NSLog("PULLLOG touch \(Int($0.translation.height))") }.onEnded { NSLog("PULLLOG touch-end \(Int($0.translation.height))") })
            .task {
                var last = Date()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    if Date().timeIntervalSince(last) > 0.4 { NSLog("PULLLOG stalled \(Date().timeIntervalSince(last))") }
                    last = Date()
                }
            }
            .onScrollGeometryChange(for: Int.self) { Int(Self.past($0)) } action: { NSLog("PULLLOG past \($1)") }
            .onScrollPhaseChange { before, now, context in
                NSLog("PULLLOG phase \(before)>\(now) past \(Int(Self.past(context.geometry))) velocity \(context.velocity.map { Int($0.dy) } ?? 0) far \(far) fromTop \(fromTop)")
                let past = Self.past(context.geometry)
                if now == .interacting, before != .interacting { fromTop = past > -1 }
                touched = now == .interacting
                if before == .interacting, !touched, past > Self.enough { search() }
                if now == .idle { fromTop = false }
            }
            .onChange(of: enabled && touched && far) { ready = $1 }
            .sensoryFeedback(.impact(weight: .light), trigger: ready) { $1 }
    }

    private func search() {
        fromTop = false
        NSLog("PULLLOG search")
        if enabled { open() }
    }

    /// The list gives less and less past its top, so this is about twice as far for the finger.
    private static let enough: CGFloat = 48

    /// How far the list is pulled past its top. Less than zero once it's scrolled.
    private static func past(_ area: ScrollGeometry) -> CGFloat {
        -(area.contentOffset.y + area.contentInsets.top)
    }
}
