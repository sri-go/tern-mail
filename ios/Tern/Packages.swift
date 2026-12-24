import SwiftUI

// Packages on their way, as the server reads them from the shipping emails you get. It asks no carrier,
// so a package is only as current as its latest email, and the carrier's page is a tap away.

/// Something on its way, or just delivered.
nonisolated struct Package: Codable, Identifiable, Hashable, Followed {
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
    /// What each email about it said, oldest first. Nil from a server or a saved list from before it.
    var updates: [Update]?

    /// One step on its way, as an email told it.
    struct Update: Codable, Hashable {
        /// ordered, shipped, due (another day), out, delayed, delivered or desk (the building's front desk has it).
        let what: String
        let at: Double
        /// The day it was expected from then on.
        var due: String?
        /// The email itself, unless it's in the trash.
        var thread: ThreadSummary?
    }

    /// A line on its packing slip.
    struct Step: Hashable {
        enum Mark { case past, latest, ahead }

        let title: String
        var time: String?
        let mark: Mark
        var thread: ThreadSummary?
    }
}

nonisolated extension Package {
    var trackingPage: URL? { url.flatMap(URL.init(string:)) }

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

    var emails: [ThreadSummary] { [thread] + (updates ?? []).compactMap(\.thread) }

    mutating func take(_ thread: ThreadSummary) {
        if self.thread.id == thread.id { self.thread = thread }
        for i in (updates ?? []).indices where updates?[i].thread?.id == thread.id { updates?[i].thread = thread }
    }

    /// Every step so far, then the day it's due.
    func steps(now: Date = .now) -> [Step] {
        let told = updates ?? []
        var steps = told.enumerated().map { i, update in
            Step(title: title(of: update, after: told[..<i], now: now), time: Self.time(update.at.serverDate, now: now), mark: i == told.count - 1 ? .latest : .past, thread: update.thread)
        }
        if steps.isEmpty { steps = [Step(title: progress, time: Self.time(thread.lastMessageAt.serverDate, now: now), mark: .latest, thread: thread)] }
        if status != .delivered { steps.append(Step(title: dueLine(now: now), mark: .ahead)) }
        return steps
    }

    private func title(of update: Update, after earlier: ArraySlice<Update>, now: Date) -> String {
        switch update.what {
        case "ordered": "Ordered"
        case "out": "Out for delivery"
        case "delayed": "Delayed"
        case "delivered": "Delivered"
        case "desk": place.flatMap { $0.isEmpty ? nil : "At the front desk, \($0)" } ?? "At the front desk"
        // The day it is now stands at the end, so this says only that it changed.
        case "due": earlier.contains { $0.due != nil } ? "New delivery day" : "Delivery day set"
        default: "Shipped"
        }
    }

    private func dueLine(now: Date) -> String {
        guard let due, let name = day(now: now) else { return "No delivery day yet" }
        if name.hasPrefix("Was due") { return name }
        if Self.daysAway(due, now: now) == 0, let last = hours?.split(separator: "–").last { return "Due by \(last.trimmingCharacters(in: .whitespaces))" }
        return "Due \(["Today", "Tomorrow"].contains(name) ? name.lowercased() : name)"
    }

    /// "Today 10:32 AM", "Mon 4:02 PM", or the date once that's a week ago.
    static func time(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let clock = date.formatted(date: .omitted, time: .shortened)
        switch ago {
        case ...0: return "Today \(clock)"
        case 1: return "Yesterday \(clock)"
        case 2 ... 6: return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(clock)"
        default: return "\(date.formatted(.dateTime.month(.abbreviated).day())), \(clock)"
        }
    }

    static func date(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func daysAway(_ day: String, now: Date) -> Int? {
        date(day).flatMap { Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: now), to: $0).day }
    }

    /// Today, Tomorrow, a weekday within the week, else the date.
    static func name(_ day: String, now: Date) -> String? {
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

    /// Whether a list holds your orders, which is where Packages goes beside.
    func isOrders(name: String, labels: [String]) -> Bool {
        labels.contains { categories[$0] == .receipts } || ["orders", "receipts"].contains(name.lowercased())
    }
}

struct CopyTrackingButton: View {
    let package: Package

    var body: some View {
        if let number = package.tracking {
            Button("Copy Tracking Number", systemImage: "doc.on.doc") { copyText(number) }
        }
    }
}

func copyText(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}

#if os(iOS)
/// Your packages on the phone, one box at a time. Swipe for the next, and tap a line on the slip for its email.
struct PackagesView: View {
    @Environment(AppModel.self) private var model
    let openEmail: (ThreadSummary) -> Void
    @State private var shown: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                OfflineNote()
                ParcelsPage(shown: $shown, openEmail: openEmail)
            }
            .padding(.bottom, 24)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .background(alignment: .top) { PageSky() }
        .overlay {
            // The empty page under it can still be pulled down.
            if model.packages.isEmpty { ParcelsPage.none.allowsHitTesting(false) }
        }
        .task { await model.refreshAll(quietly: true) }
        .task {
            guard debugStartScreen() == "delivered" else { return }
            while model.packages.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            shown = model.packages.last?.id
        }
    }
}
#endif
