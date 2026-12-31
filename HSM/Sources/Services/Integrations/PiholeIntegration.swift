import SwiftUI

/// Pi-hole 6 has a new API with a login. Version 5 has `api.php` and a token.
struct PiholeIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        let base = baseURL(service)
        let summary: PiholeSummary
        do {
            summary = try await version6(service, base: base)
        } catch is OtherVersion {
            summary = try await version5(service, base: base)
        }

        var metrics: [ServiceMetric] = []
        if let blocked = summary.blocked {
            metrics.append(ServiceMetric(label: "Blocked today", value: "\(blocked)", icon: "shield.fill", color: .green))
        }
        if let percent = summary.percent {
            metrics.append(ServiceMetric(label: "Block rate", value: String(format: "%.1f%%", percent), icon: "percent", color: .primary))
        }
        if let queries = summary.queries {
            metrics.append(ServiceMetric(label: "Queries today", value: "\(queries)", icon: "arrow.left.arrow.right", color: .secondary))
        }
        if let updated = summary.gravityUpdated {
            let days = max(0, Int(Date().timeIntervalSince(updated) / 86400))
            metrics.append(ServiceMetric(label: "Gravity updated", value: days == 0 ? "Today" : "\(days)d ago",
                                         icon: "list.bullet.clipboard", color: days > 7 ? .orange : .secondary))
        }
        if let domains = summary.domains {
            let formatted = domains > 1000 ? String(format: "%.0fk", Double(domains) / 1000) : "\(domains)"
            metrics.append(ServiceMetric(label: "Blocklist", value: formatted, icon: "list.bullet.clipboard", color: .secondary))
        }
        if let clients = summary.clients {
            metrics.append(ServiceMetric(label: "Clients", value: "\(clients)", icon: "iphone.and.arrow.forward", color: .secondary))
        }
        switch summary.blocking {
        case .on:
            metrics.append(ServiceMetric(label: "Status", value: "Enabled", icon: "checkmark.shield.fill", color: .green))
        case .paused(let minutes):
            metrics.append(ServiceMetric(label: "Status", value: "Disabled for \(minutes) min", icon: "xmark.shield.fill", color: .orange))
        case .off:
            metrics.append(ServiceMetric(label: "Status", value: "Disabled", icon: "xmark.shield.fill", color: .red, isAlert: true))
        case nil:
            break
        }
        return metrics
    }

    // MARK: - Version 5

    private func version5(_ service: Service, base: String) async throws -> PiholeSummary {
        let token = service.apiKey.flatMap { $0.isEmpty ? nil : "&auth=" + FormBody.escape($0) } ?? ""
        guard let url = URL(string: "\(base)/admin/api.php?summaryRaw\(token)") else { throw IntegrationError.badURL }
        let answer = try await fetchJSON(url: url)
        if let summary = PiholeSummary(version5: answer) { return summary }
        // An empty list: the token is missing or wrong.
        throw answer is [Any] ? IntegrationError.authFailed : IntegrationError.unexpectedFormat
    }

    // MARK: - Version 6

    private struct OtherVersion: Error {}

    /// The id of the session, or nil when this Pi-hole has no password. A session lasts 30 minutes after
    /// its last use, and only 16 can be open.
    private static let sessions = SessionStore<String?>()

    private func version6(_ service: Service, base: String) async throws -> PiholeSummary {
        try await Self.sessions.run(service) {
            try await signIn(base: base, password: service.apiKey ?? "")
        } work: { sid in
            guard let summaryURL = URL(string: "\(base)/api/stats/summary"),
                  let blockingURL = URL(string: "\(base)/api/dns/blocking") else { throw IntegrationError.badURL }
            let headers = sid.map { ["X-FTL-SID": $0] } ?? [:]
            async let blocking = fetchJSON(url: blockingURL, headers: headers, storesCookies: false)
            async let summaryResult = fetchJSON(url: summaryURL, headers: headers, storesCookies: false)
            // Both answers first: throwing earlier cancels the other request.
            let status = try? await blocking as? [String: Any]
            let answer = try await summaryResult
            if IntegrationHTTP.testSession != nil, let sid { await signOut(base: base, sid: sid) }
            guard let summary = PiholeSummary(version6: answer, blocking: status) else { throw IntegrationError.unexpectedFormat }
            return summary
        }
    }

    private func signIn(base: String, password: String) async throws -> String? {
        // Asked without the password first: version 5 does not know this, and it may not be needed.
        switch try await auth(base: base, method: "GET") {
        case .accepted(let sid): return sid
        case .otherVersion:      throw OtherVersion()
        default:                 break
        }
        guard !password.isEmpty else {
            throw IntegrationError.signInNeeded("This Pi-hole needs its password. Enter it in Edit.")
        }
        switch try await auth(base: base, method: "POST", body: ["password": password]) {
        case .accepted(let sid):
            return sid
        case .refused:
            throw IntegrationError.authFailed
        case .secondStepNeeded:
            throw IntegrationError.signInNeeded("This Pi-hole has two-factor login. Use an app password: Settings → Web interface / API, in expert mode.")
        case .tooMany:
            // Not .transient: that would log in again with the next check.
            throw IntegrationError.signInNeeded("Pi-hole has too many logins or open sessions. The app waits 15 minutes before it tries again.")
        case .otherVersion:
            throw IntegrationError.unexpectedFormat
        }
    }

    private func auth(base: String, method: String, body: [String: String]? = nil) async throws -> PiholeLogin {
        guard let url = URL(string: "\(base)/api/auth") else { throw IntegrationError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 8
        request.httpShouldHandleCookies = false
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await IntegrationHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw IntegrationError.unexpectedFormat }
        if Redirect.happened(from: url, response: http) { throw IntegrationError.redirected }
        if http.statusCode >= 500 { throw IntegrationError.serviceError(statusCode: http.statusCode) }
        return PiholeLogin(statusCode: http.statusCode, body: data)
    }

    /// "Test Connection" keeps no session, so it must not leave one open.
    private func signOut(base: String, sid: String) async {
        guard let url = URL(string: "\(base)/api/auth") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 8
        request.httpShouldHandleCookies = false
        request.setValue(sid, forHTTPHeaderField: "X-FTL-SID")
        _ = try? await IntegrationHTTP.session.data(for: request)
    }
}
