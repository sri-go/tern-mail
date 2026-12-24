import SwiftUI

// Packages as the things themselves, on the Mac and the phone: a box with its day on the label, and the
// packing slip that comes out from under it with a line for every email.

/// The boxes side by side, and the slip of the one in the middle.
struct ParcelsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    /// The box in the middle. The first when nil.
    @Binding var shown: String?
    /// The email open beside the boxes, on the Mac.
    var reading: String?
    let openEmail: (ThreadSummary) -> Void

    var body: some View {
        Belt(items: model.packages, shown: $shown, size: ParcelBox.size) { package, current in
            ParcelBox(package: package, current: current)
        } slip: { package in
            PackingSlip(steps: package.steps(), reference: package.reference, action: action(package), reading: reading, openEmail: openEmail)
        } menu: { package in
            if let page = package.trackingPage {
                Link(destination: page) { Label("Track Package", systemImage: "arrow.up.right") }
            }
            Button("Show Latest Email", systemImage: "envelope") { openEmail(package.thread) }
            CopyTrackingButton(package: package)
        }
    }

    private func action(_ package: Package) -> PackingSlip.Action {
        let carrier = package.carrier ?? "carrier"
        guard let page = package.trackingPage else { return .init(title: "Open Email") { openEmail(package.thread) } }
        return .init(title: "Track with \(carrier)", help: "Open the \(carrier) tracking page") { openURL(page) }
    }

    static var none: some View {
        ContentUnavailableView("No packages", systemImage: "shippingbox", description: Text("When a store or carrier emails you that something shipped, it shows up here."))
    }
}

/// Cardboard, tape and paper. The label is the same in the dark: it's a sticker.
private enum Card {
    static let front = shade(0xDCB988, 0xC39A63)
    static let flap = shade(0xC99F69, 0xA17A47)
    static let tape = shade(0xF3E3CB, 0xECD3AB)
    static let label = shade(0xFFFDF7, 0xFFFDF7)
    static let ink = shade(0x1D1710, 0x1D1710)
    static let faded = shade(0x5D564D, 0x5D564D)
    static let stamp = shade(0x127A72, 0x127A72)

    private static func shade(_ light: UInt32, _ dark: UInt32) -> Color { Looks.ColorChoice("card", light, dark).shown }
}

/// One package as a box, with the store and the day on its label.
struct ParcelBox: View {
    let package: Package
    /// It's the one in the middle.
    let current: Bool

    #if os(iOS)
    static let size = CGSize(width: 270, height: 196)
    #else
    static let size = CGSize(width: 244, height: 176)
    #endif

    private var day: String { package.day() ?? (package.status == .delivered ? "Delivered" : "On its way") }

    /// Under the day: the hours it should come between, or else where it is.
    private var note: String {
        if package.status == .delivered, let place = package.place, !place.isEmpty { return place }
        if package.status != .delayed, let hours = package.hours { return hours }
        return day == package.progress ? package.reference ?? "" : package.progress
    }

    var body: some View {
        ZStack(alignment: .top) {
            Card.front
            Card.flap.frame(height: Self.size.height * 0.21)
            Card.tape.opacity(0.85).frame(width: 46, height: Self.size.height * 0.4)
            label
                .padding(EdgeInsets(top: Self.size.height * 0.275, leading: 18, bottom: 16, trailing: 18))
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(.rect(cornerRadius: 10))
        .shadow(color: .black.opacity(0.28), radius: 9, y: 9)
        .stamped(package.status == .delivered ? Stamp(id: package.id, text: "Delivered", color: Card.stamp, paper: Card.label) : nil, current: current,
                 inset: EdgeInsets(top: 0, leading: 0, bottom: 24, trailing: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([package.store, package.day(), package.progress].compactMap(\.self).joined(separator: ", "))
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(package.store)
                .font(.subheadline.weight(.semibold))
            Text(day)
                .font(.title.weight(.bold))
                .minimumScaleFactor(0.6)
            Text(note)
                .font(.footnote)
                .foregroundStyle(Card.faded)
            Spacer(minLength: 4)
            Barcode(text: package.id, ink: Card.ink)
                .frame(height: 20)
        }
        .lineLimit(1)
        .foregroundStyle(Card.ink)
        // The box doesn't grow, so its words stop too.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Card.label, in: .rect(cornerRadius: 4))
    }
}
