import SwiftUI

/// Talks to the "Server Monitoring" service AXIS Camera Station Pro ships pre-installed
/// (separate from the main video-operation web client, on its own port). Auth is a plain
/// username/password POST returning a short-lived JWT, then a GraphQL API under the same
/// origin. Both the login and the GraphQL endpoint use ACS's default self-signed cert.
struct AxisCameraStationIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        guard let username = service.username, !username.isEmpty,
              let password = service.password, !password.isEmpty else {
            return [ServiceMetric(label: "Credentials required", value: "Swipe → Edit", icon: "key.fill", color: .orange)]
        }
        let base = baseURL(service)

        guard let loginURL = URL(string: "\(base)/auth/login") else { throw IntegrationError.badURL }
        var loginReq = URLRequest(url: loginURL)
        loginReq.httpMethod = "POST"
        loginReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        loginReq.timeoutInterval = 8
        loginReq.httpBody = try? JSONSerialization.data(withJSONObject: ["username": username, "password": password])
        let (loginData, loginResp) = try await IntegrationHTTP.session.data(for: loginReq)
        if let http = loginResp as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            throw IntegrationError.authFailed
        }
        guard let loginJSON = try? JSONSerialization.jsonObject(with: loginData) as? [String: Any],
              let token = loginJSON["token"] as? String
        else { throw IntegrationError.authFailed }

        let headers = ["Authorization": "Bearer \(token)"]

        // The local system's ID isn't fixed, so it's resolved before the real query.
        let localSystem = try await graphQL(base: base, headers: headers, query: "query { localSystem { systemUniqueId } }")
        guard let systemId = (localSystem["localSystem"] as? [String: Any])?["systemUniqueId"] as? String else {
            throw IntegrationError.unexpectedFormat
        }

        let detailsQuery = """
        query Details($id: String!) {
          system(systemUniqueId: $id) {
            cpu memory acsCpu acsMemory version started alive
            devices { name status }
            alerts { severity type }
          }
          storages(systemUniqueId: $id) {
            __typename
            ... on DriveStorage { allocatedCapacity totalCapacity diskStatus }
            ... on RecorderStorage { allocatedCapacity totalCapacity diskStatus }
          }
        }
        """
        let details = try await graphQL(base: base, headers: headers, query: detailsQuery, variables: ["id": systemId])
        guard let system = details["system"] as? [String: Any] else { throw IntegrationError.unexpectedFormat }

        var metrics: [ServiceMetric] = []

        let alive = system["alive"] as? Bool ?? false
        metrics.append(ServiceMetric(
            label: "ACS Service",
            value: alive ? "Running" : "Down",
            icon: alive ? "checkmark.circle.fill" : "xmark.circle.fill",
            color: alive ? .green : .red,
            isAlert: !alive
        ))

        if let cpu = system["cpu"] as? Double {
            metrics.append(ServiceMetric(label: "Server CPU", value: String(format: "%.1f%%", cpu), icon: "cpu", color: gaugeColor(cpu, warn: 70, crit: 90)))
        }
        if let mem = system["memory"] as? Double {
            metrics.append(ServiceMetric(label: "Server RAM", value: String(format: "%.1f%%", mem), icon: "memorychip", color: gaugeColor(mem, warn: 75, crit: 90)))
        }
        if let acsCpu = system["acsCpu"] as? Double {
            metrics.append(ServiceMetric(label: "ACS Process CPU", value: String(format: "%.1f%%", acsCpu), icon: "cpu", color: .secondary))
        }
        if let acsMem = system["acsMemory"] as? Double {
            metrics.append(ServiceMetric(label: "ACS Process RAM", value: String(format: "%.1f%%", acsMem), icon: "memorychip", color: .secondary))
        }

        if let devices = system["devices"] as? [[String: Any]], !devices.isEmpty {
            let total = devices.count
            let ok = devices.filter { ($0["status"] as? String) == "OK" }.count
            metrics.append(ServiceMetric(label: "Cameras", value: "\(ok)/\(total)", icon: "video.fill", color: ok == total ? .green : .orange, isAlert: ok < total))
        }

        if let storages = details["storages"] as? [[String: Any]], let drive = storages.first,
           let allocated = drive["allocatedCapacity"] as? Double, let total = drive["totalCapacity"] as? Double, total > 0 {
            let pct = allocated / total * 100
            metrics.append(ServiceMetric(label: "Storage", value: "\(formatBytes(allocated)) / \(formatBytes(total))", icon: "internaldrive", color: gaugeColor(pct, warn: 80, crit: 95)))
            if let diskStatus = drive["diskStatus"] as? String, diskStatus != "OK" {
                metrics.append(ServiceMetric(label: "Disk status", value: diskStatus, icon: "exclamationmark.triangle.fill", color: .red, isAlert: true))
            }
        }

        if let version = system["version"] as? String {
            metrics.append(ServiceMetric(label: "Version", value: version, icon: "info.circle", color: .secondary))
        }

        if let startedStr = system["started"] as? String, let started = Self.dateFormatter.date(from: startedStr) {
            let seconds = max(0, Int(Date().timeIntervalSince(started)))
            metrics.append(ServiceMetric(label: "Uptime", value: formatUptime(seconds), icon: "clock.fill", color: .secondary))
        }

        if let alerts = system["alerts"] as? [[String: Any]], !alerts.isEmpty {
            metrics.append(ServiceMetric(label: "Alerts", value: "\(alerts.count)", icon: "exclamationmark.triangle.fill", color: .orange, isAlert: true))
        }

        return metrics
    }

    private static let dateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private func graphQL(base: String, headers: [String: String], query: String, variables: [String: Any] = [:]) async throws -> [String: Any] {
        guard let url = URL(string: "\(base)/api/graphql") else { throw IntegrationError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 8
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        var body: [String: Any] = ["query": query]
        if !variables.isEmpty { body["variables"] = variables }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await IntegrationHTTP.session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            throw IntegrationError.authFailed
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IntegrationError.unexpectedFormat
        }
        if let errors = json["errors"] as? [[String: Any]], !errors.isEmpty {
            throw IntegrationError.unexpectedFormat
        }
        guard let result = json["data"] as? [String: Any] else { throw IntegrationError.unexpectedFormat }
        return result
    }

    private func gaugeColor(_ val: Double, warn: Double, crit: Double) -> Color {
        if val >= crit { return .red }
        if val >= warn { return .orange }
        return .green
    }

    private func formatBytes(_ bytes: Double) -> String {
        let gb = bytes / 1_073_741_824
        if gb >= 1 { return String(format: "%.0f GB", gb) }
        return String(format: "%.0f MB", bytes / 1_048_576)
    }

    private func formatUptime(_ seconds: Int) -> String {
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let mins = (seconds % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }
}
