import SwiftUI

struct QBittorrentIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        let base = baseURL(service)

        // Attempt login if credentials are provided; fail fast with a clear message if they're wrong.
        // Everything else (network, redirect, odd answer) propagates with its own message.
        var cookie: String? = nil
        if let user = service.username, !user.isEmpty {
            switch try await login(base: base, username: user, password: service.password ?? "") {
            case .accepted(let session):
                cookie = session   // nil: this server needs no session, e.g. behind a trusted proxy
            case .refused:
                return [ServiceMetric(
                    label: "Auth failed",
                    value: "Check username & password",
                    icon: "lock.slash.fill",
                    color: .red,
                    isAlert: true
                )]
            case .unexpected(let statusCode):
                if (200..<300).contains(statusCode) { throw IntegrationError.unexpectedFormat }
                throw IntegrationError.serviceError(statusCode: statusCode)
            }
        }

        // Build headers as a `let` so the `async let` fetches don't capture a `var`
        // (which Swift 6 mode rejects as a data race).
        let headers: [String: String] = cookie.map { ["Cookie": $0] } ?? [:]

        guard let transferURL = URL(string: "\(base)/api/v2/transfer/info"),
              let torrentsURL = URL(string: "\(base)/api/v2/torrents/info"),
              let freeSpaceURL = URL(string: "\(base)/api/v2/sync/maindata") else {
            throw IntegrationError.badURL
        }

        async let transferResult  = fetchJSON(url: transferURL,  headers: headers)
        async let torrentsResult  = fetchJSON(url: torrentsURL,  headers: headers)
        async let mainDataResult  = fetchJSON(url: freeSpaceURL, headers: headers)

        let t        = try? await transferResult as? [String: Any]
        let torrents = try? await torrentsResult as? [[String: Any]]
        let mainData = try? await mainDataResult as? [String: Any]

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
            let downloading = torrents.filter { ($0["state"] as? String)?.contains("downloading") == true }.count
            let seeding     = torrents.filter { ($0["state"] as? String)?.contains("seeding") == true }.count
            metrics.append(ServiceMetric(
                label: "Torrents",
                value: "\(torrents.count) total · \(downloading) DL · \(seeding) seed",
                icon: "arrow.down.circle",
                color: .primary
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

    private func login(base: String, username: String, password: String) async throws -> QBittorrentLogin {
        guard let url = URL(string: "\(base)/api/v2/auth/login") else { throw IntegrationError.badURL }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpShouldHandleCookies = false
        request.httpBody = FormBody.encode([("username", username), ("password", password)])

        let (data, response) = try await IntegrationHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw IntegrationError.unexpectedFormat }
        if wasRedirectedElsewhere(from: url, to: http.url) { throw IntegrationError.redirected }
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
