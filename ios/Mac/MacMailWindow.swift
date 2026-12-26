import SwiftUI

/// The main window: the sections, the mail and the open email side by side, with a line between them.
struct MacMailWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @AppStorage("listWidth") private var listWidth = 380.0

    var body: some View {
        @Bindable var ui = ui
        HStack(spacing: 0) {
            if ui.columns == .all {
                HStack(spacing: 0) {
                    MacSidebar()
                        .frame(width: MacSidebar.width)
                    Upright()
                }
                .transition(.move(edge: .leading))
            }
            MacMiddle()
                .frame(width: listWidth)
            MacColumnHandle(width: $listWidth)
                .zIndex(1)
            MacDetail()
                // It gives way in a small window, rather than push the sidebar off the other side.
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .clipped()
        }
        .overlay(alignment: .leading) { MacHoverSidebar() }
        .clipped()
        .overlay(alignment: .top) { MacDragStrip() }
        .background(Color.paper)
        .ignoresSafeArea(.container, edges: .top)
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
                .ternLook()
        }
        .sheet(item: $ui.filing) { thread in
            let threads = ui.targets(thread, model: model)
            MacCategorySheet(current: model.category(of: threads)) { category in
                ui.act({ _ in model.filing(under: category) }, on: threads, model: model)
            }
            .ternLook()
        }
        .background { MacPaneKeys() }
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

/// The middle column: a title over the mail, the day, the packages or whatever else is chosen.
private struct MacMiddle: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        Group {
            if ui.sidebar == "review" {
                // An email being written is already among your drafts here.
                MacReviewList()
                    .safeAreaInset(edge: .top, spacing: 0) { top(writing: false) }
            } else if ui.sidebar == "calendar" {
                MacCalendarSide()
                    .safeAreaInset(edge: .top, spacing: 0) { top() }
            } else if ui.sidebar == AppModel.todayPlace {
                MacTodayList()
                    .safeAreaInset(edge: .top, spacing: 0) { top() }
            } else if ui.sidebar == AppModel.packagesPlace {
                MacPackageList()
                    .safeAreaInset(edge: .top, spacing: 0) { top() }
            } else if ui.sidebar == AppModel.travelPlace {
                MacTravelList()
                    .safeAreaInset(edge: .top, spacing: 0) { top() }
            } else if ui.sidebar == AppModel.cleanupPlace {
                MacCleanupList()
                    .safeAreaInset(edge: .top, spacing: 0) { top() }
            } else {
                MacThreadList(threads: ui.visible(model))
                    .safeAreaInset(edge: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            top(tabs: ui.searchResults == nil)
                            if model.offersCleanup, ui.searchResults == nil, ui.sidebar == "inbox", model.splits.isEmpty || model.activeSplit == "other" {
                                CleanupHint { ui.choose(AppModel.cleanupPlace, model: model) }
                                Rule()
                            }
                            if ui.searchResults == nil, !model.comingBookings.isEmpty, model.isTravelMail(ui.sidebar == "inbox" ? "split:\(model.activeSplit)" : ui.sidebar) {
                                TravelHint { ui.choose(AppModel.travelPlace, model: model) }
                                Rule()
                            }
                        }
                        .background(Color.paper)
                    }
            }
        }
        .scrollEdgeEffectHidden(true, for: .all)
        // The sidebar has this at its foot; it starts hidden, so it's here then.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if ui.columns != .all { MacRelaunchRow().background(Color.paper) }
        }
        .background(Color.paper)
    }

    private func top(tabs: Bool = false, writing: Bool = true) -> some View {
        VStack(spacing: 0) {
            MacColumnHeader()
            if tabs { SplitTabBar() }
            Rule()
            OfflineNote()
            if writing { MacWritingRow() }
        }
        .background(Color.paper)
    }
}

/// Clean Up over the Settings window. In the main window it's a page: MacCleanup.swift.
struct MacCleanupSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CleanupView(root: true)
        }
        .sheetButtons {
            Button("Done") { dismiss() }
                .buttonStyle(.filled)
                .keyboardShortcut(.defaultAction)
        }
        .frame(width: 680, height: 580)
        .background(Color.paper)
    }
}

/// When to bring an email back. A sheet, since a Mac dialog holds only four buttons: with every time
/// in it there's no Cancel, and Esc does nothing.
private struct MacSnoozeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let snooze: (Date) -> Void

    var body: some View {
        let options = Snooze.options()
        VStack(alignment: .leading, spacing: 0) {
            MacChoiceTitle(title: "Snooze until") { dismiss() }
            ForEach(options) { option in
                // Return takes the first.
                button(option)
                    .keyboardShortcut(option.id == options.first?.id ? .defaultAction : nil)
            }
        }
        .padding(.bottom, 12)
        .frame(width: 320)
        .background(Color.paper)
    }

    private func button(_ option: SnoozeOption) -> some View {
        Button {
            dismiss()
            snooze(option.date)
        } label: {
            HStack {
                Text(option.label)
                Spacer()
                Text(option.date.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    .foregroundStyle(.softer)
            }
        }
        .buttonStyle(MacRowButtonStyle())
    }
}

/// The top of a sheet that asks one thing. Esc closes it.
private struct MacChoiceTitle: View {
    let title: String
    let close: () -> Void

    var body: some View {
        HStack {
            Text(title).heading()
            Spacer()
            IconButton("xmark", "Cancel", action: close)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, Look.margin)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }
}

/// Which category an email belongs in, from the keyboard: its number, or Esc.
private struct MacCategorySheet: View {
    @Environment(\.dismiss) private var dismiss
    let current: SortCategory?
    let choose: (SortCategory) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MacChoiceTitle(title: "Sort mail like this as") { dismiss() }
            ForEach(Array(SortCategory.allCases.enumerated()), id: \.element) { i, category in
                Button {
                    dismiss()
                    if category != current { choose(category) }
                } label: {
                    HStack(spacing: 12) {
                        LineIcon(category == current ? "checkmark" : category.icon, size: 18)
                        Text(category.name)
                        Spacer(minLength: 8)
                        Text("\(i + 1)")
                            .foregroundStyle(.softer)
                            .monospacedDigit()
                    }
                }
                .buttonStyle(MacRowButtonStyle())
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
            }
        }
        .padding(.bottom, 12)
        .frame(width: 320)
        .background(Color.paper)
    }
}

/// A row in a list of choices, filled while the pointer is on it.
struct MacRowButtonStyle: ButtonStyle {
    var side = Look.margin
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, side)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .chosenRow(hovering || configuration.isPressed)
            .opacity(enabled ? 1 : 0.35)
            .onHover { hovering = $0 }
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
        } else if ui.sidebar == AppModel.cleanupPlace {
            MacCleanupPane()
        } else if ui.picking {
            MacPickedPane()
        } else if ui.selectedThread != nil {
            MacReadingPane()
        } else if ui.sidebar == AppModel.todayPlace {
            MacTodayDone()
        } else if model.loading {
            Color.clear
        } else {
            EmptyNote("No email open")
        }
    }
}

// ---------- sidebar ----------

struct MacSidebar: View {
    static let width: CGFloat = 206

    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TernName(height: 30)
                .padding(.leading, Look.margin)
                // Under the window's own three buttons.
                .padding(.top, 44)
                .padding(.bottom, 22)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // Always all six, also when there's nothing in one, so the sidebar is the same in every view.
                    row(AppModel.todayPlace, "Today", icon: "today", count: ui.todayStops(model).count)
                    row("calendar", "Calendar", icon: "calendar")
                    row(AppModel.packagesPlace, "Packages", icon: "shippingbox", count: model.comingPackages.count)
                    row(AppModel.travelPlace, "Travel", icon: "airplane.departure", count: model.comingBookings.count)
                    row(AppModel.cleanupPlace, "Clean Up", icon: "archivebox", count: model.cleanupCount ?? 0)
                    row("review", "Review", icon: "text.bubble", count: model.pendingCount)
                    Color.clear.frame(height: 22)
                    ForEach(MacUI.mailboxes, id: \.id) { box in
                        row(box.id, box.name, icon: box.icon, count: count(box.id))
                    }
                    // With splits, the tabs above the list already hold this mail. ⌘K still goes to a label.
                    if model.splits.isEmpty, !ui.sortedLabels.isEmpty {
                        Color.clear.frame(height: 22)
                        ForEach(ui.sortedLabels) { label in
                            row("label:\(label.id)", label.name, icon: MailLabel.icon(for: label.name), count: count("label:\(label.id)"))
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectHidden(true, for: .all)
            MacRelaunchRow()
        }
        .background(Color.paper)
    }

    private func row(_ id: String, _ title: String, icon: String, count: Int = 0) -> some View {
        let on = ui.sidebar == id
        return Button { ui.choose(id, model: model) } label: {
            HStack(spacing: 12) {
                if MailLabel.hasColor(title), id.hasPrefix("label:") {
                    LabelSquare(name: title).frame(width: 19)
                } else {
                    LineIcon(icon, size: 19).foregroundStyle(Color.place(icon))
                }
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 {
                    Text(count.formatted())
                        .monospacedDigit()
                }
            }
        }
        .buttonStyle(MacSidebarButton(on: on))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func count(_ id: String) -> Int {
        guard id == "inbox" || id.hasPrefix("label:") else { return 0 }
        return model.sections.first { $0.id == id }?.count ?? 0
    }
}

struct MacSidebarButton: ButtonStyle {
    let on: Bool
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.tern(size: 14))
            .padding(.horizontal, Look.margin - 1)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(hovering && !on ? Color.wash : .clear)
            .chosenRow(on || configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

// ---------- the mail list ----------

struct MacThreadList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let threads: [ThreadSummary]
    @FocusState private var focused: Bool

    var body: some View {
        let lit = ui.highlighted(in: threads)
        ScrollViewReader { scroller in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(MailStacks.group(threads), id: \.[0].id) { group in
                    if group.count > 1 && !ui.openStacks.contains(group[0].id) {
                        row(group[0], in: group, lit: lit) { MacStackRow(threads: group) }
                    } else if group.count == 1, MailStacks.oneSender(group[0]), ui.openStacks.contains(group[0].id) {
                        MacConversationRows(thread: group[0], cached: model.cachedDetail(group[0].id))
                    } else {
                        if group.count > 1 {
                            MacStackHeader(threads: group)
                        }
                        ForEach(group) { thread in
                            row(thread, in: [thread], lit: lit) {
                                MacThreadRow(thread: thread, found: ui.searchResults == nil ? nil : ui.query)
                                    .modifier(Pile(on: group.count == 1 && MailStacks.oneSender(thread)))
                            }
                            .overlay(alignment: .leading) { if group.count > 1 { Upright() } }
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: ["a"], phases: .down) { press in
            guard press.modifiers == .command else { return .ignored }
            ui.pickAll(model: model)
            return .handled
        }
        .onCommand(#selector(NSResponder.selectAll(_:))) { ui.pickAll(model: model) }
        .focused($focused)
        // The arrows move like J and K. With ⇧ they select as they go.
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
                EmptyNote(ui.searchResults == nil ? "Nothing here" : "No matches")
            } else if threads.isEmpty {
                LoadingIndicator()
            }
        }
        .onAppear { keepSelection() }
        .task {
            // Put the keys on the list as soon as the window is up, so E, S, J and K work at once.
            try? await Task.sleep(for: .milliseconds(300))
            if !ui.writing, !ui.paletteOpen { focused = true }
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

    /// A row you can click, for one email or a folded stack of them.
    private func row<Content: View>(_ thread: ThreadSummary, in group: [ThreadSummary], lit: Set<String>, @ViewBuilder content: () -> Content) -> some View {
        let on = lit.contains(thread.id)
        return content()
            .chosenRow(on)
            .onTapGesture { clicked(thread.id, stack: group.count > 1 || MailStacks.oneSender(thread)) }
            .contextMenu { menu(for: thread, acting: group) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            .id(thread.id)
            .transition(.opacity)
    }

    /// A click selects the email. The next one opens it if it's a stack, as Return does. With ⌘ and ⇧ it selects several.
    private func clicked(_ id: String, stack: Bool) {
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
        } else if stack {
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
            VStack(spacing: 0) {
                row(writer, lit: ui.writing) { ui.resumeWriting() }
                    .help(ui.writing ? "The email you're writing" : "Go back to the email you're writing")
                Rule()
            }
        }
    }

    private func row(_ writer: DraftWriter, lit: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 0) {
                LineIcon("square.and.pencil", size: 18)
                    .frame(width: MacThreadRow.mark, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(writer.fields.subject.isEmpty ? writer.title : writer.fields.subject)
                    status(writer)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.tern(size: 14))
            .padding(.horizontal, Look.margin)
            .padding(.vertical, 12)
            .chosenRow(lit)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(lit ? .isSelected : [])
    }

    private func status(_ writer: DraftWriter) -> Text {
        if writer.sending { return Text("Sending…").foregroundStyle(.softer) }
        if let error = writer.error { return Text(error).foregroundStyle(Color.problem) }
        let recipients = Recipients.line(to: Addresses.trimmed(writer.fields.to), cc: Addresses.trimmed(writer.fields.cc), bcc: Addresses.trimmed(writer.fields.bcc))
        return Text(recipients ?? "No recipients yet").foregroundStyle(.softer)
    }
}

/// Who wrote and what about, with a red mark in front when it waits for your answer.
struct MacThreadRow: View {
    static let mark: CGFloat = 28

    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let thread: ThreadSummary
    /// The whole stack, newest first, when this row stands for one.
    var stack: [ThreadSummary] = []
    /// What was searched for. The row then also shows the words around it.
    var found: String?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Group {
                // Selected with others, the row has a check where its mark goes.
                if picked {
                    LineIcon("checkmark", size: 16)
                        .accessibilityLabel("Selected")
                } else {
                    MailMark(needsYou: thread.inInbox && model.category(of: thread) == .needsReply, unread: unread, size: 16)
                }
            }
            .frame(width: Self.mark, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(thread.sender)
                        .font(.tern(size: 14, unread ? .semibold : .regular))
                        .lineLimit(1)
                    if stackCount > 1 {
                        Text("\(stackCount.formatted()) emails")
                            .foregroundStyle(.softer)
                            .fixedSize()
                    } else if thread.messageCount > 1 {
                        Text("\(thread.messageCount)")
                            .foregroundStyle(.softer)
                    }
                    Spacer(minLength: 4)
                    if thread.starred {
                        LineIcon("star.fill", size: 13)
                            .foregroundStyle(Color.sand)
                            .accessibilityLabel("Starred")
                    }
                    Text(Fmt.short(thread.lastMessageAt))
                        .fixedSize()
                        .foregroundStyle(.softer)
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(stack.count > 1 ? stack.map(title).joined(separator: " · ") : title(thread))
                        .foregroundStyle(.softer)
                        .lineLimit(1)
                    if let tag = model.tag(on: thread) {
                        Spacer(minLength: 0)
                        LabelTag(name: tag.name)
                    }
                }
                if let found, !thread.snippet.isEmpty {
                    Text(Found.around(found, in: thread.snippet))
                        .foregroundStyle(.softer)
                        .lineLimit(1)
                }
            }
        }
        .font(.tern(size: 14))
        .padding(.horizontal, Look.margin)
        .padding(.vertical, 11)
        // While several are selected they're all filled, so where J and K are needs its own mark.
        .overlay {
            if ui.picking, ui.selectedThread == thread.id {
                Rectangle()
                    .strokeBorder(Color.brightPine, lineWidth: Look.line)
                    .padding(4)
            }
        }
    }

    private func title(_ thread: ThreadSummary) -> String { thread.subject.isEmpty ? "(no subject)" : thread.subject }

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
