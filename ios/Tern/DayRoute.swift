import Foundation

/// The rest of your day in order, from now on: what's planned, the free time between, and the emails
/// that need a reply placed in that free time. Only the ordering, so it can be checked on its own
/// (.github/check-today.swift).
nonisolated struct DayRoute: Equatable {
    struct Event: Equatable {
        let id: String
        let start: Date
        let end: Date
    }

    enum Stop: Hashable, Identifiable {
        /// Time with nothing planned. Without an end, it's the rest of the day.
        case free(from: Date, until: Date?)
        /// `now` for the first one that's under way.
        case event(String, now: Bool)
        case mail(String)
        /// Emails there was no room to list.
        case more(Int)

        /// The same as time goes by, so what's on screen moves instead of being made again.
        var id: String {
            switch self {
            case .free(_, let until): "free \(until?.timeIntervalSince1970 ?? 0)"
            case .event(let id, _): "event \(id)"
            case .mail(let id): "mail \(id)"
            case .more: "more"
            }
        }
    }

    /// How long an email takes, roughly.
    private static let each: TimeInterval = 10 * 60
    /// The most between two events, and after the last one.
    private static let between = 4
    private static let after = 6

    let stops: [Stop]

    /// `mail` goes into the free time in the order it's given. One in `kept`, which you're answering, always shows.
    init(events: [Event], mail: [String], keeping kept: String? = nil, now: Date) {
        let events = events.filter { $0.end > now }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var stops: [Stop] = []
        var left = mail[...]
        /// When the last event so far is over.
        var free = now
        func fill(until: Date?) {
            let room = until.map { min(Self.between, Int($0.timeIntervalSince(free) / Self.each)) } ?? Self.after
            var taken = Array(left.prefix(max(0, room)))
            left = left.dropFirst(taken.count)
            if until == nil, let kept, left.contains(kept) {
                taken.append(kept)
                left.removeAll { $0 == kept }
            }
            // Free time with nothing in it only matters now.
            if free == now || !taken.isEmpty { stops.append(.free(from: free, until: until)) }
            stops += taken.map { .mail($0) }
        }
        for (i, event) in events.enumerated() {
            if event.start > free { fill(until: event.start) }
            stops.append(.event(event.id, now: i == 0 && event.start <= now))
            free = max(free, event.end)
        }
        fill(until: nil)
        if !left.isEmpty { stops.append(.more(left.count)) }
        self.stops = stops
    }

    /// "25 min", "2 hr" or "2 hr 30 min".
    static func length(from: Date, to: Date) -> String {
        let minutes = max(1, Int((to.timeIntervalSince(from) / 60).rounded(.up)))
        let (hours, rest) = minutes.quotientAndRemainder(dividingBy: 60)
        return [hours > 0 ? "\(hours) hr" : nil, rest > 0 ? "\(rest) min" : nil].compactMap(\.self).joined(separator: " ")
    }
}
