import SwiftUI

struct OpenWrtIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        let base = baseURL(service)
        let username = service.username ?? "root"
        let password = service.password ?? ""

        guard let ubusURL = URL(string: "\(base)/ubus") else { throw IntegrationError.badURL }

        let (info, board, dump) = try await Self.sessions.run(service) {
            try await signIn(url: ubusURL, username: username, password: password)
        } work: { session in
            async let infoResult  = ubusCall(url: ubusURL, session: session, object: "system", method: "info")
            async let boardResult = ubusCall(url: ubusURL, session: session, object: "system", method: "board")
            async let dumpResult  = ubusCall(url: ubusURL, session: session, object: "network.interface", method: "dump")
            let answers = try await [infoResult, boardResult, dumpResult]
            // All refused: the session has ended. One or two: this account may not see everything.
            if answers.allSatisfy({ if case .denied = $0 { true } else { false } }) { throw IntegrationError.authFailed }
            let data = answers.map { answer -> [String: Any]? in
                if case .data(let data) = answer { data } else { nil }
            }
            return (data[0], data[1], data[2])
        }

        var metrics: [ServiceMetric] = []

        if let info {
            if let uptime = info["uptime"] as? Int {
                metrics.append(ServiceMetric(label: "Uptime", value: formatUptime(uptime), icon: "clock.fill", color: .primary))
            }
            if let load = info["load"] as? [Int], let load1 = load.first {
                let avg = Double(load1) / 65536.0
                metrics.append(ServiceMetric(
                    label: "Load",
                    value: String(format: "%.2f", avg),
                    icon: "waveform.path.ecg",
                    color: avg > 2.0 ? .red : avg > 1.0 ? .orange : .green
                ))
            }
            if let mem = info["memory"] as? [String: Int],
               let total = mem["total"], let used = openWrtUsedMemory(mem) {
                let pct = Double(used) / Double(total) * 100
                metrics.append(ServiceMetric(
                    label: "Memory",
                    value: "\(formatBytes(used)) / \(formatBytes(total))",
                    icon: "memorychip",
                    color: pct > 90 ? .red : pct > 75 ? .orange : .green
                ))
            }
        }

        if let model = board?["model"] as? String {
            metrics.append(ServiceMetric(label: "Model", value: model, icon: "wifi.router.fill", color: .secondary))
        }

        if let ifaces = dump?["interface"] as? [[String: Any]] {
            if let wan = OpenWrtWAN(interfaces: ifaces) {
                let isDown = wan.state == .disconnected
                metrics.append(ServiceMetric(
                    label: "WAN",
                    value: isDown ? "Disconnected" : wan.state == .onlyIPv6 ? "IPv6 only" : "Connected",
                    icon: isDown ? "network.slash" : "network",
                    color: isDown ? .red : wan.state == .onlyIPv6 ? .orange : .green,
                    isAlert: isDown
                ))
                if let ip = wan.address {
                    metrics.append(ServiceMetric(label: "WAN IP", value: ip, icon: "globe", color: .secondary))
                }
            }
            let activeCount = ifaces.filter { ($0["up"] as? Bool) == true && ($0["interface"] as? String) != "loopback" && ($0["interface"] as? String) != "lo" }.count
            if activeCount > 0 {
                metrics.append(ServiceMetric(label: "Active interfaces", value: "\(activeCount)", icon: "network", color: .secondary))
            }
        }

        return metrics
    }

    /// The id of the session. Every call with it keeps it for another five minutes.
    private static let sessions = SessionStore<String>()

    private func signIn(url: URL, username: String, password: String) async throws -> String {
        switch try await ubusCall(url: url, session: "00000000000000000000000000000000", object: "session", method: "login",
                                  arguments: ["username": username, "password": password]) {
        case .data(let data):
            guard let session = data["ubus_rpc_session"] as? String else { throw IntegrationError.unexpectedFormat }
            return session
        case .denied:
            throw IntegrationError.authFailed
        case .unexpected:
            throw IntegrationError.unexpectedFormat
        }
    }

    private func ubusCall(url: URL, session: String, object: String, method: String,
                          arguments: [String: String] = [:]) async throws -> UbusAnswer {
        let body: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "call", "params": [session, object, method, arguments] as [Any]]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await IntegrationHTTP.session.data(for: request)
        return UbusAnswer(data)
    }

    private func formatUptime(_ seconds: Int) -> String {
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let mins = (seconds % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }

    private func formatBytes(_ bytes: Int) -> String {
        let mb = Double(bytes) / 1_048_576
        let gb = mb / 1024
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", mb)
    }
}
