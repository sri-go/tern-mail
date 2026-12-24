import SwiftUI

// Packages on their way, as the server reads them from the shipping emails you get. It asks no carrier,
// so a package is only as current as its latest email, and the carrier's page is a tap away.

/// Something on its way, or just delivered.
nonisolated struct Package: Codable, Identifiable, Hashable {
    enum Status: String, Codable {
        case shipped, out, delayed, delivered

        /// One from a newer server is still a package on its way.
        init(from decoder: any Decoder) throws {
            self = try Self(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .shipped
        }
    }

    let id: String
    var store: String
    var carrier: String?
    var tracking: String?
    var order: String?
    var status: Status
    /// The day it's expected, as YYYY-MM-DD.
    var due: String?
    /// The part of that day, such as "4:30 PM – 8:30 PM".
    var hours: String?
    var deliveredOn: String?
    /// Where the building's front desk put it.
    var place: String?
    /// The carrier's page for it, when there's a number.
    var url: String?
    /// The latest email about it.
    var thread: ThreadSummary
}

nonisolated extension Package {
    var trackingPage: URL? { url.flatMap(URL.init(string:)) }

    var icon: String {
        switch status {
        case .shipped: "shippingbox"
        case .out: "truck.box"
        case .delayed: "clock.badge.exclamationmark"
        case .delivered: "checkmark"
        }
    }

    /// Where it is, and when that day: "Out for delivery, 2:15 PM – 6:15 PM".
    var progress: String {
        switch status {
        case .shipped: ["On its way", hours].compactMap(\.self).joined(separator: ", ")
        case .out: ["Out for delivery", hours].compactMap(\.self).joined(separator: ", ")
        case .delayed: "Delayed"
        case .delivered: place.map { $0.isEmpty ? "Delivered" : "Delivered, \($0)" } ?? "Delivered"
        }
    }

    /// The day to know it by: when it's due, or when it came.
    func day(now: Date = .now) -> String? {
        if let deliveredOn { return Self.name(deliveredOn, now: now) }
        guard let due, let name = Self.name(due, now: now) else { return nil }
        return Self.daysAway(due, now: now) ?? 0 < 0 ? "Was due \(name == "Yesterday" ? "yesterday" : name)" : name
    }

    /// Which one it is: the carrier and the end of the number, or the order.
    var reference: String? {
        if let tracking { return "\(carrier ?? "Tracking") …\(tracking.suffix(4))" }
        return order.map { "Order \($0)" } ?? carrier
    }

    private static func date(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func daysAway(_ day: String, now: Date) -> Int? {
        date(day).flatMap { Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: $0).day }
    }

    /// Today, Tomorrow, a weekday within the week, else the date.
    private static func name(_ day: String, now: Date) -> String? {
        guard let date = date(day), let away = daysAway(day, now: now) else { return nil }
        switch away {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case -6 ... 6: return date.formatted(.dateTime.weekday(.wide))
        default: return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }
}

extension AppModel {
    /// What the bar, the tabs and the sidebar call the list. Not a mailbox, so the server isn't asked for it.
    static let packagesPlace = "tern:packages"

    var comingPackages: [Package] { packages.filter { $0.status != .delivered } }
    var deliveredPackages: [Package] { packages.filter { $0.status == .delivered } }

    /// Whether a list holds your orders, which is where Packages goes beside.
    func isOrders(name: String, labels: [String]) -> Bool {
        labels.contains { categories[$0] == .receipts } || ["orders", "receipts"].contains(name.lowercased())
    }
}

/// What a package's row says, on the Mac and the phone.
struct PackageRow: View {
    let package: Package

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: package.icon)
                .font(.body.weight(.medium))
                .foregroundStyle(package.status == .out ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: 24)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(package.store)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let day = package.day() {
                        Text(day)
                            .foregroundStyle(package.status == .delivered ? .secondary : .primary)
                            .fixedSize()
                    }
                }
                Text(package.progress)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let reference = package.reference {
                    Text(reference)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct CopyTrackingButton: View {
    let package: Package

    var body: some View {
        if let number = package.tracking {
            Button("Copy Tracking Number", systemImage: "doc.on.doc") {
                #if os(macOS)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(number, forType: .string)
                #else
                UIPasteboard.general.string = number
                #endif
            }
        }
    }
}

#if os(iOS)
/// The phone's list. A tap opens the carrier's page, or the email when it gave no number to follow.
struct PackagesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let openEmail: (ThreadSummary) -> Void

    var body: some View {
        List {
            OfflineRow()
            section("On the Way", model.comingPackages)
            section("Delivered", model.deliveredPackages)
        }
        .listStyle(.plain)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .overlay {
            if model.packages.isEmpty {
                ContentUnavailableView("No packages", systemImage: "shippingbox", description: Text("When a store or carrier emails you that something shipped, it shows up here."))
                    // The empty list under it can still be pulled down.
                    .allowsHitTesting(false)
            }
        }
        .task { await model.refreshAll(quietly: true) }
    }

    @ViewBuilder
    private func section(_ title: String, _ packages: [Package]) -> some View {
        if !packages.isEmpty {
            Section(title) {
                ForEach(packages) { package in
                    Button {
                        if let page = package.trackingPage { openURL(page) } else { openEmail(package.thread) }
                    } label: {
                        HStack(spacing: 10) {
                            PackageRow(package: package)
                            Image(systemName: package.trackingPage == nil ? "chevron.right" : "arrow.up.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(package.trackingPage == nil ? "Opens the email" : "Opens the \(package.carrier ?? "carrier") tracking page")
                    .swipeActions(edge: .trailing) {
                        Button("Email", systemImage: "envelope") { openEmail(package.thread) }
                            .tint(.blue)
                    }
                    .contextMenu {
                        if let page = package.trackingPage {
                            Button("Track Package", systemImage: "arrow.up.right") { openURL(page) }
                        }
                        Button("Show Email", systemImage: "envelope") { openEmail(package.thread) }
                        CopyTrackingButton(package: package)
                    }
                }
            }
        }
    }
}
#endif
