import SwiftUI

/// One thing ⌘K can do. The actions are the same ones the menus, toolbar and single keys use.
struct MacCommand: Identifiable {
    let id: String
    let group: String
    let title: String
    var shortcut = ""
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

/// ⌘K: a search field over the window that finds a command and runs it with Return.
struct MacCommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Environment(\.openSettings) private var openSettings
    @EnvironmentObject private var updater: MacUpdater
    @State private var text = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    var body: some View {
        let commands = commands()
        let shown = filtered(commands)
        let grouped = text.trimmingCharacters(in: .whitespaces).isEmpty
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture { close() }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2.weight(.light))
                        .foregroundStyle(.secondary)
                    TextField("Type a command or search…", text: $text)
                        .textFieldStyle(.plain)
                        .font(.title2)
                        .focused($focused)
                        .onSubmit { run(shown, at: selection) }
                        .onKeyPress(.downArrow) { move(1, in: shown); return .handled }
                        .onKeyPress(.upArrow) { move(-1, in: shown); return .handled }
                        .onKeyPress(.escape) { close(); return .handled }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                Divider()
                list(shown, grouped: grouped)
                Divider()
                HStack(spacing: 20) {
                    Text("↑↓ move")
                    Text("↩ run")
                    Text("esc close")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.vertical, 11)
            }
            .frame(width: 640)
            .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.22), radius: 34, y: 14)
            .padding(.top, 80)
        }
        .onAppear { focused = true }
        .onChange(of: text) { selection = 0 }
    }

    private func list(_ shown: [MacCommand], grouped: Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, command in
                        if grouped && (i == 0 || shown[i - 1].group != command.group) {
                            header(command.group)
                                .font(.caption.weight(.semibold))
                                .tracking(0.4)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 22)
                                .padding(.top, i == 0 ? 6 : 18)
                                .padding(.bottom, 6)
                        }
                        row(command, title: grouped ? command.title : command.flatTitle, selected: i == selection)
                            .id(command.id)
                            .onTapGesture { run(shown, at: i) }
                    }
                }
                .padding(.vertical, 8)
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selection) {
                if shown.indices.contains(selection) { proxy.scrollTo(shown[selection].id) }
            }
        }
    }

    private func row(_ command: MacCommand, title: String, selected: Bool) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 14))
                .lineLimit(1)
            Spacer(minLength: 16)
            Text(command.shortcut)
                .font(.system(size: 12).monospaced())
                .tracking(1)
                .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(selected ? Color.accentColor : Color.clear, in: .rect(cornerRadius: 8))
        .padding(.horizontal, 10)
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
        let search = MacCommand(id: "search", group: "Mail", title: "Search mail for “\(q)”", shortcut: "") {
            ui.query = q
            ui.runSearch(model: model)
        }
        return ranked + [search]
    }

    private func move(_ delta: Int, in shown: [MacCommand]) {
        guard !shown.isEmpty else { return }
        selection = min(max(selection + delta, 0), shown.count - 1)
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
        guard ui.sidebar != "review", let id = ui.selectedThread else { return nil }
        return ui.summary(id, model: model)
    }

    private func commands() -> [MacCommand] {
        var list: [MacCommand] = []
        if let t = thread {
            list += [
                MacCommand(id: "done", group: "This thread", title: t.inInbox ? "Done" : "Move to Inbox", shortcut: "E", keywords: ["archive", "mark done"]) {
                    ui.done(t, model: model)
                },
                MacCommand(id: "star", group: "This thread", title: t.starred ? "Unstar" : "Star", shortcut: "S") {
                    ui.toggleStar(t, model: model)
                },
                MacCommand(id: "snooze", group: "This thread", title: "Snooze…", shortcut: "H", keywords: ["later", "remind"]) {
                    ui.snoozing = t
                },
                MacCommand(id: "reply", group: "This thread", title: "Reply", shortcut: "R", keywords: ["respond"]) {
                    ui.reply(t.id, all: false, model: model)
                },
                MacCommand(id: "replyAll", group: "This thread", title: "Reply all", shortcut: "A", keywords: ["respond all"]) {
                    ui.reply(t.id, all: true, model: model)
                },
                MacCommand(id: "unread", group: "This thread", title: t.unread ? "Mark read" : "Mark unread", shortcut: "U") {
                    ui.act(t.unread ? .read : .unread, on: t, model: model)
                },
            ]
        }
        let boxes: [(id: String, name: String)] = [("review", "Review")] + MacUI.mailboxes.map { ($0.id, $0.name) }
        let keys = ["review": "⌘1", "inbox": "⌘2", "starred": "⌘3"]
        for box in boxes {
            list.append(MacCommand(id: "go:\(box.id)", group: "Go to", title: box.name, shortcut: keys[box.id] ?? "") {
                ui.choose(box.id, model: model)
            })
        }
        for label in ui.sortedLabels {
            list.append(MacCommand(id: "go:label:\(label.id)", group: "Go to", title: label.name, keywords: ["sorted \(label.name)"]) {
                ui.choose("label:\(label.id)", model: model)
            })
        }
        list += [
            MacCommand(id: "compose", group: "Mail", title: "New message", shortcut: "⌘N", keywords: ["compose", "write"]) {
                ui.compose = ComposeContext()
            },
            MacCommand(id: "sync", group: "Mail", title: "Get new mail", shortcut: "⇧⌘N", keywords: ["refresh", "sync", "check mail"]) {
                Task { await model.syncAndReload() }
            },
            MacCommand(id: "sidebar", group: "App", title: "Toggle sidebar", shortcut: "⌃⌘S", keywords: ["show sidebar", "hide sidebar"]) {
                withAnimation { ui.columns = ui.columns == .all ? .doubleColumn : .all }
            },
            MacCommand(id: "settings", group: "App", title: "Settings…", shortcut: "⌘,", keywords: ["preferences"]) {
                openSettings()
            },
        ]
        if updater.canCheck {
            list.append(MacCommand(id: "update", group: "App", title: "Check for Updates…", keywords: ["update", "version"]) {
                updater.checkForUpdates()
            })
        }
        return list
    }
}
