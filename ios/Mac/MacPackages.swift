import SwiftUI

/// The packages on their way, in the middle column: a box at a time, with its packing slip. The latest email
/// about it is on the right, and a line of the slip shows the email it came from there instead.
struct MacPackageList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @FocusState private var focused: Bool

    var body: some View {
        let open = ui.openPackage(model: model)
        let shown = Binding<String?>(get: { open?.id ?? ui.selectedPackage }, set: { id in
            guard let package = model.packages.first(where: { $0.id == id }), package.id != open?.id || ui.writing else { return }
            ui.show(package)
        })
        ScrollView {
            ParcelsPage(shown: shown, reading: ui.writing ? nil : ui.selectedThread) { thread in
                ui.leaveWriting()
                ui.selectedThread = thread.id
            }
            .padding(.bottom, 20)
        }
        .background(alignment: .top) { ParcelsPage.sky }
        .background(.background)
        .overlay { if model.packages.isEmpty { ParcelsPage.none } }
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
        .onChange(of: model.packages) { keepSelection() }
        .onChange(of: ui.listFocus) { focused = true }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            if !ui.writing { focused = true }
        }
        .task {
            guard debugStartScreen() == "delivered" else { return }
            while model.packages.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            if let last = model.packages.last { ui.show(last) }
        }
    }

    /// The first one opens by itself, as in a list of mail.
    private func keepSelection() {
        if !ui.writing, ui.openPackage(model: model) == nil, let first = model.packages.first { ui.show(first) }
    }
}

extension MacUI {
    /// The package that the email on the right is about. Two can share one email.
    func openPackage(model: AppModel) -> Package? {
        let here = model.packages.filter { $0.holds(selectedThread) }
        return here.first { $0.id == selectedPackage } ?? here.first
    }

    func show(_ package: Package) {
        leaveWriting()
        selectedPackage = package.id
        if selectedThread != package.thread.id { selectedThread = package.thread.id }
    }

    /// J, K and the arrows go from box to box.
    func stepPackage(_ delta: Int, model: AppModel) {
        guard !model.packages.isEmpty else { return }
        let i = openPackage(model: model).flatMap { open in model.packages.firstIndex { $0.id == open.id } }
        let next = model.packages[min(max((i ?? -delta) + delta, 0), model.packages.count - 1)]
        withAnimation(Motion.page) { show(next) }
    }
}
