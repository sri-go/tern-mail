import SwiftUI

// Packages as the things themselves, on the Mac and the phone: a box with its day on it, and the steps
// that come out from under it with a line for every email.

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
        Belt(items: model.packages, shown: $shown, size: ParcelBox.size, color: .sand) { package, current in
            ParcelBox(package: package, current: current)
        } slip: { package in
            PackingSlip(steps: package.steps(), color: .sand, reference: package.reference, action: action(package), reading: reading, openEmail: openEmail)
        } menu: { package in
            if let page = package.trackingPage {
                Link(destination: page) { Label("Track Package", icon: "arrow.up.right") }
            }
            Button("Show Latest Email", icon: "envelope") { openEmail(package.thread) }
            CopyTrackingButton(package: package)
        }
    }

    private func action(_ package: Package) -> PackingSlip.Action {
        let carrier = package.carrier ?? "carrier"
        guard let page = package.trackingPage else { return .init(title: "Open Email") { openEmail(package.thread) } }
        return .init(title: "Track with \(carrier)", help: "Open the \(carrier) tracking page") { openURL(page) }
    }

    static var none: some View {
        EmptyNote("No packages", "When a store or carrier emails you that something shipped, it shows up here.")
    }
}

/// One package as a box: the day on its side, the store under it, and when it comes where the flap folds back.
struct ParcelBox: View {
    let package: Package
    /// It's the one in the middle.
    let current: Bool

    #if os(iOS)
    static let size = CGSize(width: 322, height: 212)
    #else
    static let size = CGSize(width: 288, height: 188)
    #endif

    private var day: String { package.day() ?? (package.status == .delivered ? "Delivered" : "On its way") }

    /// The hours it should come between, or else where it is.
    private var note: String {
        if package.status == .delivered, let place = package.place, !place.isEmpty { return place }
        if package.status != .delayed, let hours = package.hours { return hours.replacingOccurrences(of: " – ", with: " to\n") }
        return day == package.progress ? "" : package.progress
    }

    var body: some View {
        // A box that has come is empty.
        let full = package.status != .delivered
        ZStack {
            if full {
                Flap().fill(Color.sand)
            } else {
                Flap().stroke(Color.line, lineWidth: Look.line)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(day)
                    .bigTitle(40)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.trailing, 40)
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 0) {
                    Text(package.store)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .frame(width: Self.size.width * 0.4, alignment: .leading)
                    Spacer(minLength: 0)
                    Text(note)
                        .foregroundStyle(Color.ink)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .frame(width: Self.size.width * 0.32, alignment: .trailing)
                }
            }
            .foregroundStyle(full ? Color.onSand : Color.ink)
            .padding(18)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(full ? Color.paleSand : Color.paper)
        .overlay { if !full { Rectangle().strokeBorder(Color.line, lineWidth: Look.line) } }
        // The box doesn't grow, so its words stop too.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .stamped(full ? nil : Stamp(id: package.id, text: "Delivered"), current: current,
                 inset: EdgeInsets(top: 0, leading: 0, bottom: 18, trailing: 18))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([package.store, package.day(), package.progress].compactMap(\.self).joined(separator: ", "))
    }

    /// The side of the box, with one corner folded back.
    private struct Flap: Shape {
        func path(in rect: CGRect) -> Path {
            Path {
                $0.move(to: rect.origin)
                $0.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                $0.addLine(to: CGPoint(x: rect.minX + rect.width * 0.52, y: rect.maxY))
                $0.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                $0.closeSubpath()
            }
        }
    }
}
