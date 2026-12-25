import SwiftUI

/// The one screen of the app. The header (Header.swift) stays while the pages turn under it. The bar along the bottom turns between the inbox and its splits, your
/// other sections, and Review, side by side like pages. The side menu goes everywhere, and holds what you
/// only look at now and then. Search is an icon at the top, or pull the list down.
struct MailView: View {
    @Environment(AppModel.self) private var model
    @State private var compose: DraftWriter?
    /// The page that isn't a list of mail, when one is open: Today, Review, Packages or Travel.
    @State private var aside: String?
    /// An answer is being typed on Today.
    @State private var typing = false
    /// When you last left the app.
    @State private var left: Date?
    @Environment(\.scenePhase) private var scenePhase
    @State private var searching = false
    @State private var pull = SearchPull()
    @State private var showSettings = false
    @State private var showCalendar = false
    @State private var showCleanup = false
    @State private var path: [ThreadSummary] = []
    @State private var picking = Picking()
    @State private var turn = PageTurn()
    @State private var menu = SideMenuPull()
    @State private var width: CGFloat = 0
    @State private var header = HeaderMotion()
    @State private var places = RowPlaces()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(today: Bool) { _aside = State(initialValue: today ? AppModel.todayPlace : nil) }

    /// The page on screen: a place in the mail, Today, Review, Packages or Travel.
    private var page: String { aside ?? model.place }
    private var title: String {
        switch aside {
        case nil: model.mailboxTitle
        case AppModel.todayPlace: "Today"
        case SectionBar.review: "Review"
        case AppModel.travelPlace: "Travel"
        default: "Packages"
        }
    }

    /// The date on Today, and which account it is when there are several.
    private var subtitle: String {
        guard !picking.on else { return "" }
        let date = aside == AppModel.todayPlace ? debugClock(.now).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) : nil
        return [date, model.sendsFrom].compactMap(\.self).joined(separator: " · ")
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Group {
                    if aside == AppModel.todayPlace {
                        TodayView(typing: $typing, header: header, openEmail: { read($0) }, openPlace: { open($0) }, openCalendar: { showCalendar = true },
                                  openSettings: { showSettings = true }, openReply: { compose = $0 })
                    } else if aside == SectionBar.review {
                        ReviewView()
                    } else if aside == AppModel.travelPlace {
                        TravelView { read($0) }
                    } else if aside != nil {
                        PackagesView { read($0) }
                    } else {
                        ThreadList(threads: model.threads, title: model.mailboxTitle, swipeable: true, picking: picking, cleanUp: page == "inbox" ? { showCleanup = true } : nil,
                                   showTrips: model.isTravelMail(page) ? { open(AppModel.travelPlace, fading: true) } : nil, open: read)
                    }
                }
                .underHeader(header, today: aside == AppModel.todayPlace)
                .pullToSearch(pull, enabled: !picking.on && !searching) {
                    searching = true
                    // A pull is also how you'd ask for new mail, so it's there when the search is done.
                    Task { await model.syncAndReload() }
                }
                // A list of its own for each, so the one you leave keeps its mail as it slides away.
                .id(page)
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(SlidePage(turn: turn, width: width)))
            }
            .animation(Motion.page, value: page)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background(Color.paper)
            .overlay(alignment: .top) { top }
            .ownTopRow()
            .navigationDestination(for: ThreadSummary.self) { thread in
                ThreadDetailView(thread: thread)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Group {
                    if picking.on {
                        PickBar(picking: picking)
                    } else if !typing {
                        // Room for the section bar, below.
                        Color.clear
                            .frame(height: 62)
                            .allowsHitTesting(false)
                    }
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
            .sheet(isPresented: $showCleanup) {
                CleanupScreen()
            }
        }
        .environment(\.rowPlaces, places)
        .onAppear { places.close = { path = [] } }
        .overlay(alignment: .bottom) {
            // Out here since a bar inside gets no touches by the home indicator, where thumbs land.
            if path.isEmpty, !picking.on, !typing {
                SectionBar(chosen: page) { open($0, skimming: $1) }
                    .transition(.opacity)
            }
        }
        .animation(Motion.fade, value: path.isEmpty)
        .background(SideMenuEdge(pull: menu, enabled: path.isEmpty && !picking.on && !searching))
        .overlay {
            SideMenu(pull: menu, chosen: page, open: { open($0, fading: true) }, show: {
                switch $0 {
                case .calendar: showCalendar = true
                case .cleanup: showCleanup = true
                case .settings: showSettings = true
                }
            })
        }
        .opacity(searching ? 0 : 1)
        .accessibilityHidden(searching)
        .overlay {
            // Over everything, so the list keeps its place for when the search is done.
            if searching {
                SearchScreen { searching = false }
                    // VoiceOver stays in it, and off the list below.
                    .accessibilityAddTraits(.isModal)
                    .transition(.opacity)
            }
        }
        .animation(Motion.fade, value: searching)
        .onChange(of: searching) { if searching { picking.stop() } }
        .onChange(of: model.reopened?.id) {
            guard let taken = model.reopened else { return }
            // Today opens it in its place on the line.
            if aside == AppModel.todayPlace, path.isEmpty, model.answersToday(taken) { return }
            model.reopened = nil
            compose = DraftWriter(taken, model: model)
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background { left = .now }
            guard scenePhase == .active, let away = left?.timeIntervalSinceNow else { return }
            left = nil
            // Back after a while with nothing open: the day comes first again.
            let busy = searching || picking.on || showSettings || showCalendar || showCleanup || compose != nil || !path.isEmpty
            if away < -2 * 3600, !busy, AppModel.opensToToday(model.accountId) { open(AppModel.todayPlace) }
        }
        .task {
            switch debugStartScreen() {
            case "review": aside = SectionBar.review
            case "packages", "delivered": aside = AppModel.packagesPlace
            case let screen? where debugTravelScreens.contains(screen): aside = AppModel.travelPlace
            case "settings": showSettings = true
            case "search": searching = true
            case "menu":
                while model.packages.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                menu.open()
            case "cleanup", "cleaned", "sender-mail", "sender-email": showCleanup = true
            case "compose": debugCompose(model) { compose = $0 }
            case "new": compose = DraftWriter(ComposeContext(), model: model)
            case "calendar", "calendars", "newevent", "addedevent": showCalendar = true
            case "select":
                while model.threads.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                picking.start(with: Set(model.threads.prefix(3).map(\.id)))
            case "invite", "pictures", "write", "draft":
                while model.threads.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                let id = ["invite": "demo-recruiter", "pictures": "demo-promo", "write": "demo-project"][debugStartScreen() ?? ""] ?? "demo-dinner"
                path = model.threads.filter { $0.id == id }
            default: break
            }
            if let place = debugStartPlace() {
                while model.splits.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                open(place)
            }
        }
    }

    @ViewBuilder
    private var top: some View {
        if picking.on {
            PickHeader(picking: picking, threads: model.threads)
        } else {
            MailHeader(title: title, subtitle: subtitle, today: aside == AppModel.todayPlace, motion: header, pull: pull, openToday: { open(AppModel.todayPlace) }) {
                IconButton("line.3.horizontal", "Menu") { menu.open() }
                if aside == AppModel.todayPlace {
                    IconButton("calendar", "Calendar") { showCalendar = true }
                }
            } trailing: {
                if aside == nil {
                    IconButton("checkmark.circle", "Select") { picking.start() }
                        .disabled(model.threads.isEmpty)
                }
                IconButton("magnifyingglass", "Search") { searching = true }
                IconButton("square.and.pencil", "New message") { compose = DraftWriter(ComposeContext(), model: model) }
            }
        }
    }

    /// Opens an email. From its row, the subject grows into the title of the page.
    private func read(_ thread: ThreadSummary) {
        guard !reduceMotion, places.begin(thread.id) else { return path = [thread] }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { path = [thread] }
    }

    /// From the bar the mail turns sideways. From the side menu, which moves itself, it only fades.
    private func open(_ id: String, skimming: Bool = false, fading: Bool = false) {
        guard id != page else { return }
        turn.go(from: page, to: id, in: model.barPlaces.map(\.id) + [SectionBar.review], fading: fading)
        typing = false
        withAnimation(fading ? nil : Motion.page) { header.reset() }
        aside = [AppModel.todayPlace, SectionBar.review, AppModel.packagesPlace, AppModel.travelPlace].contains(id) ? id : nil
        // At once, so the page and its mail change together.
        if aside == nil { Task.immediate { await model.open(place: id, skimming: skimming) } }
    }
}

struct ThreadList: View {
    @Environment(AppModel.self) private var model
    let threads: [ThreadSummary]
    /// Passed in, since a list sliding away has to keep its own.
    let title: String
    var swipeable: Bool
    let picking: Picking
    /// Opens Clean Up, on the list that offers it.
    var cleanUp: (() -> Void)?
    /// Opens Travel, on the list of mail about it.
    var showTrips: (() -> Void)?
    let open: (ThreadSummary) -> Void
    @State private var snoozing: ThreadSummary?

    var body: some View {
        List {
            OfflineRow()
            if let cleanUp, !picking.on, model.offersCleanup {
                CleanupHint(open: cleanUp)
                    .plainRow()
            }
            if let showTrips, !picking.on, !model.comingBookings.isEmpty {
                TravelHint(open: showTrips)
                    .plainRow()
            }
            ForEach(threads) { thread in
                Group {
                    if picking.on {
                        let picked = picking.ids.contains(thread.id)
                        Button { picking.toggle(thread.id) } label: { ThreadRow(thread: thread, picked: picked) }
                            .buttonStyle(PressStyle())
                            .accessibilityAddTraits(picked ? .isSelected : [])
                            .sensoryFeedback(.selection, trigger: picked)
                    } else {
                        Button { open(thread) } label: { ThreadRow(thread: thread) }
                            .buttonStyle(RowButtonStyle())
                            .swipeRow(enabled: swipeable, leaves: leaves(thread)) {
                                await model.perform(.archive, on: thread)
                            } snooze: {
                                snoozing = thread
                            }
                            .contextMenu { menu(thread) }
                    }
                }
                .plainRow()
            }
        }
        .onChange(of: threads.map(\.id)) { picking.keep(in: threads) }
        // Another list now, so nothing selected in the last one carries over.
        .onChange(of: model.listMailbox) { picking.stop() }
        .onDisappear { picking.stop() }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 0)
        .scrollContentBackground(.hidden)
        .scrollEdgeEffectHidden(true, for: .all)
        // Fetch the top of the list ahead of time, so opening a thread shows it at once.
        .task(id: threads.map(\.id)) {
            // Not for a list that's only slid past on the way to another.
            let list = model.listMailbox
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, model.listMailbox == list else { return }
            await model.preloadDetails(threads.prefix(10))
        }
        .overlay {
            if threads.isEmpty, !model.loading, let problem = model.loadProblem {
                LoadProblem(problem: problem) { Task { await model.refreshAll() } }
            } else if threads.isEmpty && !model.loading {
                EmptyNote("All clear", "Nothing in \(title) right now.")
                    .padding(.top, Header.title)
                    // The empty list under it can still be pulled down.
                    .allowsHitTesting(false)
            } else if threads.isEmpty {
                LoadingIndicator()
            }
        }
        .snoozeSheet($snoozing) { thread, date in
            Task { await model.perform(.snooze(date), on: thread) }
        }
    }

    /// Holding a row: Select, which starts with it, and what the swipes do.
    @ViewBuilder
    private func menu(_ thread: ThreadSummary) -> some View {
        Button("Select", icon: "checkmark.circle") { picking.start(with: [thread.id]) }
        Divider()
        Button(thread.inInbox ? "Done" : "Move to Inbox", icon: thread.inInbox ? "checkmark" : "tray.and.arrow.down") {
            act(thread.inInbox ? .archive : .unarchive, on: thread)
        }
        Button(thread.starred ? "Unstar" : "Star", icon: thread.starred ? "star.slash" : "star") {
            act(thread.starred ? .unstar : .star, on: thread)
        }
        Button("Snooze", icon: "clock") { snoozing = thread }
        Menu("Category", icon: "tag") {
            CategoryChoices(current: model.category(of: thread)) { act($0, on: thread) }
        }
        Button(thread.unread ? "Mark Read" : "Mark Unread", icon: thread.unread ? "envelope.open" : "envelope.badge") {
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

/// Who wrote, and what about. The mark in front is red when it waits for your answer, and a dot when it's new.
struct ThreadRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.rowPlaces) private var places
    let thread: ThreadSummary
    /// What was searched for. The row then also shows the words around it.
    var found: String?
    /// While you select several: whether this one is.
    var picked: Bool?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let picked {
                PickMark(on: picked)
                    .padding(.trailing, 14)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            MailMark(needsYou: thread.inInbox && model.category(of: thread) == .needsReply, unread: thread.unread)
                .padding(.top, 2)
                .frame(width: 32, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(thread.correspondent)
                        .font(.tern(.body, thread.unread ? .semibold : .regular))
                        .lineLimit(1)
                    if thread.messageCount > 1 {
                        Text("\(thread.messageCount)")
                            .foregroundStyle(.softer)
                    }
                    Spacer(minLength: 8)
                    if thread.starred {
                        LineIcon("star.fill", size: 15)
                            .foregroundStyle(Color.sand)
                            .accessibilityLabel("Starred")
                    }
                    Text(Fmt.short(thread.lastMessageAt))
                        .foregroundStyle(.softer)
                        .fixedSize()
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(thread.subject.isEmpty ? "(no subject)" : thread.subject)
                        .foregroundStyle(.softer)
                        .lineLimit(1)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { places?.subjects[thread.id] = $0 }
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
        .padding(.horizontal, Look.margin)
        .padding(.vertical, 14)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Where each email's subject is on the screen, so it can grow into the title from there.
final class RowPlaces {
    var subjects: [String: CGRect] = [:]
    /// Takes the open email off the list. Dismissing it from inside would slide it away, which its subject has already done.
    var close: (() -> Void)?
    /// The one that's opening from its row.
    private(set) var opening: String?

    /// Whether it's on the screen to start from.
    func begin(_ id: String) -> Bool {
        guard let place = subjects[id], place.width > 0, place.minY > 60 else { return false }
        opening = id
        return true
    }

    func take(_ id: String) -> CGRect? {
        guard opening == id else { return nil }
        opening = nil
        return subjects[id]
    }
}

extension EnvironmentValues {
    @Entry var rowPlaces: RowPlaces?
}

extension View {
    /// A list's row without anything of the list's own.
    func plainRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.paper)
    }
}
