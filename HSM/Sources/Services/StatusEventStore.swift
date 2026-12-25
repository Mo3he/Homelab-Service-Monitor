import Foundation
import Combine
import Network

/// Single source of truth for the in-app status event log. Decoupled from HomeViewModel
/// so that BackgroundRefreshCoordinator can record transitions when the app is woken
/// in the background — without those, push notifications would fire but the in-app
/// "Status Log" tab would stay empty.
@MainActor
final class StatusEventStore: ObservableObject {
    static let shared = StatusEventStore()

    @Published private(set) var events: [StatusEvent] = []

    private let storageKey = "hsm.statusEvents"
    private let maxEvents = 200

    private init() { load() }

    private var tracker = StatusChangeTracker()

    /// Call after every check. `service` carries the new status, `old` is the one from before the
    /// check. Writes a change to the Log and returns it, or nil when nothing changed.
    @discardableResult
    func record(_ service: Service, previousStatus old: ServiceStatus,
                latencyMs: Double? = nil, httpStatusCode: Int? = nil,
                errorDetail: String? = nil) -> StatusChange? {
        guard let change = tracker.measured(service.status, for: service.id, known: old) else { return nil }
        let event = StatusEvent(
            serviceID: service.id,
            serviceName: service.name,
            oldStatus: change.old,
            newStatus: change.new,
            latencyMs: latencyMs,
            httpStatusCode: httpStatusCode,
            errorDetail: errorDetail
        )
        events.insert(event, at: 0)
        if events.count > maxEvents { events = Array(events.prefix(maxEvents)) }
        save()
        return change
    }

    func clear() {
        events.removeAll()
        save()
    }

    /// DEMO: append a fully-formed event (used by `DemoMode` only).
    func appendDemo(_ event: StatusEvent) {
        events.append(event)
        events.sort { $0.timestamp > $1.timestamp }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(events) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    private func load() {
        // Migrate from UserDefaults if the file doesn't exist yet.
        if !FileManager.default.fileExists(atPath: Self.fileURL.path),
           let legacy = UserDefaults.standard.data(forKey: storageKey) {
            try? legacy.write(to: Self.fileURL, options: .atomic)
            UserDefaults.standard.removeObject(forKey: storageKey)
        }
        guard let data = try? Data(contentsOf: Self.fileURL),
              let decoded = try? JSONDecoder().decode([StatusEvent].self, from: data)
        else { return }
        events = decoded
    }

    private static let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("statusEvents.json")
    }()
}

/// What the user can change when a check fails for a reason other than an outage, or nil.
func offlineHint(for error: Error, service: Service) -> String? {
    guard let code = (error as? URLError)?.code else { return nil }
    switch code {
    case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .secureConnectionFailed:
        // With a second address the error comes from that one.
        let target = service.atSecondAddress ?? service
        // A failed handshake can have other causes. Only with the switch on is this the likely one.
        if code == .secureConnectionFailed, !target.allowSelfSignedCert { return nil }
        if !HostKind.acceptsOwnCertificate(target.host) {
            return "Certificate not trusted. iOS does not accept a self-signed one for a full name. Use the IP address, or a trusted certificate."
        }
        return target.allowSelfSignedCert ? nil
            : "Certificate not trusted. Enable \"Allow Self-Signed Certificate\" in Edit."
    case .appTransportSecurityRequiresSecureConnection:
        return "The system blocks plain HTTP to this address. Use HTTPS or the local IP address in Edit."
    default:
        return nil
    }
}

/// Returns a human-readable failure reason suitable for display in the Status Log.
func statusEventErrorDetail(_ error: Error) -> String {
    if let ie = error as? IntegrationError {
        return ie.localizedDescription
    }
    // From TCP checks. The system text is "The operation couldn't be completed (NWError 61)".
    if let network = error as? NWError {
        switch network {
        case .dns:                 return "Host not found"
        case .posix(.ETIMEDOUT):   return "Request timed out"
        case .posix(.ECONNREFUSED), .posix(.EHOSTUNREACH), .posix(.EHOSTDOWN):
                                   return "Cannot connect to host"
        default:                   break
        }
    }
    if let ue = error as? URLError {
        switch ue.code {
        case .timedOut:                        return "Request timed out"
        case .cannotConnectToHost:             return "Cannot connect to host"
        case .cannotFindHost:                  return "Host not found"
        case .networkConnectionLost:           return "Network connection lost"
        case .notConnectedToInternet:          return "No internet connection"
        case .appTransportSecurityRequiresSecureConnection:
                                               return "Plain HTTP blocked by the system for this address"
        case .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot: return "Certificate not trusted"
        case .secureConnectionFailed:          return "Secure connection failed"
        case .badServerResponse:               return "Bad server response"
        default:                               return ue.localizedDescription
        }
    }
    return error.localizedDescription
}
