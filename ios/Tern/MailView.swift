import SwiftUI

/// The one screen of the app. One glass slider along the bottom holds everything you move between:
/// Review and your sections. Pull the list down for search. Settings sits at the top, out of the way.
struct MailView: View {
    @Environment(AppModel.self) private var model
    @State private var compose: DraftWriter?
    @State private var reviewing = false
    @State private var searching = false
    @State private var query = ""
    @State private var showSettings = false
    @State private var showCalendar = false
    @State private var path: [ThreadSummary] = []
    @State private var picking = Picking()

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if reviewing {
                    ReviewView()
                } else {
                    ThreadList(threads: model.threads, swipeable: true, picking: picking)
                        .refreshable { await model.syncAndReload() }
                        .safeAreaBar(edge: .top) { SplitBar() }
                }
            }
            .opacity(searching ? 0 : 1)
            .accessibilityHidden(searching)
            .overlay {
                // Over the list, which keeps its place for when the search is done.
                if searching { SearchResults(query: query) }
            }
            // In the title's drawer: it goes away as the list scrolls, and a pull down brings it back.
            .searchable(text: $query, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search mail")
            .navigationTitle(picking.on ? picking.title : reviewing ? "Review" : model.mailboxTitle)
            .toolbarTitleMenu {
                // Another list would let go of what's selected.
                ForEach(picking.on ? [] : model.sections) { section in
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
                if picking.on {
                    PickToolbar(picking: picking, threads: model.threads)
                } else {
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
                    if !reviewing {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                picking.start()
                            } label: {
                                Image(systemName: "checkmark.circle")
                            }
                            .accessibilityLabel("Select")
                            .disabled(model.threads.isEmpty)
                        }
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
            }
            .safeAreaBar(edge: .bottom) {
                if !searching {
                    Group {
                        if picking.on { PickBar(picking: picking) } else { SectionBar(reviewing: $reviewing) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
            }
            .sheet(item: $compose) { writer in
                ComposerView(writer: writer)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showCalendar) {
                CalendarScreen()
            }
        }
        .onChange(of: searching) { if searching { picking.stop() } }
        .onChange(of: model.reopened?.id) {
            guard let taken = model.reopened else { return }
            model.reopened = nil
            compose = DraftWriter(taken, model: model)
        }
        .task {
            switch debugStartScreen() {
            case "review": reviewing = true
            case "settings": showSettings = true
            case "search": searching = true
            case "compose": debugCompose(model) { compose = $0 }
            case "calendar": showCalendar = true
            case "select":
                while model.threads.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                picking.start(with: Set(model.threads.prefix(3).map(\.id)))
            case "invite":
                while model.threads.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                path = model.threads.filter { $0.id == "demo-recruiter" }
            default: break
            }
            await model.loadReview()
        }
    }
}

/// Review and the sections, along the bottom.
struct SectionBar: View {
    @Environment(AppModel.self) private var model
    @Binding var reviewing: Bool

    private static let review = "tern:review"

    var body: some View {
        let waiting = model.pendingCount
        let review = SliderItem(id: Self.review, name: waiting > 0 ? "Review \(waiting)" : "Review",
                                symbol: waiting > 0 ? "text.bubble.fill" : "text.bubble")
        GlassSlider(title: "Section", items: [review] + model.sections.map { SliderItem(id: $0.id, name: $0.name) },
                    chosen: reviewing ? Self.review : model.mailbox) { id in
            reviewing = id == Self.review
            Task {
                if id == Self.review { await model.loadReview() } else { await model.select(mailbox: id) }
            }
        }
    }
}

/// The split inbox's tabs, above the list. Shows nothing when there's only one list to see.
struct SplitBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let tabs = model.visibleSplits
        if model.splitsOn, tabs.count > 1 {
            GlassSlider(title: "Split", items: tabs.map { tab in
                SliderItem(id: tab.id, name: tab.count > 0 ? "\(tab.name) \(tab.count.formatted())" : tab.name)
            }, chosen: model.activeSplit) { id in
                Task { await model.select(split: id) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }
}

struct ThreadList: View {
    @Environment(AppModel.self) private var model
    let threads: [ThreadSummary]
    var swipeable: Bool
    let picking: Picking
    @State private var snoozing: ThreadSummary?

    var body: some View {
        List(selection: picking.selection) {
            OfflineRow()
                .selectionDisabled()
            ForEach(threads) { thread in
                NavigationLink(value: thread) {
                    ThreadRow(thread: thread)
                }
                .contextMenu { if !picking.on { menu(thread) } }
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
        .environment(\.editMode, picking.mode)
        .onChange(of: threads.map(\.id)) { picking.keep(in: threads) }
        // Another list now, so nothing selected in the last one carries over.
        .onChange(of: model.listMailbox) { picking.stop() }
        .onDisappear { picking.stop() }
        .listStyle(.plain)
        // Rows fade out behind the glass, so its words stay readable.
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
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

    /// Holding a row: Select, which starts with it, and what the swipes do.
    @ViewBuilder
    private func menu(_ thread: ThreadSummary) -> some View {
        Button("Select", systemImage: "checkmark.circle") { picking.start(with: [thread.id]) }
        Divider()
        Button(thread.inInbox ? "Done" : "Move to Inbox", systemImage: thread.inInbox ? "checkmark" : "tray.and.arrow.down") {
            act(thread.inInbox ? .archive : .unarchive, on: thread)
        }
        Button(thread.starred ? "Unstar" : "Star", systemImage: thread.starred ? "star.slash" : "star") {
            act(thread.starred ? .unstar : .star, on: thread)
        }
        Button("Snooze", systemImage: "clock") { snoozing = thread }
        Button(thread.unread ? "Mark Read" : "Mark Unread", systemImage: thread.unread ? "envelope.open" : "envelope.badge") {
            act(thread.unread ? .read : .unread, on: thread)
        }
    }

    private func act(_ action: ThreadAction, on thread: ThreadSummary) {
        Task.immediate { await model.perform(action, on: thread) }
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
