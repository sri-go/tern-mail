import SwiftUI

/// One thing ⌘K can do. The actions are the same ones the menus, toolbar and single keys use.
struct MacCommand: Identifiable {
    let id: String
    let group: String
    let title: String
    var shortcut = ""
    var icon = "command"
    /// Other words it answers to: "archive" finds Done.
    var keywords: [String] = []
    let run: () -> Void

    /// Once you type, the list is flat, so mailboxes say where they go.
    var flatTitle: String { group == "Go to" ? "Go to \(title)" : title }

    /// How well `query` fits, or nil if it doesn't: the letters in order, with extra weight on
    /// the start of words and on runs of letters together.
    func score(_ query: String) -> Int? {
        ([flatTitle] + keywords).enumerated().compactMap { i, text in
            Self.fuzzy(query, text).map { $0 - (i == 0 ? 0 : 3) }
        }.max()
    }

    static func fuzzy(_ query: String, _ text: String) -> Int? {
        let q = Array(query.lowercased().filter { !$0.isWhitespace })
        let t = Array(text.lowercased())
        guard !q.isEmpty else { return 0 }
        var qi = 0, score = 0, last = -2
        for (i, c) in t.enumerated() where qi < q.count && c == q[qi] {
            score += 1
            if i == last + 1 { score += 5 }
            if i == 0 || t[i - 1] == " " { score += 8 }
            last = i
            qi += 1
        }
        return qi == q.count ? score - t.count / 8 : nil
    }
}

/// Held by reference, so following the pointer doesn't redraw the list on every move.
private final class Pointer {
    var last: CGPoint?
}

/// ⌘K: a search field over the window that finds a command and runs it with Return.
struct MacCommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(Accounts.self) private var accounts
    @Environment(MacUI.self) private var ui
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var updater: MacUpdater
    @State private var text = ""
    @State private var selection = 0
    /// Bumped when the keys move the selection, so the list scrolls for them and not for the pointer.
    @State private var steps = 0
    /// Where the pointer last was: rows scrolling under a still pointer mustn't take the selection.
    @State private var pointer = Pointer()
    @FocusState private var focused: Bool

    var body: some View {
        let commands = commands()
        let shown = filtered(commands)
        let grouped = text.trimmingCharacters(in: .whitespaces).isEmpty
        GeometryReader { window in
            ZStack(alignment: .top) {
                Color.black.opacity(0.25)
                    .ignoresSafeArea()
                    .onTapGesture { close() }
                VStack(spacing: 0) {
                    // A title, a hairline, then a tall, quiet field: Superhuman's proportions.
                    VStack(alignment: .leading, spacing: 0) {
                        Label("Tern Command", systemImage: "command")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .padding(.top, 22)
                            .padding(.bottom, 18)
                        Divider()
                        TextField("Type a command or search…", text: $text)
                            .textFieldStyle(.plain)
                            .font(.system(size: 24))
                            .focused($focused)
                            .onSubmit { run(shown, at: selection) }
                            .onKeyPress(.downArrow) { move(1, in: shown); return .handled }
                            .onKeyPress(.upArrow) { move(-1, in: shown); return .handled }
                            .onKeyPress(.escape) { close(); return .handled }
                            .padding(.vertical, 34)
                    }
                    .padding(.horizontal, 32)
                    list(shown, grouped: grouped, maxHeight: max(220, window.size.height * 0.85 - 260))
                }
                .frame(width: min(760, window.size.width - 80))
                .clipShape(.rect(cornerRadius: 16))
                // On the card alone, so typing doesn't redraw a shadow this wide from every row.
                .background(Color(nsColor: .windowBackgroundColor).shadow(.drop(color: .black.opacity(0.3), radius: 40, y: 16)), in: .rect(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator, lineWidth: 0.5))
                .padding(.top, window.size.height * 0.08)
            }
        }
        .onAppear { focused = true }
        .onChange(of: text) {
            selection = 0
            steps += 1
        }
    }

    private func list(_ shown: [MacCommand], grouped: Bool, maxHeight: CGFloat) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, command in
                        if grouped && (i == 0 || shown[i - 1].group != command.group) {
                            header(command.group)
                                .font(.system(size: 12, weight: .semibold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 32)
                                .padding(.top, i == 0 ? 4 : 20)
                                .padding(.bottom, 8)
                        }
                        Button { run(shown, at: i) } label: {
                            row(command, title: grouped ? command.title : command.flatTitle, selected: i == selection)
                        }
                        .buttonStyle(PressStyle(shrinks: false))
                        .id(command.id)
                        .onContinuousHover(coordinateSpace: .global) { phase in
                            guard case .active(let point) = phase, point != pointer.last else { return }
                            // The first report is only where the pointer was when the list opened.
                            if pointer.last != nil, selection != i { selection = i }
                            pointer.last = point
                        }
                    }
                }
                .padding(.bottom, 10)
            }
            .frame(maxHeight: maxHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: steps) {
                if shown.indices.contains(selection) { proxy.scrollTo(shown[selection].id) }
            }
        }
    }

    private func row(_ command: MacCommand, title: String, selected: Bool) -> some View {
        HStack(spacing: 18) {
            Image(systemName: command.icon)
                .font(.system(size: 19, weight: .light))
                .foregroundStyle(.secondary)
                .frame(width: 26)
            Text(title)
                .font(.system(size: 18))
                .lineLimit(1)
            Spacer(minLength: 16)
            Text(command.shortcut)
                .font(.system(size: 15).monospaced())
                .tracking(1)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 15)
        .background(selected ? Color.primary.opacity(0.09) : Color.clear)
        .contentShape(.rect)
    }

    private func header(_ group: String) -> Text {
        let name = Text(group.uppercased())
        guard group == "This thread", let t = thread else { return name }
        return name + Text("  " + (t.subject.isEmpty ? "(no subject)" : t.subject)).fontWeight(.regular)
    }

    // ---------- choosing and running ----------

    private func filtered(_ commands: [MacCommand]) -> [MacCommand] {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return commands }
        let ranked = commands.enumerated()
            .compactMap { i, c in c.score(q).map { (c, $0, i) } }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
            .map(\.0)
        let search = MacCommand(id: "search", group: "Mail", title: "Search mail for “\(q)”", shortcut: "", icon: "magnifyingglass") {
            ui.query = q
            ui.runSearch(model: model)
        }
        return ranked + [search]
    }

    private func move(_ delta: Int, in shown: [MacCommand]) {
        guard !shown.isEmpty else { return }
        selection = min(max(selection + delta, 0), shown.count - 1)
        steps += 1
    }

    /// Closes first, so a sheet or dialog the command opens comes up over the window.
    private func run(_ shown: [MacCommand], at i: Int) {
        guard shown.indices.contains(i) else { return }
        let command = shown[i]
        close()
        DispatchQueue.main.async { command.run() }
    }

    private func close() {
        ui.paletteOpen = false
    }

    // ---------- the commands ----------

    private var thread: ThreadSummary? {
        guard ui.takesMailKeys, !ui.picking, let id = ui.selectedThread else { return nil }
        return ui.summary(id, model: model)
    }

    private func category(group: String, run: @escaping () -> Void) -> MacCommand {
        MacCommand(id: "category", group: group, title: "Category…", shortcut: "L", icon: "tag",
                   keywords: ["label", "file", "sort", "teach"] + MacUI.sorterLabels.map { $0.lowercased() }, run: run)
    }

    private func commands() -> [MacCommand] {
        var list: [MacCommand] = []
        let chosen = ui.pickedThreads(model)
        if !chosen.isEmpty {
            let inInbox = chosen.contains(where: \.inInbox)
            let starred = chosen.allSatisfy(\.starred)
            let unread = chosen.contains(where: \.unread)
            let group = "\(chosen.count) selected"
            list += [
                MacCommand(id: "done", group: group, title: inInbox ? "Done" : "Move to Inbox", shortcut: "E", icon: inInbox ? "checkmark" : "tray.and.arrow.down", keywords: ["archive", "mark done"]) {
                    ui.done(chosen, model: model)
                },
                MacCommand(id: "star", group: group, title: starred ? "Unstar" : "Star", shortcut: "S", icon: starred ? "star.slash" : "star") {
                    ui.toggleStar(chosen, model: model)
                },
                MacCommand(id: "snooze", group: group, title: "Snooze…", shortcut: "H", icon: "clock", keywords: ["later", "remind"]) {
                    ui.snoozing = chosen[0]
                },
                category(group: group) { ui.filing = chosen[0] },
                MacCommand(id: "unread", group: group, title: unread ? "Mark read" : "Mark unread", shortcut: "U", icon: unread ? "envelope.open" : "envelope.badge") {
                    ui.toggleRead(chosen, model: model)
                },
                MacCommand(id: "clear", group: group, title: "Clear selection", shortcut: "Esc", icon: "xmark", keywords: ["deselect", "unselect"]) {
                    ui.picked = []
                },
            ]
        }
        if let t = thread {
            // The same emails as the keys act on: all of a folded stack.
            let all = ui.targets(t, model: model)
            let inInbox = all.contains(where: \.inInbox)
            let starred = all.allSatisfy(\.starred)
            let unread = all.contains(where: \.unread)
            list += [
                MacCommand(id: "done", group: "This thread", title: inInbox ? "Done" : "Move to Inbox", shortcut: "E", icon: inInbox ? "checkmark" : "tray.and.arrow.down", keywords: ["archive", "mark done"]) {
                    ui.done(all, model: model)
                },
                MacCommand(id: "star", group: "This thread", title: starred ? "Unstar" : "Star", shortcut: "S", icon: starred ? "star.slash" : "star") {
                    ui.toggleStar(all, model: model)
                },
                MacCommand(id: "snooze", group: "This thread", title: "Snooze…", shortcut: "H", icon: "clock", keywords: ["later", "remind"]) {
                    ui.snoozing = t
                },
                category(group: "This thread") { ui.filing = t },
                MacCommand(id: "reply", group: "This thread", title: "Reply", shortcut: "R", icon: "arrowshape.turn.up.left", keywords: ["respond"]) {
                    ui.reply(t.id, all: false, model: model)
                },
                MacCommand(id: "replyAll", group: "This thread", title: "Reply all", shortcut: "A", icon: "arrowshape.turn.up.left.2", keywords: ["respond all"]) {
                    ui.reply(t.id, all: true, model: model)
                },
                MacCommand(id: "writeReply", group: "This thread", title: "Write a reply for me", shortcut: "D", icon: "sparkles", keywords: ["ai", "draft", "respond"]) {
                    ui.writeReply(t.id, model: model)
                },
                MacCommand(id: "forward", group: "This thread", title: "Forward", shortcut: "F", icon: "arrowshape.turn.up.right", keywords: ["fwd", "pass on"]) {
                    ui.forward(t.id, model: model)
                },
                MacCommand(id: "unread", group: "This thread", title: unread ? "Mark read" : "Mark unread", shortcut: "U", icon: unread ? "envelope.open" : "envelope.badge") {
                    ui.toggleRead(all, model: model)
                },
                MacCommand(id: "select", group: "This thread", title: "Select", shortcut: "X", icon: "checkmark.circle", keywords: ["multiple", "multi select"]) {
                    ui.togglePick(model: model)
                },
            ]
        }
        if ui.showsMail, !ui.visible(model).isEmpty {
            list.append(MacCommand(id: "selectAll", group: "Mail", title: "Select all", shortcut: "⌘A", icon: "checklist", keywords: ["multiple"]) {
                ui.pickAll(model: model)
            })
        }
        list.append(MacCommand(id: "newEvent", group: "Calendar", title: "New event", shortcut: ui.sidebar == "calendar" ? "N" : "", icon: "calendar.badge.plus", keywords: ["add", "create", "schedule", "meeting", "appointment"]) {
            ui.newEvent(model: model)
        })
        let boxes: [(id: String, name: String, icon: String)] = [(AppModel.todayPlace, "Today", "sun.max"), ("review", "Review", "text.bubble"), ("calendar", "Calendar", "calendar"), (AppModel.packagesPlace, "Packages", "shippingbox"), (AppModel.travelPlace, "Travel", "airplane.departure")] + MacUI.mailboxes
        let keys = [AppModel.todayPlace: "⌘0", "review": "⌘1", "inbox": "⌘2", "starred": "⌘3", "snoozed": "⌘4", "sent": "⌘5", "all": "⌘6", "calendar": "⌘7"]
        for box in boxes {
            list.append(MacCommand(id: "go:\(box.id)", group: "Go to", title: box.name, shortcut: keys[box.id] ?? "", icon: box.icon) {
                ui.choose(box.id, model: model)
            })
        }
        if model.cleanupCount != nil {
            list.append(MacCommand(id: "cleanup", group: "Mail", title: "Clean up", icon: "archivebox", keywords: ["unsubscribe", "never open", "newsletters", "senders"]) {
                ui.cleaning = true
            })
        }
        if accounts.several {
            for (i, account) in accounts.all.enumerated() where account.id != accounts.openId {
                list.append(MacCommand(id: "account:\(account.id)", group: "Accounts", title: "Switch to \(account.email)", shortcut: "⌃\(i + 1)", icon: "person.crop.circle", keywords: ["account inbox"]) {
                    accounts.open(account.id)
                })
            }
        }
        for label in ui.sortedLabels {
            list.append(MacCommand(id: "go:label:\(label.id)", group: "Go to", title: label.name, icon: "tag", keywords: ["sorted \(label.name)"]) {
                ui.choose("label:\(label.id)", model: model)
            })
        }
        list += [
            MacCommand(id: "compose", group: "Mail", title: "New message", shortcut: "⌘N", icon: "square.and.pencil", keywords: ["compose", "write"]) {
                ui.write(model: model)
            },
            MacCommand(id: "sync", group: "Mail", title: "Get new mail", shortcut: "⇧⌘N", icon: "arrow.clockwise", keywords: ["refresh", "sync", "check mail"]) {
                Task { await model.syncAndReload() }
            },
            MacCommand(id: "sidebar", group: "App", title: "Toggle sidebar", shortcut: "⌘B", icon: "sidebar.left", keywords: ["show sidebar", "hide sidebar"]) {
                ui.toggleSidebar()
            },
            MacCommand(id: "settings", group: "App", title: "Settings…", shortcut: "⌘,", icon: "gearshape", keywords: ["preferences"]) {
                openWindow(id: "settings")
            },
        ]
        if updater.ready != nil {
            if !ui.hasUnsentText, !updater.relaunching {
                list.append(MacCommand(id: "relaunch", group: "App", title: "Relaunch to update", icon: "arrow.down.circle", keywords: ["update", "restart", "version"], run: updater.relaunch))
            }
        } else if updater.canCheck {
            list.append(MacCommand(id: "update", group: "App", title: "Check for Updates…", icon: "arrow.down.circle", keywords: ["update", "version"]) {
                updater.checkForUpdates()
            })
        }
        return list
    }
}
