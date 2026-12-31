import SwiftUI

struct ProxmoxIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        guard let username = service.username, !username.isEmpty,
              let password = service.password, !password.isEmpty else {
            return [ServiceMetric(label: "Credentials required", value: "Swipe → Edit", icon: "key.fill", color: .orange)]
        }
        let base = baseURL(service)
        let (cluster, failed) = try await Self.sessions.run(service) {
            try await signIn(base: base, username: username, password: password)
        } work: { session -> (ProxmoxCluster, Int?) in
            // Renewed in time, so that it does not end between two requests of one check.
            if Date().timeIntervalSince(session.start) > 100 * 60 { throw IntegrationError.authFailed }
            let cookie = session.cookie
            guard let resources = try await rows("cluster/resources", base: base, cookie: cookie) else {
                throw IntegrationError.unexpectedFormat
            }
            let cluster = ProxmoxCluster(resources: resources)
            return (cluster, await failedBackups(on: cluster.onlineNodes, base: base, cookie: cookie))
        }

        let nodeCount = cluster.onlineNodes.count + cluster.offlineNodes.count
        let offline = cluster.offlineNodes.count
        var metrics = [
            ServiceMetric(label: "Nodes", value: "\(cluster.onlineNodes.count)/\(nodeCount)", icon: "server.rack",
                          color: offline == 0 ? .green : .orange)
        ]
        if nodeCount > 1 {
            metrics.append(ServiceMetric(label: "Nodes offline", value: UnifiDevices.text(cluster.offlineNodes),
                                         icon: offline == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                         color: offline == 0 ? .green : .orange, isAlert: offline > 0, names: cluster.offlineNodes))
        }
        if cluster.guests > 0 {
            // Not a warning: some are off on purpose.
            metrics.append(ServiceMetric(label: "VMs running", value: "\(cluster.runningGuests)/\(cluster.guests)", icon: "cpu.fill"))
        }

        /// The number comes first: alert rules read it.
        func text(_ peak: ProxmoxCluster.Peak, named: Bool) -> String { "\(peak.percent)%" + (named ? " \(peak.name)" : "") }
        if let cpu = cluster.cpu {
            metrics.append(ServiceMetric(label: "CPU", value: text(cpu, named: nodeCount > 1), icon: "cpu",
                                         color: cpu.percent > 80 ? .red : .primary, isAlert: cpu.percent > 80))
        }
        if let memory = cluster.memory {
            metrics.append(ServiceMetric(label: "RAM", value: text(memory, named: nodeCount > 1), icon: "memorychip",
                                         color: memory.percent > 85 ? .orange : .primary, isAlert: memory.percent > 85))
        }
        if let storage = cluster.storage {
            metrics.append(ServiceMetric(label: "Fullest storage", value: text(storage, named: true), icon: "internaldrive",
                                         color: storage.percent > 85 ? .orange : .primary, isAlert: storage.percent > 85))
        }
        if let failed {
            metrics.append(ServiceMetric(label: "Failed backups (24 h)", value: "\(failed)", icon: "externaldrive.badge.timemachine",
                                         color: failed > 0 ? .orange : .secondary, isAlert: failed > 0))
        }
        return metrics
    }

    /// nil when the tasks of a node cannot be read: 0 would say that all is well.
    private func failedBackups(on nodes: [String], base: String, cookie: String) async -> Int? {
        let since = Int(Date().timeIntervalSince1970) - 24 * 3600
        var failed = 0
        for node in nodes {
            guard let tasks = try? await rows("nodes/\(node)/tasks?typefilter=vzdump&limit=500&since=\(since)",
                                              base: base, cookie: cookie) else { return nil }
            failed += ProxmoxCluster.failedBackups(tasks)
        }
        return failed
    }

    private func rows(_ path: String, base: String, cookie: String) async throws -> [[String: Any]]? {
        guard let url = URL(string: "\(base)/api2/json/\(path)") else { throw IntegrationError.badURL }
        let answer = try await fetchJSON(url: url, headers: ["Cookie": cookie], storesCookies: false)
        return (answer as? [String: Any])?["data"] as? [[String: Any]]
    }

    // MARK: - Session

    /// Proxmox ends it after two hours.
    private struct Session {
        let cookie: String
        let start = Date()
    }
    private static let sessions = SessionStore<Session>()

    private func signIn(base: String, username: String, password: String) async throws -> Session {
        guard let url = URL(string: "\(base)/api2/json/access/ticket") else { throw IntegrationError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 8
        request.httpShouldHandleCookies = false
        request.httpBody = FormBody.encode([("username", username), ("password", password)])

        let (body, response) = try await IntegrationHTTP.session.data(for: request)
        if Redirect.happened(from: url, response: response) { throw IntegrationError.redirected }
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 { throw IntegrationError.authFailed }
            if http.statusCode >= 500 { throw IntegrationError.serviceError(statusCode: http.statusCode) }
        }
        guard let data = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["data"] as? [String: Any],
              let ticket = data["ticket"] as? String else { throw IntegrationError.unexpectedFormat }
        if (data["NeedTFA"] as? NSNumber)?.boolValue == true {
            throw IntegrationError.signInNeeded("This account has two-factor login. Use a Proxmox account without it.")
        }
        return Session(cookie: "PVEAuthCookie=\(ticket)")
    }
}
