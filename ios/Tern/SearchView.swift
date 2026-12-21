import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [ThreadSummary] = []
    @State private var searched = false
    @State private var problem: String?
    /// Starts true, so opening Search puts the cursor in the field.
    @State private var typing = true

    var body: some View {
        NavigationStack {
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
            .navigationTitle("Search")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: ThreadSummary.self) { thread in
                ThreadDetailView(thread: thread)
            }
            .searchable(text: $query, isPresented: $typing, prompt: "Mail")
            // Keeps Done in reach while typing.
            .searchPresentationToolbarBehavior(.avoidHidingContent)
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
}
