import SwiftUI

/// TrueNAS 25.04 and newer have a JSON-RPC API over WebSocket. The REST API of older versions gives a
/// warning there, and is gone in 26.
struct TrueNASIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        guard let key = service.apiKey, !key.isEmpty else {
            return [ServiceMetric(label: "API key required", value: "Swipe → Edit", icon: "key.fill", color: .orange)]
        }
        let base = baseURL(service)
        let answers: Answers
        switch try await api(base) {
        case .rest:
            answers = await overREST(base: base, key: key, id: service.id)
        case .webSocket:
            answers = try await overWebSocket(base: base, key: key, id: service.id)
        case .needsHTTPS:
            throw IntegrationError.signInNeeded("TrueNAS 26 revokes an API key that arrives over HTTP, so the app did not send it. Choose HTTPS in Edit.")
        }

        var metrics: [ServiceMetric] = []
        if let version = answers.system?["version"] as? String {
            metrics.append(ServiceMetric(label: "Version", value: version, icon: "tag.fill", color: .secondary))
        }
        if let uptime = (answers.system?["uptime_seconds"] as? NSNumber)?.intValue {
            metrics.append(ServiceMetric(label: "Uptime", value: uptime < 86400 ? "\(uptime / 3600)h" : "\(uptime / 86400)d",
                                         icon: "clock.fill", color: .secondary))
        }
        if let pools = answers.pools.map(TrueNASPools.init) {
            metrics.append(ServiceMetric(label: "Pools healthy", value: "\(pools.healthy)/\(pools.total)", icon: "externaldrive.fill",
                                         color: pools.healthy == pools.total ? .green : .red, isAlert: pools.healthy < pools.total))
            if let fullest = pools.fullest {
                metrics.append(ServiceMetric(label: "Fullest pool", value: "\(fullest.percent)% \(fullest.name)", icon: "internaldrive",
                                             color: fullest.percent >= 90 ? .red : fullest.percent >= 80 ? .orange : .primary,
                                             isAlert: fullest.percent >= 90))
            }
        }
        if let alerts = answers.alerts.map(TrueNASAlerts.init) {
            metrics.append(ServiceMetric(label: "Critical alerts", value: "\(alerts.critical)", icon: "exclamationmark.triangle.fill",
                                         color: alerts.critical > 0 ? .red : .secondary, isAlert: alerts.critical > 0))
            let others = alerts.errors + alerts.warnings
            metrics.append(ServiceMetric(label: "Other alerts", value: "\(others)", icon: "bell.fill",
                                         color: others > 0 ? .orange : .secondary, isAlert: alerts.errors > 0))
        }
        if let update = answers.update {
            metrics.append(ServiceMetric(label: "Update available", value: update, icon: "arrow.down.circle.fill", color: .orange, isAlert: true))
        }
        return metrics
    }

    private struct Answers {
        var system: [String: Any]?
        var pools: [[String: Any]]?
        var alerts: [[String: Any]]?
        var update: String?
    }

    /// Asked without the key.
    private func api(_ base: String) async throws -> TrueNASAPI {
        guard let url = URL(string: "\(base)/api/versions") else { throw IntegrationError.badURL }
        var versions: Any?
        do {
            versions = try await RefusalLog.$current.withValue(nil) { () async throws -> Any in try await fetchJSON(url: url) }
        } catch IntegrationError.unexpectedFormat, IntegrationError.authFailed {
            // An older version.
        }
        return TrueNASAPI(versions: versions, isHTTPS: base.lowercased().hasPrefix("https://"))
    }

    // MARK: - WebSocket

    private func overWebSocket(base: String, key: String, id: UUID) async throws -> Answers {
        guard let url = URL(string: "wss://" + base.dropFirst("https://".count) + "/api/current") else { throw IntegrationError.badURL }
        let socket = JSONRPCSocket(url)
        defer { socket.close() }

        guard try await socket.call("auth.login_with_api_key", [key]) as? Bool == true else { throw IntegrationError.authFailed }

        // A key can be limited to some of these.
        var answers = Answers()
        answers.system = try await allowed { try await socket.call("system.info") } as? [String: Any]
        let fields = ["select": ["name", "healthy", "size", "allocated"]]
        answers.pools = try await allowed { try await socket.call("pool.query", [[Any](), fields]) } as? [[String: Any]]
        answers.alerts = try await allowed { try await socket.call("alert.list") } as? [[String: Any]]
        answers.update = await update(id: id, base: base, installed: answers.system?["version"] as? String) {
            do {
                return try await socket.call("update.status") as? [String: Any]
            } catch JSONRPCSocket.Refused.method(JSONRPCReply.unknownMethod) {
                return try await socket.call("update.check_available") as? [String: Any]   // before 25.10
            }
        }
        return answers
    }

    /// nil when TrueNAS refuses this one call. A lost connection is thrown.
    private func allowed(_ call: () async throws -> Any) async throws -> Any? {
        do { return try await call() } catch is JSONRPCSocket.Refused { return nil }
    }

    // MARK: - REST

    private func overREST(base: String, key: String, id: UUID) async -> Answers {
        let headers = ["Authorization": "Bearer \(key)"]
        @Sendable func ask(_ path: String) async -> Any? {
            guard let url = URL(string: "\(base)/api/v2.0/\(path)") else { return nil }
            return try? await fetchJSON(url: url, headers: headers)
        }
        async let system = ask("system/info") as? [String: Any]
        async let pools = ask("pool") as? [[String: Any]]
        async let alerts = ask("alert/list") as? [[String: Any]]
        var answers = Answers(system: await system, pools: await pools, alerts: await alerts)
        if answers.system != nil {
            answers.update = await update(id: id, base: base, installed: answers.system?["version"] as? String) {
                guard let url = URL(string: "\(base)/api/v2.0/update/check_available") else { return nil }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.timeoutInterval = 8
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                request.httpBody = Data("{}".utf8)
                let (data, _) = try await IntegrationHTTP.session.data(for: request)
                let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                return answer?["status"] is String ? answer : await ask("update/status") as? [String: Any]   // from 25.10 on
            }
        }
        return answers
    }

    // MARK: - Update

    private struct KnownUpdate {
        let base: String
        let installed: String?
        let checked: Date
        let version: String?
    }
    private static let lock = NSLock()
    private static var updates: [UUID: KnownUpdate] = [:]

    /// Asked once an hour, because TrueNAS asks its update server for it, and at once when another
    /// version is installed.
    private func update(id: UUID, base: String, installed: String?, ask: () async throws -> [String: Any]?) async -> String? {
        if let known = Self.lock.withLock({ Self.updates[id] }), known.base == base, known.installed == installed,
           Date().timeIntervalSince(known.checked) < 3600 { return known.version }
        let version = (try? await ask()).flatMap { $0 }.flatMap(trueNASUpdate)
        Self.lock.withLock { Self.updates[id] = KnownUpdate(base: base, installed: installed, checked: Date(), version: version) }
        return version
    }
}

/// A connection for JSON-RPC 2.0 calls, one after the other.
private final class JSONRPCSocket {
    enum Refused: Error { case method(Int) }

    private let task: URLSessionWebSocketTask
    private var lastID = 0

    init(_ url: URL) {
        task = IntegrationHTTP.session.session(for: url).webSocketTask(with: url)
        task.maximumMessageSize = 8 * 1_048_576
        task.resume()
    }

    func close() { task.cancel(with: .normalClosure, reason: nil) }

    func call(_ method: String, _ params: [Any] = []) async throws -> Any {
        lastID += 1
        let message: [String: Any] = ["jsonrpc": "2.0", "id": lastID, "method": method, "params": params]
        try await task.send(.string(String(decoding: try JSONSerialization.data(withJSONObject: message), as: UTF8.self)))
        while true {
            let body: Data
            switch try await task.receive() {
            case .string(let text): body = Data(text.utf8)
            case .data(let data):   body = data
            @unknown default:       continue
            }
            switch JSONRPCReply(body, id: lastID) {
            case .result(let result): return result
            case .failed(let code):   throw Refused.method(code)
            case .other:              continue
            }
        }
    }
}
