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
/// Somewhere the phone's bottom bar and title menu go: a tab of the split inbox ("split:<id>"), or a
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

    /// Packages, while there are any, then Starred, the labels with mail in the inbox, Snoozed, and Sent. A label that empties while you're on
    /// it stays until you leave, as a split does.
    var otherPlaces: [MailPlace] {
        // Without the inbox nothing has loaded yet, and Sent alone would look like all there is.
        guard !sections.isEmpty else { return [] }
        return (packages.isEmpty ? [] : [MailPlace(id: Self.packagesPlace, name: "Packages", count: comingPackages.count, unread: 0)])
            + sections.filter { $0.id != "inbox" && ($0.count > 0 || !$0.id.hasPrefix("label:") || $0.id == mailbox) }.map(MailPlace.init)
            + [MailPlace(id: "sent", name: "Sent", count: 0, unread: 0)]
    }

    /// Today, once there's mail for the rest of the bar as well.
    var todayPlaces: [MailPlace] { sections.isEmpty ? [] : [MailPlace(id: Self.todayPlace, name: "Today", count: 0, unread: 0)] }

    /// Everything for the bottom bar, each thing once. A split takes the place of the mailbox it's
    /// made from, so there aren't two called Starred. The title menu still opens that mailbox, which
    /// then stands in the split's place while it's open.
    var barPlaces: [MailPlace] {
        var bar = inboxPlaces
        for other in otherPlaces where other.id != Self.packagesPlace {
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
        if let packages = otherPlaces.first(where: { $0.id == Self.packagesPlace }) {
            // Beside your orders, or after the inbox when there's no list of those.
            let orders = bar.lastIndex { place in
                isOrders(name: place.name, labels: place.label.map { [$0] } ?? splits.first { "split:\($0.id)" == place.id }?.labels ?? [])
            }
            bar.insert(packages, at: (orders ?? bar.lastIndex { $0.id == "inbox" || $0.id.hasPrefix("split:") }).map { $0 + 1 } ?? 0)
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
/// Shows nothing when there's only one list to see.
struct SplitTabBar: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Namespace private var underline
    @State private var slide = TabSlide()

    var body: some View {
        let tabs = tabs
        if model.splitsOn, model.visibleSplits.count > 1 || !model.packages.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(tabs) { tab in
                            tabButton(tab, on: tab.id == chosen)
                                .id(tab.id)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .modifier(DragToSlide(slide: slide))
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

    private var chosen: String { places.contains(ui.sidebar) ? ui.sidebar : model.activeSplit }
    /// The tabs that aren't a list of mail.
    private let places = [AppModel.todayPlace, AppModel.packagesPlace]

    /// Today, then the splits, with Packages after your orders while there are any.
    private var tabs: [SplitTab] {
        var tabs = [SplitTab(id: AppModel.todayPlace, name: "Today", labels: [], count: 0, unread: 0)] + model.visibleSplits
        guard !model.packages.isEmpty || chosen == AppModel.packagesPlace else { return tabs }
        let orders = tabs.lastIndex { model.isOrders(name: $0.name, labels: $0.labels) }
        let packages = SplitTab(id: AppModel.packagesPlace, name: "Packages", labels: [], count: model.comingPackages.count, unread: 0)
        tabs.insert(packages, at: orders.map { $0 + 1 } ?? tabs.endIndex)
        return tabs
    }

    private func open(_ tab: SplitTab) {
        guard !places.contains(tab.id) else { return ui.choose(tab.id, model: model) }
        if places.contains(ui.sidebar) { ui.choose("inbox", model: model) }
        Task { await model.select(split: tab.id) }
    }

    private func tabButton(_ tab: SplitTab, on: Bool) -> some View {
        Button {
            // Letting go after dragging the row isn't a click on the tab under the pointer.
            guard !slide.dragging else { return }
            open(tab)
        } label: {
            HStack(spacing: 4) {
                // The semibold copy holds the width, so tabs don't shift when the bold one moves.
                Text(tab.name)
                    .fontWeight(.semibold)
                    .hidden()
                    .overlay {
                        // Two copies that crossfade: a weight change can't animate smoothly.
                        Text(tab.name).fontWeight(.semibold).opacity(on ? 1 : 0)
                        Text(tab.name).foregroundStyle(.secondary).opacity(on ? 0 : 1)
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
                        .fill(Color.accentColor)
                        .frame(height: 2)
                        .matchedGeometryEffect(id: "underline", in: underline)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(tab.count > 0 ? "\(tab.name), \(tab.count)" : tab.name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Where the row of tabs is. Held by reference, so sliding it doesn't redraw the tabs.
final class TabSlide {
    var offset: CGFloat = 0
    /// How far it can slide: nothing when all the tabs fit.
    var limit: CGFloat = 0
    /// Where a drag began.
    var start: CGFloat?
    var dragging = false
}

/// Slides a row sideways with the mouse, as a swipe does on a trackpad and on the phone: it
/// follows the pointer, glides on from a flick, and fades out at an edge with more past it.
private struct DragToSlide: ViewModifier {
    let slide: TabSlide
    @State private var position = ScrollPosition(edge: .leading)
    @State private var more = More()

    private struct More: Equatable {
        var before = false
        var after = false
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: [CGFloat].self) { area in
                [area.contentOffset.x, max(0, area.contentSize.width - area.containerSize.width)]
            } action: { _, now in
                slide.offset = now[0]
                slide.limit = now[1]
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
                // Global, since the row itself moves under the pointer.
                DragGesture(minimumDistance: 6, coordinateSpace: .global)
                    .onChanged { drag in
                        guard slide.limit > 0 else { return }
                        let start = slide.start ?? slide.offset
                        slide.start = start
                        slide.dragging = true
                        position.scrollTo(x: held(start - drag.translation.width))
                    }
                    .onEnded { drag in
                        guard let start = slide.start else { return }
                        slide.start = nil
                        withAnimation(Motion.move) { position.scrollTo(x: held(start - drag.predictedEndTranslation.width)) }
                        // After the click that ends the drag has been and gone.
                        Task { slide.dragging = false }
                    }
            )
    }

    private func held(_ x: CGFloat) -> CGFloat { min(max(x, 0), slide.limit) }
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
                }
                .onMove { drafts.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { drafts.remove(atOffsets: $0) }
                Button("Add Split") {
                    drafts.append(SplitDraft(name: "", labels: []))
                }
            } footer: {
                Text("Each split is a tab in your inbox, holding mail with any of its labels. A thread shows in the first split it matches, top to bottom, and the Inbox tab holds the rest. A split with no mail stays hidden until some arrives. With no splits, the inbox is one list.")
            }
            if let problem {
                Section {
                    Text(problem)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Inbox Splits")
        .toolbar {
            #if os(iOS)
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            #else
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            #endif
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(saving)
            }
        }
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
            labelSection("Gmail", groups.gmail)
            labelSection("Your labels", groups.yours)
            Section {
                Button("Delete Split", role: .destructive) {
                    delete()
                    dismiss()
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(draft.name.isEmpty ? "New Split" : draft.name)
        .searchable(text: $filter, prompt: "Find a label")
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
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                                    .fontWeight(.semibold)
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
