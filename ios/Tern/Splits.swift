import SwiftUI

// The split inbox, shared by the Mac and the phone: the Inbox as tabs the person defines, each one
// the inbox threads that carry any of its labels. The server decides which tab a thread is in.

/// A tab of the split inbox, with how many inbox threads it holds. The first one is always "other", shown as Inbox: the mail no split takes.
nonisolated struct SplitTab: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var labels: [String]
    var count: Int
    var unread: Int

    var isOther: Bool { id == "other" }
}

/// A split being edited. New ones have no server id until they're saved.
struct SplitDraft: Identifiable, Hashable {
    let id = UUID()
    var serverId: String?
    var name: String
    var labels: [String]
}

/// A split picked up to be put somewhere else among the others: a tab along the Mac's row, or a row
/// down the phone's side menu. The rest make way as it passes their middles.
nonisolated struct SplitLift: Equatable {
    let id: String
    let from: Int
    /// How long each split is in the direction they're laid out, in their order when it was picked up.
    let sizes: [CGFloat]
    let gap: CGFloat
    /// How far it has been dragged.
    private(set) var moved: CGFloat = 0

    init(id: String, from: Int, sizes: [CGFloat], gap: CGFloat) {
        self.id = id
        self.from = from
        self.sizes = sizes
        self.gap = gap
    }

    /// Follows the pointer or finger, as far as the first and last places.
    mutating func move(_ distance: CGFloat) {
        moved = min(max(distance, -length(0 ..< from)), length(from + 1 ..< sizes.count))
    }

    /// The place it would drop into.
    var to: Int {
        if moved > 0 { return (from + 1 ..< sizes.count).last { moved > length(from + 1 ..< $0) + gap + sizes[$0] / 2 } ?? from }
        return (0 ..< from).first { -moved > length($0 + 1 ..< from) + gap + sizes[$0] / 2 } ?? from
    }

    /// How far a split is from its own place meanwhile.
    func offset(_ i: Int) -> CGFloat {
        if i == from { return moved }
        if i > from, i <= to { return -(sizes[from] + gap) }
        if i < from, i >= to { return sizes[from] + gap }
        return 0
    }

    private func length(_ range: Range<Int>) -> CGFloat { range.reduce(0) { $0 + sizes[$1] + gap } }
}

extension MailLabel {
    /// Gmail's own labels a split can use, by the names Gmail shows.
    private static let gmailNames: [String: String] = [
        "IMPORTANT": "Important",
        "STARRED": "Starred",
        "UNREAD": "Unread",
        "CATEGORY_PERSONAL": "Primary",
        "CATEGORY_UPDATES": "Updates",
        "CATEGORY_PROMOTIONS": "Promotions",
        "CATEGORY_SOCIAL": "Social",
        "CATEGORY_FORUMS": "Forums",
    ]

    var displayName: String { Self.gmailNames[id] ?? name }

    /// The icon for a label or split by its name: the sorter's own, and Gmail's that have one.
    static func icon(for name: String) -> String {
        switch name {
        case "Needs reply": "arrowshape.turn.up.left"
        case "Travel": "airplane"
        case "Receipts": "receipt"
        case "Newsletters": "newspaper"
        case "Notifications": "bell"
        case "Promos", "Promotions": "megaphone"
        case "Starred": "star"
        case "Important": "bookmark"
        default: "tag"
        }
    }

    /// Labels a split can be made of: Gmail's Important and tabs, then the person's own.
    static func splittable(_ labels: [MailLabel]) -> (gmail: [MailLabel], yours: [MailLabel]) {
        let gmail = gmailNames.keys.sorted().compactMap { id in labels.first { $0.id == id } }
            .sorted { $0.displayName < $1.displayName }
        let yours = labels.filter { $0.type == "user" && !$0.name.hasPrefix("Tern/") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (gmail, yours)
    }
}

// ---------- the tabs ----------

#if os(iOS)
/// Somewhere the phone's bottom bar and side menu go: a tab of the split inbox ("split:<id>"), or a
/// mailbox by its id. The inbox is always "inbox", with splits or without.
struct MailPlace: Identifiable, Hashable {
    let id: String
    let name: String
    let count: Int
    let unread: Int

    /// Whether it's the inbox or part of it: the lists you clear.
    var inInbox: Bool { id == "inbox" || id.hasPrefix("split:") || id.hasPrefix("label:") }

    /// A split has the icon of the mailbox it shares a name with.
    var icon: String {
        switch id {
        case "inbox": "tray"
        case "snoozed": "clock"
        case "sent": "paperplane"
        case AppModel.packagesPlace: "shippingbox"
        case AppModel.travelPlace: "airplane.departure"
        case AppModel.todayPlace: "sun.max"
        default: MailLabel.icon(for: name)
        }
    }
}

extension AppModel {
    /// The place on screen.
    var place: String { listMailbox == "split:other" ? "inbox" : listMailbox }

    /// The inbox, then its splits with mail in them.
    var inboxPlaces: [MailPlace] {
        if splits.isEmpty { return sections.filter { $0.id == "inbox" }.map(MailPlace.init) }
        return visibleSplits.map { MailPlace(id: $0.isOther ? "inbox" : "split:\($0.id)", name: $0.name, count: $0.count, unread: $0.unread) }
    }

    /// Starred, the labels with mail in the inbox, Snoozed, and Sent. A label that empties while you're on it
    /// stays until you leave, as a split does.
    var otherPlaces: [MailPlace] {
        // Without the inbox nothing has loaded yet, and Sent alone would look like all there is.
        guard !sections.isEmpty else { return [] }
        return sections.filter { $0.id != "inbox" && ($0.count > 0 || !$0.id.hasPrefix("label:") || $0.id == mailbox) }.map(MailPlace.init)
            + [MailPlace(id: "sent", name: "Sent", count: 0, unread: 0)]
    }

    /// Today, once there's mail for the rest of the bar as well.
    var todayPlaces: [MailPlace] { sections.isEmpty ? [] : [MailPlace(id: Self.todayPlace, name: "Today", count: 0, unread: 0)] }

    /// Everything for the bottom bar, each thing once. Sent, Packages and Travel are only in the side menu, as you
    /// look at them now and then. A split takes the place of the mailbox it's
    /// made from, so there aren't two called Starred. The side menu still opens that mailbox, which
    /// then stands in the split's place while it's open.
    var barPlaces: [MailPlace] {
        var bar = inboxPlaces
        for other in otherPlaces where other.id != "sent" {
            let twin = visibleSplits.first { tab in
                !tab.isOther && (tab.name.localizedCaseInsensitiveCompare(other.name) == .orderedSame
                    || tab.labels.count == 1 && tab.labels[0] == other.label)
            }
            if let twin, let at = bar.firstIndex(where: { $0.id == "split:\(twin.id)" }) {
                if other.id == mailbox { bar[at] = other }
            } else {
                bar.append(other)
            }
        }
        return todayPlaces + bar
    }

    /// `skimming` is while a finger slides along the bar: only a place it rests on asks the server.
    func open(place id: String, skimming: Bool = false) async {
        if id == "inbox", !splits.isEmpty {
            await select(split: "other", skimming: skimming)
        } else if id.hasPrefix("split:") {
            await select(split: String(id.dropFirst("split:".count)), skimming: skimming)
        } else {
            await select(mailbox: id, skimming: skimming)
        }
    }
}

private extension MailPlace {
    init(_ section: MailSection) { self.init(id: section.id, name: section.name, count: section.count, unread: section.unread ?? 0) }

    /// The Gmail label this mailbox shows, for telling whether a split is made from the same one.
    var label: String? {
        if id == "starred" { return "STARRED" }
        return id.hasPrefix("label:") ? String(id.dropFirst("label:".count)) : nil
    }
}
#endif

#if os(macOS)
/// The Mac's row of tabs above the inbox list (the phone has them on its bottom bar, `SectionBar`): plain words, the chosen one with a line under it.
/// Hold a split and drag it to move it among the others. Shows nothing when there's only one list to see.
struct SplitTabBar: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Namespace private var underline
    @State private var slide = TabSlide()
    /// The split being moved.
    @State private var lift: SplitLift?
    private static let gap: CGFloat = 18
    private static let margin: CGFloat = 16

    var body: some View {
        let tabs = tabs
        if model.splitsOn, model.visibleSplits.count > 1 {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Self.gap) {
                        ForEach(tabs) { tab in
                            tabButton(tab, on: tab.id == chosen)
                                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { slide.widths[tab.id] = $0 }
                                .modifier(Lifted(lift: lift, id: tab.id, place: movable.firstIndex(of: tab.id)))
                                .contextMenu { moves(tab) }
                                .id(tab.id)
                        }
                    }
                    .padding(.horizontal, Self.margin)
                }
                .modifier(DragTabs(slide: slide, lift: $lift, pick: pick, drop: { model.moveSplit($0.id, to: $0.to) }))
                // One that comes or goes meanwhile leaves the places wrong, so it's put back.
                .onChange(of: tabs.map(\.id)) { lift = nil }
                .onChange(of: chosen) {
                    withAnimation(Motion.quick) { proxy.scrollTo(chosen, anchor: .center) }
                }
            }
            .overlay(alignment: .bottom) { Divider() }
            // Animated here, not where the tab is chosen, so the list below swaps without sliding.
            .animation(Motion.quick, value: chosen)
            .font(.callout)
            .background(.background)
        }
    }

    private var chosen: String { ui.sidebar == AppModel.todayPlace ? ui.sidebar : model.activeSplit }

    /// Today, then the splits.
    private var tabs: [SplitTab] {
        [SplitTab(id: AppModel.todayPlace, name: "Today", labels: [], count: 0, unread: 0)] + model.visibleSplits
    }

    /// The splits that can move, in order: all but Inbox, which stays first.
    private var movable: [String] { model.visibleSplits.filter { !$0.isOther }.map(\.id) }

    /// The split at this distance along the row, picked up.
    private func pick(at x: CGFloat) -> SplitLift? {
        var end = Self.margin
        for tab in tabs {
            let start = end
            end += slide.widths[tab.id] ?? 0
            if x >= start - Self.gap / 2, x < end + Self.gap / 2 {
                let movable = movable
                guard movable.count > 1, let from = movable.firstIndex(of: tab.id) else { return nil }
                return SplitLift(id: tab.id, from: from, sizes: movable.map { slide.widths[$0] ?? 0 }, gap: Self.gap)
            }
            end += Self.gap
        }
        return nil
    }

    @ViewBuilder
    private func moves(_ tab: SplitTab) -> some View {
        let movable = movable
        if movable.count > 1, let at = movable.firstIndex(of: tab.id) {
            Button("Move Left") { model.moveSplit(tab.id, to: at - 1) }
                .disabled(at == 0)
            Button("Move Right") { model.moveSplit(tab.id, to: at + 1) }
                .disabled(at == movable.count - 1)
        }
    }

    private func open(_ tab: SplitTab) {
        guard tab.id != AppModel.todayPlace else { return ui.choose(tab.id, model: model) }
        if ui.sidebar == AppModel.todayPlace { ui.choose("inbox", model: model) }
        Task { await model.select(split: tab.id) }
    }

    private func tabButton(_ tab: SplitTab, on: Bool) -> some View {
        let held = lift?.id == tab.id
        return Button {
            // Letting go after dragging the row isn't a click on the tab under the pointer.
            guard !slide.dragging else { return }
            open(tab)
        } label: {
            HStack(spacing: 4) {
                // The semibold copy holds the width, so tabs don't shift when the bold one moves.
                Text(tab.name)
                    .hidden()
                    .overlay {
                        // Two copies that crossfade: a weight change can't animate smoothly.
                        Text(tab.name).opacity(on ? 1 : 0)
                        Text(tab.name).foregroundStyle(held ? .primary : .secondary).opacity(on ? 0 : 1)
                    }
                if tab.count > 0 {
                    Text(tab.count.formatted())
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 9)
            .overlay(alignment: .bottom) {
                if on {
                    Rectangle()
                        .fill(Color.ink)
                        .frame(height: 2)
                        .matchedGeometryEffect(id: "underline", in: underline)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(dims: !held))
        .accessibilityLabel(tab.count > 0 ? "\(tab.name), \(tab.count)" : tab.name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A tab as it's moved, or as it makes way for the one that is.
private struct Lifted: ViewModifier {
    let lift: SplitLift?
    let id: String
    /// Its place among the splits that can move.
    let place: Int?

    func body(content: Content) -> some View {
        let up = lift?.id == id
        content
            .background {
                Rectangle()
                    .fill(.background)
                    .shadow(color: .black.opacity(0.22), radius: 4, y: 1)
                    .padding(.horizontal, -8)
                    .padding(.vertical, 3)
                    .opacity(up ? 1 : 0)
            }
            .animation(Motion.quick, value: up)
            .offset(x: place.flatMap { lift?.offset($0) } ?? 0)
            // The one that's held stays under the pointer.
            .animation(up ? nil : Motion.move, value: lift?.to)
            .zIndex(up ? 1 : 0)
    }
}

/// Where the row of tabs is, and what the mouse is doing to it. Held by reference, so sliding it doesn't redraw the tabs.
final class TabSlide {
    var offset: CGFloat = 0
    /// How far it can slide: nothing when all the tabs fit.
    var limit: CGFloat = 0
    /// How much of it shows.
    var width: CGFloat = 0
    /// How wide each tab is, by id.
    var widths: [String: CGFloat] = [:]
    /// Where the row was when a drag began to slide it.
    var start: CGFloat?
    /// The mouse has moved too far for a click.
    var dragging = false
    /// Where the pointer is over the row, while the button is down.
    var pointer: CGFloat?
    /// Where along the row the split was picked up.
    var grabbed: CGFloat = 0
    /// Picks up the split under the pointer once it has been held, then keeps the row moving at an edge.
    var hold: Task<Void, Never>?
}

/// Slides a row sideways with the mouse, as a swipe does on a trackpad and on the phone: it
/// follows the pointer, glides on from a flick, and fades out at an edge with more past it.
/// Held for a moment first, a split comes along instead, to be put somewhere else. When all the tabs
/// fit there's nothing to slide, so then it comes along at once.
private struct DragTabs: ViewModifier {
    let slide: TabSlide
    @Binding var lift: SplitLift?
    /// The split at this distance along the row, if it can move.
    let pick: (CGFloat) -> SplitLift?
    let drop: (SplitLift) -> Void
    @State private var position = ScrollPosition(edge: .leading)
    @State private var more = More()
    @GestureState private var pressed = false

    private struct More: Equatable {
        var before = false
        var after = false
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: [CGFloat].self) { area in
                [area.contentOffset.x, max(0, area.contentSize.width - area.containerSize.width), area.containerSize.width]
            } action: { _, now in
                slide.offset = now[0]
                slide.limit = now[1]
                slide.width = now[2]
                let edges = More(before: now[0] > 1, after: now[0] < now[1] - 1)
                if more != edges { more = edges }
            }
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(more.before ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 24)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(more.after ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 24)
                }
            }
            .simultaneousGesture(
                // In the space of the row's window, since the row itself moves under the pointer.
                DragGesture(minimumDistance: 0, coordinateSpace: .named("tabs"))
                    .updating($pressed) { _, on, _ in on = true }
                    .onChanged { drag in
                        if slide.pointer == nil { hold(at: drag.startLocation.x) }
                        slide.pointer = drag.location.x
                        if lift != nil { return follow() }
                        if slide.start == nil {
                            // Once dragging, it's a split that was put back because the tabs changed.
                            guard abs(drag.translation.width) > 6, !slide.dragging else { return }
                            slide.hold?.cancel()
                            guard slide.limit > 0 else { return pickUp(at: drag.startLocation.x) }
                            slide.start = slide.offset
                            slide.dragging = true
                        }
                        position.scrollTo(x: held((slide.start ?? 0) - drag.translation.width))
                    }
                    .onEnded { drag in
                        if let start = slide.start {
                            withAnimation(Motion.move) { position.scrollTo(x: held(start - drag.predictedEndTranslation.width)) }
                        }
                        letGo()
                    }
            )
            .coordinateSpace(.named("tabs"))
            // Also when the system took the mouse away, which ends no drag.
            .onChange(of: pressed) { if !pressed { letGo() } }
    }

    private func held(_ x: CGFloat) -> CGFloat { min(max(x, 0), slide.limit) }

    private func hold(at x: CGFloat) {
        slide.hold?.cancel()
        slide.hold = Task {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { pickUp(at: x) }
        }
    }

    private func pickUp(at x: CGFloat) {
        guard lift == nil, let picked = pick(x + slide.offset) else { return }
        slide.grabbed = x + slide.offset
        lift = picked
        follow()
        slide.hold = Task {
            while !Task.isCancelled, lift != nil {
                // Near an edge the row moves on by itself, faster the nearer.
                if let x = slide.pointer, slide.limit > 0 {
                    let edge: CGFloat = 32
                    let push = x < edge ? x - edge : max(0, x - (slide.width - edge))
                    let next = held(slide.offset + min(max(push / 4, -9), 9))
                    if next != slide.offset { position.scrollTo(x: next) }
                    follow()
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// Keeps the split under the pointer, wherever the row has gone.
    private func follow() {
        guard var now = lift, let x = slide.pointer else { return }
        now.move(x + slide.offset - slide.grabbed)
        // Held and let go without moving, it was only a slow click.
        if abs(now.moved) > 3 { slide.dragging = true }
        if now != lift { lift = now }
    }

    private func letGo() {
        slide.hold?.cancel()
        slide.pointer = nil
        slide.start = nil
        if let lift {
            withAnimation(Motion.move) {
                self.lift = nil
                drop(lift)
            }
        }
        // After the click that ends the drag has been and gone.
        if slide.dragging { Task { slide.dragging = false } }
    }
}
#endif

// ---------- editing ----------

/// The list of splits, in order, with Save. On the phone it's pushed from Settings; on the Mac
/// it's a sheet from Settings.
struct SplitsEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [SplitDraft] = []
    @State private var labels: [MailLabel] = []
    @State private var problem: String?
    @State private var saving = false
    @State private var loaded = false

    #if os(iOS)
    private static let moving = "To move one, hold it here, or hold it in the side menu and drag."
    #else
    private static let moving = "To move one, right-click it here, or hold its tab above the inbox and drag."
    #endif

    var body: some View {
        Form {
            Section {
                ForEach(drafts) { draft in
                    NavigationLink {
                        SplitDetail(draft: binding(draft), labels: labels) {
                            drafts.removeAll { $0.id == draft.id }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(draft.name.isEmpty ? "Untitled" : draft.name)
                            Text(summary(draft))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(OpensPageStyle())
                    .contextMenu {
                        if let at = drafts.firstIndex(of: draft), drafts.count > 1 {
                            Button("Move Up") { withAnimation(Motion.move) { drafts.swapAt(at, at - 1) } }
                                .disabled(at == 0)
                            Button("Move Down") { withAnimation(Motion.move) { drafts.swapAt(at, at + 1) } }
                                .disabled(at == drafts.count - 1)
                        }
                        Button("Delete Split", role: .destructive) { withAnimation(Motion.move) { drafts.removeAll { $0.id == draft.id } } }
                    }
                }
                Button("Add Split") {
                    drafts.append(SplitDraft(name: "", labels: []))
                }
            } footer: {
                Text("Each split is a tab in your inbox, holding mail with any of its labels. A thread shows in the first split it matches, top to bottom, and the Inbox tab holds the rest. \(Self.moving) A split with no mail stays hidden until some arrives. With no splits, the inbox is one list.")
            }
            if let problem {
                Section {
                    Text(problem)
                        .foregroundStyle(Color.problem)
                }
            }
        }
        .formStyle(.paper)
        #if os(iOS)
        .paperPage("Splits") {
            Button("Save") { Task { await save() } }
                .buttonStyle(.square(.filled, small: true))
                .disabled(saving)
                .padding(.trailing, 9)
        }
        #else
        .navigationTitle("Inbox Splits")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(saving)
            }
        }
        #endif
        .task {
            // Runs again each time a split's screen closes; only the first time sets up the list.
            guard !loaded else { return }
            loaded = true
            drafts = model.splits.filter { !$0.isOther }.map { SplitDraft(serverId: $0.id, name: $0.name, labels: $0.labels) }
            labels = model.labels
        }
    }

    /// A split's binding by id, not by position, so it stays safe while the list changes under it
    /// (a delete, a move) and the split's screen is still on its way out.
    private func binding(_ draft: SplitDraft) -> Binding<SplitDraft> {
        Binding(
            get: { drafts.first { $0.id == draft.id } ?? draft },
            set: { new in
                if let i = drafts.firstIndex(where: { $0.id == draft.id }) { drafts[i] = new }
            }
        )
    }

    private func summary(_ draft: SplitDraft) -> String {
        let names = draft.labels.map { id in labels.first { $0.id == id }?.displayName ?? id }
        return names.isEmpty ? "No labels yet" : names.joined(separator: ", ")
    }

    private func save() async {
        saving = true
        defer { saving = false }
        problem = await model.saveSplits(drafts)
        if problem == nil { dismiss() }
    }
}

/// One split: its name, which labels put mail in it, and Delete.
struct SplitDetail: View {
    @Binding var draft: SplitDraft
    let labels: [MailLabel]
    let delete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    var body: some View {
        let groups = MailLabel.splittable(labels)
        Form {
            Section {
                TextField("Name", text: $draft.name, prompt: Text("Important"))
            }
            Section {
                TextField("Find a label", text: $filter, prompt: Text("Find a label"))
                    .autocorrectionDisabled()
            }
            labelSection("Gmail", groups.gmail)
            labelSection("Your labels", groups.yours)
            Section {
                Button("Delete Split", role: .destructive) {
                    delete()
                    dismiss()
                }
            }
        }
        .formStyle(.paper)
        .paperPage(draft.name.isEmpty ? "New Split" : draft.name)
    }

    @ViewBuilder
    private func labelSection(_ title: String, _ list: [MailLabel]) -> some View {
        let shown = filter.isEmpty ? list : list.filter { $0.displayName.localizedCaseInsensitiveContains(filter) }
        if !shown.isEmpty {
            Section(title) {
                ForEach(shown) { label in
                    let on = draft.labels.contains(label.id)
                    Button {
                        if on { draft.labels.removeAll { $0 == label.id } } else { draft.labels.append(label.id) }
                    } label: {
                        HStack {
                            Text(label.displayName)
                                .foregroundStyle(.primary)
                            Spacer()
                            if on {
                                LineIcon("checkmark")
                                    .foregroundStyle(Color.ink)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }
}
