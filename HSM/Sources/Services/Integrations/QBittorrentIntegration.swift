import SwiftUI

struct QBittorrentIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        let base = baseURL(service)

        let (t, torrents, mainData) = try await answers(service, base: base)

        // If both fail without a login, auth is probably required but not configured.
        if t == nil, torrents == nil, service.username?.isEmpty != false {
            return [ServiceMetric(
                label: "Auth may be required",
                value: "Swipe → Edit to add credentials",
                icon: "key.fill",
                color: .orange
            )]
        }

        var metrics: [ServiceMetric] = []

        if let t {
            let dlSpeed = (t["dl_info_speed"] as? Int) ?? 0
            let ulSpeed = (t["up_info_speed"] as? Int) ?? 0
            metrics.append(ServiceMetric(
                label: "Download",
                value: formatSpeed(dlSpeed),
                icon: "arrow.down.circle.fill",
                color: dlSpeed > 0 ? .green : .secondary
            ))
            metrics.append(ServiceMetric(
                label: "Upload",
                value: formatSpeed(ulSpeed),
                icon: "arrow.up.circle.fill",
                color: ulSpeed > 0 ? .blue : .secondary
            ))
        }

        if let torrents {
            let counts = TorrentCounts(states: torrents.map { $0["state"] as? String })
            metrics.append(ServiceMetric(
                label: "Torrents",
                value: "\(counts.total) total · \(counts.downloading) DL · \(counts.seeding) seed",
                icon: "arrow.down.circle",
                color: .primary
            ))
            metrics.append(ServiceMetric(
                label: "Torrent errors",
                value: "\(counts.errors)",
                icon: "exclamationmark.triangle.fill",
                color: counts.errors > 0 ? .orange : .secondary,
                isAlert: counts.errors > 0
            ))
        }

        if let md = mainData,
           let serverState = md["server_state"] as? [String: Any],
           let freeSpace = serverState["free_space_on_disk"] as? Int {
            let gb = Double(freeSpace) / 1_073_741_824
            metrics.append(ServiceMetric(label: "Free space", value: String(format: "%.0f GB", gb), icon: "internaldrive", color: gb < 10 ? .orange : .primary, isAlert: gb < 10))
        }

        return metrics
    }

    private typealias Answers = (transfer: [String: Any]?, torrents: [[String: Any]]?, mainData: [String: Any]?)

    /// The cookie, or nil when this server needs no session, e.g. behind a trusted proxy.
    private static let sessions = SessionStore<String?>()

    /// Fails fast with a clear message if the credentials are wrong.
    /// Everything else (network, redirect, odd answer) propagates with its own message.
    private func answers(_ service: Service, base: String) async throws -> Answers {
        guard let username = service.username, !username.isEmpty else {
            return try await answers(base: base, cookie: nil, isSignedIn: false)
        }
        return try await Self.sessions.run(service) {
            switch try await login(base: base, username: username, password: service.password ?? "") {
            case .accepted(let cookie):
                return cookie
            case .refused:
                throw IntegrationError.authFailed
            case .unexpected(let statusCode):
                if (200..<300).contains(statusCode) { throw IntegrationError.unexpectedFormat }
                throw IntegrationError.serviceError(statusCode: statusCode)
            }
        } work: { cookie in
            try await answers(base: base, cookie: cookie, isSignedIn: true)
        }
    }

    private func answers(base: String, cookie: String?, isSignedIn: Bool) async throws -> Answers {
        let headers: [String: String] = cookie.map { ["Cookie": $0] } ?? [:]
        guard let transferURL = URL(string: "\(base)/api/v2/transfer/info"),
              let torrentsURL = URL(string: "\(base)/api/v2/torrents/info"),
              let mainDataURL = URL(string: "\(base)/api/v2/sync/maindata") else {
            throw IntegrationError.badURL
        }

        async let transferResult = fetchJSON(url: transferURL, headers: headers, storesCookies: cookie == nil)
        async let torrentsResult = fetchJSON(url: torrentsURL, headers: headers, storesCookies: cookie == nil)
        async let mainDataResult = fetchJSON(url: mainDataURL, headers: headers, storesCookies: cookie == nil)

        let torrents = try? await torrentsResult as? [[String: Any]]
        let mainData = try? await mainDataResult as? [String: Any]
        var transfer: [String: Any]?
        do {
            transfer = try await transferResult as? [String: Any]
        } catch IntegrationError.authFailed where isSignedIn {
            throw IntegrationError.authFailed   // the session has ended
        } catch {}
        return (transfer, torrents, mainData)
    }

    private func login(base: String, username: String, password: String) async throws -> QBittorrentLogin {
        guard let url = URL(string: "\(base)/api/v2/auth/login") else { throw IntegrationError.badURL }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpShouldHandleCookies = false
        request.httpBody = FormBody.encode([("username", username), ("password", password)])

        let (data, response) = try await IntegrationHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw IntegrationError.unexpectedFormat }
        if Redirect.happened(from: url, response: http) { throw IntegrationError.redirected }
        return QBittorrentLogin(statusCode: http.statusCode,
                                setCookie: http.value(forHTTPHeaderField: "Set-Cookie"),
                                body: String(decoding: data.prefix(200), as: UTF8.self))
    }

    private func formatSpeed(_ bps: Int) -> String {
        let kb = Double(bps) / 1024
        let mb = kb / 1024
        if mb >= 1  { return String(format: "%.1f MB/s", mb) }
        if kb >= 1  { return String(format: "%.0f KB/s", kb) }
        return "0 KB/s"
    }
}
