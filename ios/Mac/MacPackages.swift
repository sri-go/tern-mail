import SwiftUI

/// The packages on their way, in the middle column. The latest email about the chosen one is on the
/// right, and Track opens the carrier's page in the browser.
struct MacPackageList: View {
    @Environment(AppModel.self) private var model
    @Environment(MacUI.self) private var ui
    @Environment(\.openURL) private var openURL
    @FocusState private var focused: Bool

    var body: some View {
        let selection = Binding<String?>(get: { ui.writing ? nil : ui.openPackage(model: model)?.id }, set: { id in
            guard let package = model.packages.first(where: { $0.id == id }) else { return }
            ui.show(package)
        })
        List(selection: selection) {
            section("On the way", model.comingPackages)
            section("Delivered", model.deliveredPackages)
        }
        .listStyle(.inset)
        .focused($focused)
        .overlay {
            if model.packages.isEmpty {
                ContentUnavailableView("No packages", systemImage: "shippingbox", description: Text("When a store or carrier emails you that something shipped, it shows up here."))
            }
        }
        .onAppear { keepSelection() }
        .onChange(of: model.packages) { keepSelection() }
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            if !ui.writing { focused = true }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ packages: [Package]) -> some View {
        if !packages.isEmpty {
            // A row and not a Section header: the list pins the first header under the tabs, away from its rows.
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 8)
                .listRowSeparator(.hidden)
                .selectionDisabled()
                .accessibilityAddTraits(.isHeader)
            ForEach(packages) { package in
                HStack(spacing: 12) {
                    PackageRow(package: package)
                    if let page = package.trackingPage {
                        Button("Track") { openURL(page) }
                            .controlSize(.small)
                            .help("Open the \(package.carrier ?? "carrier") tracking page")
                    }
                }
                .tag(package.id)
                .contextMenu {
                    if let page = package.trackingPage {
                        Button("Track Package", systemImage: "arrow.up.right") { openURL(page) }
                    }
                    CopyTrackingButton(package: package)
                }
            }
        }
    }

    /// The first one opens by itself, as in a list of mail.
    private func keepSelection() {
        if !ui.writing, ui.openPackage(model: model) == nil, let first = model.packages.first { ui.show(first) }
    }
}

extension MacUI {
    /// The package whose email is on the right. Two can share one email.
    func openPackage(model: AppModel) -> Package? {
        let here = model.packages.filter { $0.thread.id == selectedThread }
        return here.first { $0.id == selectedPackage } ?? here.first
    }

    func show(_ package: Package) {
        leaveWriting()
        selectedPackage = package.id
        if selectedThread != package.thread.id { selectedThread = package.thread.id }
    }
}
