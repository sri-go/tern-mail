import SwiftUI

/// The one screen of the app. One glass row along the bottom holds everything you move between:
/// Review and your sections in Apple's segmented control, with search in a circle beside it.
/// Settings sits at the top, out of the way.
struct MailView: View {
    @Environment(AppModel.self) private var model
    @State private var compose: DraftWriter?
    @State private var reviewing = false
    @State private var showSearch = false
    @State private var showSettings = false
    @State private var showCalendar = false
    @State private var path: [ThreadSummary] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if reviewing {
                    ReviewView()
                } else {
                    ThreadList(threads: model.threads, swipeable: true)
                        .refreshable { await model.syncAndReload() }
                        .safeAreaBar(edge: .top) { SplitTabBar() }
                }
            }
            .navigationTitle(reviewing ? "Review" : model.mailboxTitle)
            .toolbarTitleMenu {
                ForEach(model.sections) { section in
                    Button {
                        reviewing = false
                        Task { await model.select(mailbox: section.id) }
                    } label: {
                        Text(section.count > 0 ? "\(section.name)  \(section.count.formatted())" : section.name)
                    }
                }
            }
            .navigationDestination(for: ThreadSummary.self) { thread in
                ThreadDetailView(thread: thread)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showCalendar = true
                    } label: {
                        Image(systemName: "calendar")
                    }
                    .accessibilityLabel("Calendar")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        compose = DraftWriter(ComposeContext(), model: model)
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New message")
                }
            }
            .safeAreaBar(edge: .bottom) {
                HStack(spacing: 10) {
                    SectionControl(reviewing: $reviewing)
                    Button {
                        showSearch = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.callout.weight(.semibold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Search")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
            .sheet(item: $compose) { writer in
                ComposerView(writer: writer)
            }
            .sheet(isPresented: $showSearch) {
                SearchView()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showCalendar) {
                CalendarScreen()
            }
        }
        .onChange(of: model.reopened?.draftId) {
            guard let taken = model.reopened else { return }
            model.reopened = nil
            compose = DraftWriter(taken, model: model)
        }
        .task {
            switch debugStartScreen() {
            case "review": reviewing = true
            case "settings": showSettings = true
            case "search": showSearch = true
            case "compose": debugCompose(model) { compose = $0 }
            case "calendar": showCalendar = true
            case "invite":
                while model.threads.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                path = model.threads.filter { $0.id == "demo-recruiter" }
            default: break
            }
            await model.loadReview()
        }
    }
}

/// Review and the sections, drawn by Apple's segmented control so the thumb and its glass are the
/// system's own. Its segments share one width, enough for the longest name, so it's wider than a
/// phone and slides sideways. The control would take every swipe as a drag of its thumb, so it only
/// draws: a clear button over each segment takes the taps and leaves swipes to the scroll view.
struct SectionControl: View {
    @Environment(AppModel.self) private var model
    @Binding var reviewing: Bool

    private static let review = "tern:review"
    @State private var position = ScrollPosition(edge: .leading)
    /// How wide all the segments are together, and how much of that shows.
    @State private var full: CGFloat = 0
    @State private var shown: CGFloat = 0

    private var chosen: String { reviewing ? Self.review : model.mailbox }

    var body: some View {
        let reviewName = model.pendingCount > 0 ? "Review \(model.pendingCount)" : "Review"
        ScrollView(.horizontal) {
            Picker("Section", selection: .constant(chosen)) {
                Image(systemName: model.pendingCount > 0 ? "text.bubble.fill" : "text.bubble")
                    .tag(Self.review)
                ForEach(model.sections) { section in
                    Text(section.name).tag(section.id)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay {
                HStack(spacing: 0) {
                    segment(Self.review, name: reviewName)
                    ForEach(model.sections) { segment($0.id, name: $0.name) }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { full = $0 }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollPosition($position)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { shown = $0 }
        .clipShape(.capsule)
        .onChange(of: chosen) { withAnimation(Motion.quick) { reveal() } }
        // The sections arrive after the first look, and can change with new mail.
        .onChange(of: full) { reveal() }
        .sensoryFeedback(.selection, trigger: chosen)
    }

    private func segment(_ id: String, name: String) -> some View {
        Button { open(id) } label: {
            Color.clear.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(id == chosen ? .isSelected : [])
    }

    private func open(_ id: String) {
        if id == Self.review {
            reviewing = true
            Task { await model.loadReview() }
        } else {
            reviewing = false
            Task { await model.select(mailbox: id) }
        }
    }

    /// Brings the chosen segment to the middle, or as near as the ends allow, so its neighbours show.
    private func reveal() {
        let ids = [Self.review] + model.sections.map(\.id)
        guard full > shown, let i = ids.firstIndex(of: chosen) else { return }
        let middle = (CGFloat(i) + 0.5) * full / CGFloat(ids.count)
        position.scrollTo(x: min(max(middle - shown / 2, 0), full - shown))
    }
}

struct ThreadList: View {
    @Environment(AppModel.self) private var model
    let threads: [ThreadSummary]
    var swipeable: Bool
    @State private var snoozing: ThreadSummary?

    var body: some View {
        List {
            ForEach(threads) { thread in
                NavigationLink(value: thread) {
                    ThreadRow(thread: thread)
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if swipeable {
                        // As a destructive button the row carries on off the edge with the swipe,
                        // instead of sliding back first. Only where Done takes it off the list.
                        Button(role: leaves(thread) ? .destructive : nil) {
                            Task.immediate { await model.perform(.archive, on: thread) }
                        } label: {
                            Label("Done", systemImage: "checkmark")
                        }
                        .tint(.green)
                        Button {
                            Task.immediate { await model.perform(thread.starred ? .unstar : .star, on: thread) }
                        } label: {
                            Label(thread.starred ? "Unstar" : "Star", systemImage: thread.starred ? "star.slash" : "star")
                        }
                        .tint(.yellow)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    if swipeable {
                        Button {
                            snoozing = thread
                        } label: {
                            Label("Snooze", systemImage: "clock")
                        }
                        .tint(.orange)
                        Button {
                            Task.immediate { await model.perform(thread.unread ? .read : .unread, on: thread) }
                        } label: {
                            Label(thread.unread ? "Read" : "Unread", systemImage: thread.unread ? "envelope.open" : "envelope.badge")
                        }
                        .tint(.blue)
                    }
                }
            }
        }
        .listStyle(.plain)
        // Fetch the top of the list ahead of time, so opening a thread shows it at once.
        .task(id: threads.map(\.id)) { await model.preloadDetails(threads.prefix(10)) }
        .overlay {
            if threads.isEmpty, !model.loading, let problem = model.loadProblem {
                LoadProblem(problem: problem) { Task { await model.refreshAll() } }
            } else if threads.isEmpty && !model.loading {
                ContentUnavailableView("All clear", systemImage: "checkmark.circle", description: Text("Nothing in \(model.mailboxTitle) right now."))
            } else if threads.isEmpty {
                LoadingIndicator()
            }
        }
        .confirmationDialog("Snooze until", isPresented: Binding(get: { snoozing != nil }, set: { if !$0 { snoozing = nil } }), titleVisibility: .visible) {
            ForEach(Snooze.options()) { option in
                Button(option.label) {
                    if let thread = snoozing {
                        Task { await model.perform(.snooze(option.date), on: thread) }
                    }
                    snoozing = nil
                }
            }
        }
    }

    private func leaves(_ thread: ThreadSummary) -> Bool {
        !AppModel.belongs(AppModel.predicted(thread, .archive), in: model.mailbox)
    }
}

struct ThreadRow: View {
    @Environment(AppModel.self) private var model
    let thread: ThreadSummary

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(thread.unread ? Color.accentColor : .clear)
                .frame(width: 8, height: 8)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(thread.sender)
                        .font(.subheadline.weight(thread.unread ? .semibold : .regular))
                        .lineLimit(1)
                    if thread.messageCount > 1 {
                        Text("\(thread.messageCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if thread.starred {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                    }
                    Text(Fmt.short(thread.lastMessageAt))
                        .font(.caption)
                        .fixedSize()
                        .foregroundStyle(.secondary)
                }
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .font(.subheadline.weight(thread.unread ? .semibold : .regular))
                    .lineLimit(1)
                Text(thread.snippet)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                let names = thread.labels.compactMap { model.labelName($0) }
                if !names.isEmpty {
                    LabelChips(names: names)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
