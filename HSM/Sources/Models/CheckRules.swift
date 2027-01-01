import Foundation

// Rules about check results without any UI or Apple-only framework, so that `swift test` can
// check them on any computer (see Package.swift).

/// Judges the result of a check.
enum CheckRule {
    /// A refused login still shows that the service answers.
    /// How to show a response time. One slow answer is normal, so this leaves room.
    enum Speed { case normal, slow, verySlow }
    static func speed(latencyMs: Double, slowAbove limit: Double?) -> Speed {
        let slow = limit ?? 500
        return latencyMs <= slow ? .normal : latencyMs <= max(slow, 1500) ? .slow : .verySlow
    }

    static func status(httpStatusCode: Int?, latencyMs: Double, slowAbove limit: Double?) -> ServiceStatus {
        if let code = httpStatusCode, !(200..<400).contains(code), code != 401, code != 403 { return .degraded }
        if let limit, latencyMs > limit { return .degraded }
        return .online
    }

    /// True when the server does not know HEAD: Home Assistant answers 405, Proxmox 501.
    static func needsGet(afterHead httpStatusCode: Int?) -> Bool {
        httpStatusCode == 405 || httpStatusCode == 501
    }

    enum Failure: Equatable {
        case saysNothing
        /// Down only after some more failures in a row. Carries the number so far.
        case notYet(Int)
        case down(Int)
    }

    /// `counts`: false when the network is the likely cause. `allowed` is the setting "Retries Before Offline".
    static func failure(isInterruption: Bool, counts: Bool, earlier: Int, allowed: Int) -> Failure {
        if isInterruption || !counts { return .saysNothing }
        return earlier + 1 < allowed ? .notYet(earlier + 1) : .down(earlier + 1)
    }
}

/// A change of status that belongs in the Log. nil when nothing changed, or when one of the two
/// is not a measured status.
struct StatusChange: Equatable {
    enum Message { case offline, recovery }

    let old: ServiceStatus
    let new: ServiceStatus

    init?(from old: ServiceStatus, to new: ServiceStatus) {
        guard old != new, old.isMeasured, new.isMeasured else { return nil }
        self.old = old
        self.new = new
    }

    /// The message this change is worth, or nil. "Degraded" alone is not worth one.
    var message: Message? {
        if new == .offline { return .offline }
        return old == .offline ? .recovery : nil
    }
}

/// Remembers the last measured status of each service, so that two checks of the same service
/// that overlap report a change once.
struct StatusChangeTracker {
    private var last: [UUID: ServiceStatus] = [:]

    /// `known` is the status from before the check. It only counts for the first check since the start.
    mutating func measured(_ new: ServiceStatus, for id: UUID, known: ServiceStatus) -> StatusChange? {
        let old = last[id] ?? known
        if new.isMeasured { last[id] = new }
        return StatusChange(from: old, to: new)
    }

    mutating func forget(_ id: UUID) { last.removeValue(forKey: id) }
}

/// Services lock an account or ban an address after a few wrong logins, so a refused login is not
/// sent again with every check. In memory only: the login is kept to notice a change, never stored.
struct LoginPause<Reason> {
    struct Login: Equatable {
        let key, username, password: String?

        init(_ service: Service) {
            key = service.apiKey
            username = service.username
            password = service.password
        }
    }

    static var length: TimeInterval { 15 * 60 }

    private var refused: [UUID: (login: Login, reason: Reason, until: Date)] = [:]

    /// Why this login must not be sent now, or nil. A changed login may always be tried.
    func reason(for service: Service, now: Date = Date()) -> Reason? {
        guard let last = refused[service.id], last.login == Login(service), now < last.until else { return nil }
        return last.reason
    }

    mutating func note(_ reason: Reason, for service: Service, now: Date = Date()) {
        refused[service.id] = (Login(service), reason, now.addingTimeInterval(Self.length))
    }

    mutating func forget(_ id: UUID) { refused.removeValue(forKey: id) }
}

/// What the top card says about all services together.
struct HealthSummary: Equatable {
    let overall: ServiceStatus
    private let counts: [ServiceStatus: Int]

    /// Paused services say nothing about the others. Never says "Online" while something is still
    /// unknown: before the first check since the start is done, or while a service has not given
    /// an answer yet.
    init(_ statuses: [ServiceStatus], isChecking: Bool) {
        counts = Dictionary(grouping: statuses, by: { $0 }).mapValues(\.count)
        if statuses.isEmpty { overall = .unknown }
        else if statuses.allSatisfy({ $0 == .paused }) { overall = .paused }
        else if isChecking { overall = .checking }
        else if statuses.contains(.offline) { overall = .offline }
        else if statuses.contains(.degraded) { overall = .degraded }
        else { overall = statuses.contains(where: { $0 != .online && $0 != .paused }) ? .unknown : .online }
    }

    private var total: Int { counts.values.reduce(0, +) }

    /// One service that is down is not everything being down.
    var title: String {
        guard overall == .offline || overall == .degraded, total > 1 else { return overall.label }
        let what = overall.label.lowercased()
        return count(overall) == total ? "All \(total) \(what)" : "\(count(overall)) of \(total) \(what)"
    }

    /// Colour and icon for the card: red only when nothing is left that works.
    var tone: ServiceStatus {
        overall == .offline && count(.online) + count(.degraded) > 0 ? .degraded : overall
    }

    /// One sentence for Siri and Shortcuts.
    var sentence: String {
        let rest = shown.filter { $0 != .online }.map { "\(count($0)) \($0.label.lowercased())" }
        return "\(count(.online)) of \(total) services online" + (rest.isEmpty ? "." : ", " + rest.joined(separator: ", ") + ".")
    }

    func count(_ status: ServiceStatus) -> Int { counts[status] ?? 0 }

    /// The statuses to list with their number. "Online" is always there.
    var shown: [ServiceStatus] {
        [.online, .degraded, .offline, .paused, .unknown].filter { $0 == .online || count($0) > 0 }
    }
}

/// Order, hidden values and alerts are all kept by the name of a value, so a name may occur once
/// per service. Servers do send the same one twice: a machine with two NVMe drives has two sensors
/// called "Composite". The first keeps its name, the next become "Composite 2", "Composite 3".
func uniqueNames(_ names: [String]) -> [String] {
    var used = Set<String>()
    let given = Set(names)
    return names.map { name in
        if used.insert(name).inserted { return name }
        var number = 2
        while given.contains("\(name) \(number)") || used.contains("\(name) \(number)") { number += 1 }
        used.insert("\(name) \(number)")
        return "\(name) \(number)"
    }
}
