import SwiftUI

// Packages and Travel, in the middle column: one box or pass at a time, with its slip. The latest email
// about it is on the right, and a line of the slip shows the email it came from there instead.

struct MacPackageList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        MacBeltList(items: model.packages, first: model.packages.first) { shown, reading, openEmail in
            ParcelsPage(shown: shown, reading: reading, openEmail: openEmail)
        } empty: {
            ParcelsPage.none
        }
        .task(id: model.packages.isEmpty) { if debugStartScreen() == "delivered", let last = model.packages.last { ui.show(last) } }
    }
}

struct MacTravelList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui

    var body: some View {
        MacBeltList(items: model.bookings, first: model.nextBooking()) { shown, reading, openEmail in
            PassesPage(shown: shown, reading: reading, openEmail: openEmail)
        } empty: {
            PassesPage.none
        }
        .task { if let id = await debugBooking(model), let booking = model.bookings.first(where: { $0.id == id }) { ui.show(booking) } }
    }
}

private struct MacBeltList<Item: Followed & Equatable, Page: View, Empty: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    let items: [Item]
    /// The one that opens by itself, as in a list of mail.
    let first: Item?
    /// Given the one in the middle, the email that's open and how to open another.
    @ViewBuilder let page: (Binding<String?>, String?, @escaping (ThreadSummary) -> Void) -> Page
    @ViewBuilder let empty: () -> Empty
    @FocusState private var focused: Bool

    var body: some View {
        let open = ui.openItem(in: items)
        let shown = Binding<String?>(get: { open?.id ?? ui.selectedItem }, set: { id in
            guard let item = items.first(where: { $0.id == id }), item.id != open?.id || ui.writing else { return }
            ui.show(item)
        })
        ScrollView {
            page(shown, ui.writing ? nil : ui.selectedThread) { thread in
                ui.leaveWriting()
                ui.selectedThread = thread.id
            }
            .padding(.bottom, 20)
        }
        .background(alignment: .top) { PageSky() }
        .background(.background)
        .overlay { if items.isEmpty { empty() } }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
            ui.step([.rightArrow, .downArrow].contains(press.key) ? 1 : -1, model: model)
            return .handled
        }
        .onKeyPress(phases: .down) { press in
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            return ui.handleKey(press.characters, model: model)
        }
        .onAppear { keepSelection() }
        .onChange(of: items) { keepSelection() }
        .onChange(of: ui.listFocus) { focused = true }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            if !ui.writing { focused = true }
        }
    }

    private func keepSelection() {
        if !ui.writing, ui.openItem(in: items) == nil, let first { ui.show(first) }
    }
}

extension MacUI {
    /// What a page that isn't a list of mail goes through one at a time.
    func followed(_ model: AppModel) -> [any Followed]? {
        switch sidebar {
        case AppModel.packagesPlace: model.packages
        case AppModel.travelPlace: model.bookings
        default: nil
        }
    }

    /// The package or booking that the email on the right is about. Two can share one email.
    func openItem(in items: [any Followed]) -> (any Followed)? {
        let here = items.filter { $0.holds(selectedThread) }
        return here.first { $0.id == selectedItem } ?? here.first
    }

    func show(_ item: any Followed) {
        leaveWriting()
        selectedItem = item.id
        if selectedThread != item.thread.id { selectedThread = item.thread.id }
    }

    /// J, K and the arrows go from one to the next.
    func stepItem(_ delta: Int, in items: [any Followed]) {
        guard !items.isEmpty else { return }
        let i = openItem(in: items).flatMap { open in items.firstIndex { $0.id == open.id } }
        let next = items[min(max((i ?? -delta) + delta, 0), items.count - 1)]
        withAnimation(Motion.page) { show(next) }
    }
}
