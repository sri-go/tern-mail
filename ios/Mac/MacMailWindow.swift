import SwiftUI

/// The main window: sections on the left, the mail list in the middle, the thread on the right.
struct MacMailWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @EnvironmentObject private var updater: MacUpdater

    var body: some View {
        @Bindable var ui = ui
        NavigationSplitView(columnVisibility: Binding(get: { ui.columns }, set: { new in
            let e = NSApp.currentEvent
            NSLog("DBG write \(String(describing: new).suffix(60)) event \(e.map { "\($0.type.rawValue)" } ?? "nil") buttons \(NSEvent.pressedMouseButtons)")
            if (UserDefaults.standard.string(forKey: "variant") ?? "").contains("bind"), new == .all, ui.columns != .all,
               ![.leftMouseDown, .leftMouseUp, .keyDown].contains(e?.type ?? .mouseMoved) { NSLog("DBG refused"); return }
            ui.columns = new
        })) {
            MacSidebar()
                .safeAreaInset(edge: .bottom, spacing: 0) { MacRelaunchRow() }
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
            } else if model.loading {
                Color.clear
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
                    ui.write(model: model)
                } label: {
                    Label("New Message", systemImage: "square.and.pencil")
                }
                .help("New message (C)")
            }
            // The sidebar has this at its foot; it starts hidden, so show it here then.
            if ui.columns != .all, let relaunch = updater.relaunch {
                ToolbarItem(placement: .primaryAction) {
                    Button("Relaunch to update", action: relaunch)
                        .disabled(ui.hasUnsentText)
                        .help(ui.relaunchHelp)
                }
            }
        }
        .sheet(item: $ui.compose) { writer in
            MacComposer(writer: writer)
        }
        .onChange(of: model.reopened?.draftId) {
            guard let taken = model.reopened else { return }
            model.reopened = nil
            ui.compose = DraftWriter(taken, model: model)
        }
        .confirmationDialog(
            "Snooze until",
            isPresented: Binding(get: { ui.snoozing != nil }, set: { if !$0 { ui.snoozing = nil } }),
            presenting: ui.snoozing
        ) { thread in
            ForEach(Snooze.options()) { option in
                Button(option.label) { ui.act({ _ in .snooze(option.date) }, on: ui.targets(thread, model: model), model: model) }
            }
        }
        .overlay(alignment: .leading) { MacHoverSidebar() }
        .overlay(alignment: .bottomLeading) { MacToast() }
        .overlay {
            ZStack {
                if ui.paletteOpen { MacCommandPalette().transition(.opacity) }
            }
            .allowsHitTesting(ui.paletteOpen)
            .animation(Motion.fade, value: ui.paletteOpen)
        }
        .task { await loadLabels() }
        // Label names change only when the set of labels does, not with every unread count.
        .onChange(of: model.sections.map(\.id)) { Task { await loadLabels() } }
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
        ScrollViewReader { scroller in
        List(selection: $ui.selectedThread) {
            ForEach(MailStacks.group(threads), id: \.[0].id) { group in
                if group.count > 1 && !ui.openStacks.contains(group[0].id) {
                    MacStackRow(threads: group)
                        .tag(group[0].id)
                        .contextMenu { menu(for: group[0], acting: group) }
                        // A second click on a selected stack opens it, as Return does.
                        .simultaneousGesture(TapGesture().onEnded {
                            if ui.selectedThread == group[0].id {
                                withAnimation(Motion.move) { _ = ui.openStacks.insert(group[0].id) }
                            }
                        })
                } else if group.count == 1, MailStacks.oneSender(group[0]), ui.openStacks.contains(group[0].id) {
                    MacConversationRows(thread: group[0], cached: model.cachedDetail(group[0].id))
                } else {
                    if group.count > 1 {
                        MacStackHeader(threads: group)
                    }
                    ForEach(group) { thread in
                        MacThreadRow(thread: thread)
                            .modifier(PaperStack(on: group.count == 1 && MailStacks.oneSender(thread)))
                            // As with a stack of threads, a second click on a selected one opens it.
                            .simultaneousGesture(TapGesture().onEnded {
                                if group.count == 1, MailStacks.oneSender(thread), ui.selectedThread == thread.id {
                                    withAnimation(Motion.move) { _ = ui.openStacks.insert(thread.id) }
                                }
                            })
                            .padding(.leading, group.count > 1 ? 10 : 0)
                            .overlay(alignment: .leading) {
                                if group.count > 1 {
                                    Capsule().fill(Color(nsColor: .separatorColor)).frame(width: 2)
                                }
                            }
                            .tag(thread.id)
                            .contextMenu { menu(for: thread, acting: [thread]) }
                    }
                }
            }
        }
        .listStyle(.inset)
        .focused($focused)
        // The arrows move like J and K. The list's own arrow keys lose their place in an open stack
        // and jump to the top, and can't select the emails of an open conversation at all.
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            ui.step(press.key == .downArrow ? 1 : -1, model: model)
            return .handled
        }
        .onKeyPress(phases: .down) { press in
            ui.handleKey(press.characters, model: model)
        }
        .overlay {
            if threads.isEmpty && !model.loading {
                ContentUnavailableView(
                    ui.searchResults == nil ? "Nothing here" : "No matches",
                    systemImage: ui.searchResults == nil ? "tray" : "magnifyingglass"
                )
            } else if threads.isEmpty {
                LoadingIndicator()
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
        // Moving by key can land on a row that's out of view.
        .onChange(of: ui.steps) {
            if let row = ui.focusedMessage ?? ui.selectedThread { scroller.scrollTo(row) }
        }
        }
    }

    @ViewBuilder
    private func menu(for thread: ThreadSummary, acting threads: [ThreadSummary]) -> some View {
        Button(thread.inInbox ? "Mark Done" : "Move to Inbox") {
            ui.act({ $0.inInbox ? .archive : .unarchive }, on: threads, model: model)
        }
        Button(threads.allSatisfy(\.starred) ? "Unstar" : "Star") {
            let star = !threads.allSatisfy(\.starred)
            ui.act({ _ in star ? .star : .unstar }, on: threads, model: model)
        }
        Button(threads.contains(where: \.unread) ? "Mark Read" : "Mark Unread") {
            let read = threads.contains(where: \.unread)
            ui.act({ _ in read ? .read : .unread }, on: threads, model: model)
        }
        Menu("Snooze") {
            ForEach(Snooze.options()) { option in
                Button(option.label) { ui.act({ _ in .snooze(option.date) }, on: threads, model: model) }
            }
        }
        if threads.count > 1 {
            Button("Open Stack") { withAnimation(Motion.move) { _ = ui.openStacks.insert(thread.id) } }
        }
        Divider()
        Button("Reply") { ui.reply(thread.id, all: false, model: model) }
        Button("Reply All") { ui.reply(thread.id, all: true, model: model) }
        Button("Forward") { ui.forward(thread.id, model: model) }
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
    /// The whole stack, newest first, when this row stands for one.
    var stack: [ThreadSummary] = []

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(unread ? Color.accentColor : Color.clear)
                .frame(width: 7, height: 7)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(thread.sender)
                        .fontWeight(unread ? .semibold : .regular)
                        .lineLimit(1)
                    if stackCount > 1 {
                        Text("· \(stackCount) emails")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if thread.messageCount > 1 {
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
                Text(stack.count > 1 ? stack.dropFirst().map { $0.subject.isEmpty ? "(no subject)" : $0.subject }.joined(separator: " · ") : thread.snippet)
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

    /// How many emails this row stands for when it's drawn as a stack: the threads in a stack
    /// of conversations, or the messages in one conversation that only its sender wrote in.
    private var stackCount: Int {
        stack.count > 1 ? stack.count : MailStacks.oneSender(thread) ? thread.messageCount : 0
    }

    private var unread: Bool { stack.count > 1 ? stack.contains(where: \.unread) : thread.unread }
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
