import SwiftUI

/// The main window: sections on the left, the mail list in the middle, the thread on the right.
struct MacMailWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        NavigationSplitView(columnVisibility: $ui.columns) {
            MacSidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        } content: {
            Group {
                if ui.sidebar == "review" {
                    MacReviewList()
                } else {
                    MacThreadList(threads: ui.visible(model))
                        .safeAreaInset(edge: .top, spacing: 0) { if ui.searchResults == nil { SplitTabBar() } }
                }
            }
            .navigationSplitViewColumnWidth(min: 320, ideal: 400, max: 560)
            .navigationTitle(ui.title(model: model))
        } detail: {
            if ui.sidebar == "review" {
                MacDraftPane()
            } else if let id = ui.selectedThread {
                MacReadingPane(threadId: id, cached: model.cachedDetail(id))
                    .id(id)
            } else {
                ContentUnavailableView("No message selected", systemImage: "envelope")
            }
        }
        .searchable(text: $ui.query, placement: .toolbar, prompt: "Search mail")
        .onSubmit(of: .search) { ui.runSearch(model: model) }
        .onChange(of: ui.query) {
            if ui.query.isEmpty { ui.searchResults = nil }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    ui.compose = ComposeContext()
                } label: {
                    Label("New Message", systemImage: "square.and.pencil")
                }
                .help("New message (C)")
            }
        }
        .sheet(item: $ui.compose) { context in
            MacComposer(context: context)
        }
        .confirmationDialog(
            "Snooze until",
            isPresented: Binding(get: { ui.snoozing != nil }, set: { if !$0 { ui.snoozing = nil } }),
            presenting: ui.snoozing
        ) { thread in
            ForEach(Snooze.options()) { option in
                Button(option.label) { ui.act(.snooze(option.date), on: thread, model: model) }
            }
        }
        .overlay(alignment: .bottom) { MacToast() }
        .overlay {
            if ui.paletteOpen { MacCommandPalette() }
        }
        .task { await loadLabels() }
        .onChange(of: model.sections) { Task { await loadLabels() } }
    }

    private func loadLabels() async {
        if let labels = try? await model.api.labels() { ui.labels = labels }
    }
}

// ---------- sidebar ----------

struct MacSidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        List(selection: Binding<String?>(get: { ui.sidebar }, set: { if let id = $0 { ui.choose(id, model: model) } })) {
            Label("Review", systemImage: "text.bubble")
                .badge(model.pendingCount)
                .tag("review")

            Section("Mail") {
                ForEach(MacUI.mailboxes, id: \.id) { box in
                    Label(box.name, systemImage: box.icon)
                        .badge(count(box.id))
                        .tag(box.id)
                }
            }

            if !ui.sortedLabels.isEmpty {
                Section("Sorted") {
                    ForEach(ui.sortedLabels) { label in
                        Label(label.name, systemImage: icon(for: label.name))
                            .badge(count("label:\(label.id)"))
                            .tag("label:\(label.id)")
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func count(_ id: String) -> Int {
        guard id == "inbox" || id.hasPrefix("label:") else { return 0 }
        return model.sections.first { $0.id == id }?.count ?? 0
    }

    private func icon(for name: String) -> String {
        switch name {
        case "Needs reply": "arrowshape.turn.up.left"
        case "Travel": "airplane"
        case "Receipts": "receipt"
        case "Newsletters": "newspaper"
        case "Notifications": "bell"
        case "Promos": "tag"
        default: "tag"
        }
    }
}

// ---------- the mail list ----------

struct MacThreadList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let threads: [ThreadSummary]
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var ui = ui
        List(threads, selection: $ui.selectedThread) { thread in
            MacThreadRow(thread: thread)
                .tag(thread.id)
                .contextMenu {
                    Button(thread.inInbox ? "Mark Done" : "Move to Inbox") { ui.done(thread, model: model) }
                    Button(thread.starred ? "Unstar" : "Star") { ui.toggleStar(thread, model: model) }
                    Button(thread.unread ? "Mark Read" : "Mark Unread") {
                        ui.act(thread.unread ? .read : .unread, on: thread, model: model)
                    }
                    Menu("Snooze") {
                        ForEach(Snooze.options()) { option in
                            Button(option.label) { ui.act(.snooze(option.date), on: thread, model: model) }
                        }
                    }
                    Divider()
                    Button("Reply") { ui.reply(thread.id, all: false, model: model) }
                    Button("Reply All") { ui.reply(thread.id, all: true, model: model) }
                }
        }
        .listStyle(.inset)
        .focused($focused)
        .onKeyPress(phases: .down) { press in
            ui.handleKey(press.characters, model: model)
        }
        .overlay {
            if threads.isEmpty && !model.loading {
                ContentUnavailableView(
                    ui.searchResults == nil ? "Nothing here" : "No matches",
                    systemImage: ui.searchResults == nil ? "tray" : "magnifyingglass"
                )
            }
        }
        .onAppear { keepSelection() }
        .task {
            // Put the keys on the list as soon as the window is up, so E, S, J and K work at once.
            try? await Task.sleep(for: .milliseconds(300))
            focused = true
        }
        .onChange(of: threads.map(\.id)) { keepSelection() }
        // Fetch the top of the list and the threads around the selection ahead of time,
        // so opening one (or moving with J and K) shows it at once.
        .task(id: threads.map(\.id)) { await model.preloadDetails(threads.prefix(10)) }
        .task(id: ui.selectedThread) {
            guard let i = threads.firstIndex(where: { $0.id == ui.selectedThread }) else { return }
            await model.preloadDetails(threads[max(0, i - 2)..<min(threads.count, i + 4)])
        }
        // Give the keys back to the list when ⌘K closes.
        .onChange(of: ui.paletteOpen) { if !ui.paletteOpen { focused = true } }
        .onChange(of: ui.listFocus) { focused = true }
    }

    /// On a Mac something is always open: keep the selection on a thread that's in the list.
    private func keepSelection() {
        if let id = ui.selectedThread, threads.contains(where: { $0.id == id }) { return }
        ui.selectedThread = threads.first?.id
    }
}

struct MacThreadRow: View {
    @Environment(MacUI.self) private var ui
    let thread: ThreadSummary

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(thread.unread ? Color.accentColor : Color.clear)
                .frame(width: 7, height: 7)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(thread.sender)
                        .fontWeight(thread.unread ? .semibold : .regular)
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
                        .foregroundStyle(.secondary)
                }
                Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                    .fontWeight(thread.unread ? .medium : .regular)
                    .lineLimit(1)
                Text(thread.snippet)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                let names = thread.labels.compactMap { ui.labelName($0) }
                if !names.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(names, id: \.self) { name in
                            MacChip(text: name)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct MacChip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(Color.accentColor)
            .background(Color.accentColor.opacity(0.14), in: .capsule)
    }
}
