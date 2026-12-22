import Foundation
import Network
import Observation
import SwiftUI

/// Whether Tern's server can be reached. The requests themselves decide, since a phone can show full
/// bars and still get nothing through. The system's own view of the network only says when to look again.
@Observable
final class Connection {
    static let shared = Connection()

    private(set) var offline = false { didSet { if offline != oldValue { settle() } } }
    /// The same a moment later, for what's on screen, so one dropped request doesn't flash it.
    private(set) var showsOffline = false
    @ObservationIgnored private var settling: Task<Void, Never>?
    /// Low Data Mode, where nothing is fetched ahead of time.
    @ObservationIgnored private(set) var sparing = false
    /// Mobile data or a hotspot, where only a little is.
    @ObservationIgnored private(set) var metered = false
    /// The network is up again, so it's worth asking the server something.
    @ObservationIgnored var networkIsBack: () -> Void = {}
    /// The server has answered, after not answering.
    @ObservationIgnored var serverIsBack: () -> Void = {}

    private init() {
        Task {
            for await path in NWPathMonitor() {
                sparing = path.isConstrained
                metered = path.isExpensive
                if path.status == .unsatisfied { offline = true } else if offline { networkIsBack() }
            }
        }
    }

    private func settle() {
        settling?.cancel()
        settling = Task {
            if offline { try? await Task.sleep(for: .seconds(1.5)) }
            guard !Task.isCancelled else { return }
            withAnimation(Motion.move) { showsOffline = offline }
        }
    }

    /// Every request says how it went.
    func note(answered: Bool) {
        guard offline == answered else { return }
        offline = !answered
        if answered { serverIsBack() }
    }
}

nonisolated extension URLError {
    /// Nobody answered, as opposed to the server answering no. The certificate errors are what the
    /// sign-in page of a hotel's or an airport's Wi-Fi looks like.
    var meansOffline: Bool {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .dataNotAllowed, .internationalRoamingOff, .callIsActive, .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            true
        default: false
        }
    }
}
