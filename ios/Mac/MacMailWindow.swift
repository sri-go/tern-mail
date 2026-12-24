import SwiftUI

/// The main window: sections on the left, the mail list in the middle, the thread on the right.
struct MacMailWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @Environment(MacUI.self) private var ui
    @EnvironmentObject private var updater: MacUpdater
    @FocusState private var searchFocused: Bool
    @State private var suggesting = false
    /// The date on Today, and which account it is when there are several.
    private var subtitle: String {
        let date = ui.sidebar == AppModel.todayPlace ? debugClock(.now).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) : nil
        return [date, model.sendsFrom].compactMap(\.self).joined(separator: " · ")
    }

    var body: some View {
        @Bindable var ui = ui
        NavigationSplitView(columnVisibility: $ui.columns) {
            MacSidebar()
                .safeAreaInset(edge: .bottom, spacing: 0) { MacRelaunchRow() }
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        } content: {
            Group {
                if ui.sidebar == "review" {
                    // An email being written is already among your drafts here.
                    MacReviewList()
                        .safeAreaInset(edge: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                OfflineNote().background(.background)
                                SplitTabBar()
                            }
                        }
                } else if ui.sidebar == "calendar" {
                    MacCalendarSide()
                        .safeAreaInset(edge: .top, spacing: 0) { MacWritingRow() }
                } else if ui.sidebar == AppModel.todayPlace {
                    MacTodayList()
                        .safeAreaInset(edge: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                OfflineNote().background(.background)
                                SplitTabBar()
                                MacWritingRow()
                            }
                        }
                } else if ui.sidebar == AppModel.packagesPlace {
                    MacPackageList()
                        .safeAreaInset(edge: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                OfflineNote().background(.background)
                                MacWritingRow()
                            }
                        }
                } else if ui.sidebar == AppModel.travelPlace {
                    MacTravelList()
                        .safeAreaInset(edge: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                OfflineNote().background(.background)
                                MacWritingRow()
                            }
                        }
                } else {
                    MacThreadList(threads: ui.visible(model))
                        .safeAreaInset(edge: .top, spacing: 0) {
                            VStack(spacing: 0) {
                                OfflineNote().background(.background)
                                if ui.searchResults == nil { SplitTabBar() }
                                MacWritingRow()
                                if model.offersCleanup, ui.searchResults == nil, ui.sidebar == "inbox", model.splits.isEmpty || model.activeSplit == "other" {
                                    CleanupHint { ui.cleaning = true }
                                        .background(.background)
                                        .overlay(alignment: .bottom) { Divider() }
                                }
                                if ui.searchResults == nil, !model.comingBookings.isEmpty, model.isTravelMail(ui.sidebar == "inbox" ? "split:\(model.activeSplit)" : ui.sidebar) {
                                    TravelHint { ui.choose(AppModel.travelPlace, model: model) }
                                        .background(.background)
                                        .overlay(alignment: .bottom) { Divider() }
                                }
                            }
                        }
                }
            }
            .navigationSplitViewColumnWidth(min: 320, ideal: 400, max: 560)
            .navigationTitle(ui.title(model: model))
            .navigationSubtitle(subtitle)
        } detail: {
            MacDetail()
        }
        .searchable(text: $ui.query, placement: .toolbar, prompt: "Search mail")
        .searchSuggestions { if suggesting { MacSearchSuggestions() } }
        .searchFocused($searchFocused)
        .task(id: searchFocused) {
            guard searchFocused else { return suggesting = false }
            // In a narrow window the field widens first, and the menu would open where it was before.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            suggesting = true
            await model.loadSearchHelp()
        }
        .onChange(of: ui.searchFocus) { searchFocused = true }
        .onSubmit(of: .search) { ui.runSearch(model: model) }
        .onChange(of: ui.query) {
            if ui.query.isEmpty { ui.endSearch() }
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
            if accounts.several { MacAccountsMenu(accounts: accounts) }
            // The sidebar has this at its foot; it starts hidden, so show it here then.
            if ui.columns != .all, let relaunch = updater.relaunch {
                ToolbarItem(placement: .primaryAction) {
                    Button("Relaunch to update", action: relaunch)
                        .disabled(ui.hasUnsentText)
                        .help(ui.relaunchHelp)
                }
            }
        }
        .onChange(of: model.reopened?.id) {
            guard let taken = model.reopened else { return }
            model.reopened = nil
            if ui.sidebar == AppModel.todayPlace, let thread = taken.threadId, model.answersToday(taken) {
                ui.carryOn(taken, in: thread, model: model)
            } else {
                ui.compose = DraftWriter(taken, model: model)
            }
        }
        .sheet(item: $ui.snoozing) { thread in
            MacSnoozeSheet { date in ui.act({ _ in .snooze(date) }, on: ui.targets(thread, model: model), model: model) }
        }
        .sheet(item: $ui.filing) { thread in
            let threads = ui.targets(thread, model: model)
            MacCategorySheet(current: model.category(of: threads)) { category in
                ui.act({ _ in model.filing(under: category) }, on: threads, model: model)
            }
        }
        .sheet(isPresented: $ui.cleaning) { MacCleanupSheet() }
        .background { MacPaneKeys() }
        .overlay(alignment: .leading) { MacHoverSidebar() }
        .overlay {
            if ui.docked, let writer = ui.compose { MacDockedComposer(writer: writer).id(writer.id) }
        }
        .overlay(alignment: .bottomLeading) { MacToast() }
        .overlay {
            if ui.paletteOpen { MacCommandPalette() }
        }
        .onChange(of: model.labels, initial: true) { ui.labels = model.labels }
    }
}

/// Which account you're in, and the others, with how much is unread there.
private struct MacAccountsMenu: ToolbarContent {
    let accounts: Accounts

    var body: some ToolbarContent {
        let unread = accounts.unreadElsewhere
        ToolbarItem(placement: .navigation) {
            Menu {
                AccountChoices()
            } label: {
                Label("Accounts", systemImage: "person.crop.circle")
            }
            .help(unread > 0 ? "Switch account. \(unread.formatted()) unread in the others." : "Switch account")
            .badge(unread)
        }
    }
}

/// Under the search field: your last searches and the common filters, or what the word you're typing
/// could be the start of. The arrows and Return choose one.
private struct MacSearchSuggestions: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        let recent = SearchSuggestion.recent(model.recentSearches, for: ui.query, limit: ui.query.isEmpty ? 5 : 3)
        let filters = ui.query.isEmpty || ui.query.last == " "
            ? SearchSuggestion.filters(for: ui.query)
            : SearchSuggestion.matches(ui.query, people: model.contacts, labels: model.labels, limit: 6)
        if !recent.isEmpty {
            Section("Recent") {
                rows(recent)
                if ui.query.isEmpty {
                    Button("Clear Recent Searches") { model.forget() }
                }
            }
        }
        if !filters.isEmpty {
            Section("Search by") { rows(filters) }
        }
    }

    private func rows(_ suggestions: [SearchSuggestion]) -> some View {
        ForEach(suggestions) { suggestion in
            Label {
                Text(suggestion.title) + Text(suggestion.detail.isEmpty ? "" : "  \(suggestion.detail)").foregroundStyle(.secondary)
            } icon: {
                Image(systemName: suggestion.icon)
            }
            .searchCompletion(suggestion.text)
        }
    }
}

/// The senders you never open, from the sidebar, ⌘K, Settings or the line above the inbox.
struct MacCleanupSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CleanupView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .frame(width: 640, height: 540)
    }
}

/// When to bring an email back. A sheet, since a Mac dialog holds only four buttons: with every time
/// in it there's no Cancel, and Esc does nothing.
private struct MacSnoozeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let snooze: (Date) -> Void

    var body: some View {
        let options = Snooze.options()
        VStack(spacing: 8) {
            Text("Snooze until")
                .font(.headline)
                .padding(.bottom, 6)
            ForEach(options) { option in
                // Return takes the first.
                if option.id == options.first?.id {
                    button(option)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    button(option)
                }
            }
            Button(role: .cancel) { dismiss() } label: {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .keyboardShortcut(.cancelAction)
            .padding(.top, 6)
        }
        .controlSize(.large)
        .padding(20)
        .frame(width: 240)
    }

    private func button(_ option: SnoozeOption) -> some View {
        Button {
            dismiss()
            snooze(option.date)
        } label: {
            Text(option.label).frame(maxWidth: .infinity)
        }
    }
}

/// Which category an email belongs in, from the keyboard: its number, or Esc.
private struct MacCategorySheet: View {
    @Environment(\.dismiss) private var dismiss
    let current: SortCategory?
    let choose: (SortCategory) -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text("Sort mail like this as")
                .font(.headline)
                .padding(.bottom, 6)
            ForEach(Array(SortCategory.allCases.enumerated()), id: \.element) { i, category in
                Button {
                    dismiss()
                    if category != current { choose(category) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: category == current ? "checkmark" : category.icon)
                            .frame(width: 20)
                        Text(category.name)
                        Spacer(minLength: 8)
                        Text("\(i + 1)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
            }
            Button(role: .cancel) { dismiss() } label: {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .keyboardShortcut(.cancelAction)
            .padding(.top, 6)
        }
        .controlSize(.large)
        .padding(20)
        .frame(width: 240)
    }
}

/// The right pane. It's a view of its own so that opening another email redraws only this, not the
/// window around it with its toolbar.
private struct MacDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        if ui.writing, let writer = ui.compose {
            MacComposer(writer: writer)
                .id(writer.id)
        } else if ui.sidebar == "review" {
            MacDraftPane()
        } else if ui.sidebar == "calendar" {
            MacCalendarPane()
        } else if ui.picking {
            MacPickedPane()
        } else if ui.selectedThread != nil {
            MacReadingPane()
        } else if ui.sidebar == AppModel.todayPlace {
            MacTodayDone()
        } else if model.loading {
            Color.clear
        } else {
            ContentUnavailableView("No message selected", systemImage: "envelope")
        }
    }
}

// ---------- sidebar ----------

struct MacSidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        // Review is one of the inbox's tabs, so Inbox is the row for it.
        let inReview = ui.sidebar == "review"
        List(selection: Binding<String?>(get: { inReview ? "inbox" : ui.sidebar }, set: { if let id = $0 { ui.choose(id, model: model) } })) {
            Label("Today", systemImage: "sun.max")
                .badge(ui.todayStops(model).count)
                .tag(AppModel.todayPlace)
            Label("Calendar", systemImage: "calendar")
                .tag("calendar")
            // Only while there are any, or while you're there. ⌘K always goes to it.
            if ui.sidebar == AppModel.packagesPlace || !model.packages.isEmpty {
                Label("Packages", systemImage: "shippingbox")
                    .badge(model.comingPackages.count)
                    .tag(AppModel.packagesPlace)
            }
            if ui.sidebar == AppModel.travelPlace || !model.bookings.isEmpty {
                Label("Travel", systemImage: "airplane.departure")
                    .badge(model.comingBookings.count)
                    .tag(AppModel.travelPlace)
            }

            // As with Packages.
            if let count = model.cleanupCount, count > 0 {
                Label("Clean Up", systemImage: "archivebox")
                    .badge(count)
                    .tag(AppModel.cleanupPlace)
            }

            Section("Mail") {
                ForEach(MacUI.mailboxes, id: \.id) { box in
                    Label(box.name, systemImage: box.icon)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // The list ignores a click on the row that's already selected.
                        .modifier(StackClick(on: inReview && box.id == "inbox") { ui.choose(box.id, model: model) })
                        .badge(count(box.id))
                        .tag(box.id)
                }
            }

            // With splits, the tabs above the list already hold this mail. ⌘K still goes to a label.
            if model.splits.isEmpty, !ui.sortedLabels.isEmpty {
                Section("Sorted") {
                    ForEach(ui.sortedLabels) { label in
                        Label(label.name, systemImage: MailLabel.icon(for: label.name))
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
}

// ---------- the mail list ----------

struct MacThreadList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let threads: [ThreadSummary]
    @FocusState private var focused: Bool

    var body: some View {
        let selection = Binding(get: { ui.highlighted(in: threads) }, set: { ui.highlight($0, in: threads) })
        ScrollViewReader { scroller in
        List(selection: selection) {
            ForEach(MailStacks.group(threads), id: \.[0].id) { group in
                if group.count > 1 && !ui.openStacks.contains(group[0].id) {
                    MacStackRow(threads: group)
                        .tag(group[0].id)
                        .contextMenu { menu(for: group[0], acting: group) }
                        // A second click on a selected stack opens it, as Return does.
                        .modifier(StackClick(on: true) { clicked(group[0].id) })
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
                            .modifier(StackClick(on: group.count == 1 && MailStacks.oneSender(thread)) { clicked(thread.id) })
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
        // and jump to the top, and can't select the emails of an open conversation at all. With ⇧
        // they select as they go.
        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            let delta = press.key == .downArrow ? 1 : -1
            if press.modifiers.contains(.shift) { ui.extendPick(delta, model: model) } else { ui.step(delta, model: model) }
            return .handled
        }
        .onKeyPress(phases: .down) { press in
            // ⌘A is not A: with a modifier it's a menu's key, not one of ours.
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            return ui.handleKey(press.characters, model: model)
        }
        .overlay {
            if threads.isEmpty, !model.loading, ui.searchResults == nil, let problem = model.loadProblem {
                LoadProblem(problem: problem) { Task { await model.refreshAll() } }
            } else if threads.isEmpty && !model.loading {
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
            if !ui.writing { focused = true }
        }
        .onChange(of: threads.map(\.id)) {
            keepSelection()
            ui.keepPicked(in: threads)
        }
        .onChange(of: model.listMailbox) { ui.picked = [] }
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
        // And when the email you'd clicked into gives way to the next, or to several selected ones.
        .onChange(of: ui.selectedThread) { takeKeysBack() }
        .onChange(of: ui.picking) { takeKeysBack() }
        // Moving by key can land on a row that's out of view.
        .onChange(of: ui.steps) {
            if let row = ui.focusedMessage ?? ui.selectedThread { scroller.scrollTo(row) }
        }
        }
    }

    private func takeKeysBack() {
        if !ui.writing, MacPaneKeys.reading(in: NSApp.keyWindow) { focused = true }
    }

    /// A click on a stack, which the list doesn't see: the first selects it and the next opens it,
    /// with ⌘ and ⇧ selecting several as on any other row.
    private func clicked(_ id: String) {
        focused = true
        let wasWriting = ui.writing
        ui.leaveWriting()
        let keys = MacUI.clickModifiers
        if keys.contains(.shift) {
            ui.extendPick(to: id, model: model)
        } else if keys.contains(.command) {
            ui.addPick(id, model: model)
        } else if ui.picking || wasWriting || ui.selectedThread != id {
            ui.picked = []
            ui.selectedThread = id
        } else {
            withAnimation(Motion.move) { _ = ui.openStacks.insert(id) }
        }
    }

    /// On a selected row the menu acts on the whole selection, on any other just on that row.
    @ViewBuilder
    private func menu(for thread: ThreadSummary, acting row: [ThreadSummary]) -> some View {
        let selected = ui.picked.contains(thread.id)
        let threads = selected ? ui.pickedThreads(model) : row
        Button(threads.contains(where: \.inInbox) ? "Mark Done" : "Move to Inbox") { ui.done(threads, model: model) }
        Button(threads.allSatisfy(\.starred) ? "Unstar" : "Star") { ui.toggleStar(threads, model: model) }
        Button(threads.contains(where: \.unread) ? "Mark Read" : "Mark Unread") { ui.toggleRead(threads, model: model) }
        Menu("Snooze") {
            ForEach(Snooze.options()) { option in
                Button(option.label) { ui.act({ _ in .snooze(option.date) }, on: threads, model: model) }
            }
        }
        Menu("Category") {
            CategoryChoices(current: model.category(of: threads)) { action in ui.act({ _ in action }, on: threads, model: model) }
        }
        Divider()
        Button(selected ? "Deselect" : "Select") { ui.togglePick(thread.id, model: model) }
        if row.count > 1 {
            Button("Open Stack") { withAnimation(Motion.move) { _ = ui.openStacks.insert(thread.id) } }
        }
        if !selected {
            Divider()
            Button("Reply") { ui.reply(thread.id, all: false, model: model) }
            Button("Reply All") { ui.reply(thread.id, all: true, model: model) }
            Button("Forward") { ui.forward(thread.id, model: model) }
        }
    }

    /// On a Mac something is always open: keep the selection on a thread that's in the list.
    private func keepSelection() {
        if let id = ui.selectedThread, threads.contains(where: { $0.id == id }) { return }
        ui.selectedThread = threads.first?.id
    }
}

/// The email being written, above the list. It's lit while it's open on the right, and it's the way
/// back to it after you've clicked on something else. One popped out into the corner needs no row.
struct MacWritingRow: View {
    @Environment(MacUI.self) private var ui

    var body: some View {
        if let writer = ui.compose, !ui.docked {
            row(writer, lit: ui.writing) { ui.resumeWriting() }
                .help(ui.writing ? "The email you're writing" : "Go back to the email you're writing")
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.background)
                .overlay(alignment: .bottom) { Divider() }
        }
    }

    private func row(_ writer: DraftWriter, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.pencil")
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(writer.fields.subject.isEmpty ? writer.title : writer.fields.subject)
                        .fontWeight(.medium)
                    status(writer)
                        .font(.callout)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(lit ? Color.primary.opacity(0.09) : .clear, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle(shrinks: false))
        .accessibilityAddTraits(lit ? .isSelected : [])
    }

    private func status(_ writer: DraftWriter) -> Text {
        if writer.sending { return Text("Sending…").foregroundStyle(.secondary) }
        if let error = writer.error { return Text(error).foregroundStyle(.red) }
        let recipients = Recipients.line(to: Addresses.trimmed(writer.fields.to), cc: Addresses.trimmed(writer.fields.cc), bcc: Addresses.trimmed(writer.fields.bcc))
        return Text(recipients ?? "No recipients yet").foregroundStyle(.secondary)
    }
}

/// Clicks on a stack's row, and on Inbox in the sidebar during Review. No other row has this: a tap
/// gesture on a row takes clicks on its text away from the list, so there they'd select nothing.
private struct StackClick: ViewModifier {
    let on: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if on { content.contentShape(.rect).onTapGesture(perform: action) } else { content }
    }
}

struct MacThreadRow: View {
    @Environment(MacUI.self) private var ui
    let thread: ThreadSummary
    /// The whole stack, newest first, when this row stands for one.
    var stack: [ThreadSummary] = []

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // Selected with others, the row has a check where the unread dot goes.
            Circle()
                .fill(unread && !picked ? Color.accentColor : Color.clear)
                .frame(width: 7, height: 7)
                .overlay {
                    if picked {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.primary)
                            .fixedSize()
                            .accessibilityLabel("Selected")
                    }
                }
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(thread.sender)
                        .fontWeight(unread ? .semibold : .regular)
                        .lineLimit(1)
                    if stackCount > 1 {
                        Text("· \(stackCount.formatted()) emails")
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
                        .fixedSize()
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
                    LabelChips(names: names)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 4)
        // While several are selected, the highlight shows those, so where J and K are needs its own mark.
        .overlay {
            if ui.picking, ui.selectedThread == thread.id {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.primary.opacity(0.3))
                    .padding(.horizontal, -5)
            }
        }
    }

    private var picked: Bool {
        stack.isEmpty ? ui.picked.contains(thread.id) : stack.contains { ui.picked.contains($0.id) }
    }

    /// How many emails this row stands for when it's drawn as a stack: the threads in a stack
    /// of conversations, or the messages in one conversation that only its sender wrote in.
    private var stackCount: Int {
        stack.count > 1 ? stack.count : MailStacks.oneSender(thread) ? thread.messageCount : 0
    }

    private var unread: Bool { stack.count > 1 ? stack.contains(where: \.unread) : thread.unread }
}
