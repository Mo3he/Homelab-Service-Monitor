import SwiftUI

struct UnifiIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        guard let username = service.username, !username.isEmpty,
              let password = service.password, !password.isEmpty else {
            return [ServiceMetric(label: "Credentials required", value: "Swipe → Edit", icon: "key.fill", color: .orange)]
        }
        let (healthJSON, session) = try await health(of: service, username: username, password: password)
        guard let data = (healthJSON as? [String: Any])?["data"] as? [[String: Any]] else {
            throw IntegrationError.unexpectedFormat
        }

        var metrics: [ServiceMetric] = []

        let list = await devices(session)
        let devices = list.map(UnifiDevices.init(list:)) ?? UnifiDevices(health: data)
        if let offline = devices.offline, let text = devices.offlineText {
            metrics.append(ServiceMetric(label: "Devices offline", value: text,
                                         icon: offline == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                         color: offline == 0 ? .green : .orange, isAlert: offline > 0,
                                         names: devices.list.filter(\.isOffline).map(\.name)))
        }
        for (label, icon, count) in [("Access points", "wifi.router.fill", devices.accessPoints),
                                     ("Switches", "switch.2", devices.switches)] {
            guard let count else { continue }
            metrics.append(ServiceMetric(label: label, value: "\(count.online)/\(count.total)", icon: icon,
                                         color: count.online == count.total ? .green : .orange))
        }
        if let worst = devices.worst {
            let isPoor = worst.experience < 75
            metrics.append(ServiceMetric(label: "WiFi experience", value: "\(worst.experience)%" + (isPoor ? " \(worst.name)" : ""),
                                         icon: "gauge.medium", color: isPoor ? .orange : .green, isAlert: isPoor))
        }

        for subsystem in data {
            guard let sub = subsystem["subsystem"] as? String,
                  let status = subsystem["status"] as? String else { continue }
            switch sub {
            // The number of clients is missing without a UniFi device of that kind.
            case "wlan":
                guard let clients = subsystem["num_user"] as? Int else { continue }
                metrics.append(ServiceMetric(label: "WiFi clients", value: "\(clients)", icon: "wifi", color: status == "ok" ? .green : .orange))
            case "lan":
                guard let clients = subsystem["num_user"] as? Int else { continue }
                metrics.append(ServiceMetric(label: "LAN clients", value: "\(clients)", icon: "network", color: status == "ok" ? .green : .orange))
            case "wan", "www":
                // Both are empty without a UniFi gateway.
                if let latency = subsystem["latency"] as? Int {
                    metrics.append(ServiceMetric(label: "WAN latency", value: "\(latency) ms", icon: "globe", color: latency > 100 ? .orange : .primary))
                }
                if let ip = subsystem["wan_ip"] as? String, !ip.isEmpty {
                    metrics.append(ServiceMetric(label: "WAN IP", value: ip, icon: "network", color: .secondary))
                }
            default:
                break
            }
        }

        if list != nil {
            let deviceUpdates = devices.list.filter(\.hasUpdate).map(\.name)
            let ownUpdates = await serverUpdates(session, id: service.id)
            let hasUpdates = !deviceUpdates.isEmpty || ownUpdates?.isEmpty == false
            metrics.append(ServiceMetric(label: "Updates", value: UnifiUpdates.text(server: ownUpdates, devices: deviceUpdates),
                                         icon: "arrow.down.circle.fill", color: hasUpdates ? .orange : .secondary, isAlert: hasUpdates,
                                         names: (ownUpdates ?? []) + deviceUpdates))
            let interruptions = devices.interruptionText
            metrics.append(ServiceMetric(label: "Interruptions (24 h)", value: interruptions, icon: "bolt.horizontal.fill",
                                         color: interruptions == "0" ? .secondary : .orange, isAlert: interruptions != "0",
                                         names: devices.interruptionNames))
        }

        return metrics
    }

    // MARK: - Devices

    /// nil when the list cannot be read. The rest is shown all the same, and it is no refused login.
    private func devices(_ session: Session) async -> [UnifiDevice]? {
        await rows("stat/device", session)?.compactMap(UnifiDevice.init)
    }

    private struct ServerUpdates {
        let base: String
        let read: Date
        let names: [String]
    }
    private static var serverUpdates: [UUID: ServerUpdates] = [:]

    /// Updates of UniFi itself, nil when unknown. Asked at every check, so that an installed update is
    /// gone at once. When that fails, the last answer counts for 10 minutes: an alert would come again
    /// after "Unknown".
    private func serverUpdates(_ session: Session, id: UUID) async -> [String]? {
        let names: [String]?
        switch session.server {
        case .classic: names = UnifiUpdates.classic(await rows("stat/sysinfo", session))
        case .unifiOS: names = UnifiUpdates.unifiOS(await answer("/api/system", session))
        }
        return Self.lock.withLock {
            if let names {
                Self.serverUpdates[id] = ServerUpdates(base: session.base, read: Date(), names: names)
                return names
            }
            guard let known = Self.serverUpdates[id], known.base == session.base,
                  Date().timeIntervalSince(known.read) < 600 else { return nil }
            return known.names
        }
    }

    private func rows(_ name: String, _ session: Session) async -> [[String: Any]]? {
        (await answer(session.server.path(name), session) as? [String: Any])?["data"] as? [[String: Any]]
    }

    /// nil when it cannot be read, which is no refused login.
    private func answer(_ path: String, _ session: Session) async -> Any? {
        guard let url = URL(string: session.base + path) else { return nil }
        return await RefusalLog.$current.withValue(nil) {
            try? await fetchJSON(url: url, headers: ["Cookie": session.cookie], storesCookies: false)
        }
    }

    // MARK: - Session

    private struct Session {
        let base: String
        let login: LoginPause<IntegrationError>.Login
        let server: UnifiServer
        let cookie: String
    }

    /// Kept in memory: UniFi OS refuses logins that follow each other too quickly, as with one per check.
    private static let lock = NSLock()
    private static var sessions: [UUID: Session] = [:]

    private func health(of service: Service, username: String, password: String) async throws -> (Any, Session) {
        let base = baseURL(service)
        let login = LoginPause<IntegrationError>.Login(service)
        // "Test Connection" keeps nothing.
        let isTest = IntegrationHTTP.testSession != nil

        if !isTest, let known = Self.lock.withLock({ Self.sessions[service.id] }),
           known.base == base, known.login == login {
            do {
                // A session that has ended is no refused login.
                return (try await RefusalLog.$current.withValue(nil) { try await health(known) }, known)
            } catch IntegrationError.authFailed {
                Self.lock.withLock { Self.sessions[service.id] = nil }
            }
        }

        let (server, cookie) = try await signIn(base: base, username: username, password: password)
        let session = Session(base: base, login: login, server: server, cookie: cookie)
        let answer = try await health(session)
        if !isTest { Self.lock.withLock { Self.sessions[service.id] = session } }
        return (answer, session)
    }

    private func health(_ session: Session) async throws -> Any {
        guard let url = URL(string: session.base + session.server.healthPath) else { throw IntegrationError.badURL }
        return try await fetchJSON(url: url, headers: ["Cookie": session.cookie], storesCookies: false)
    }

    private func signIn(base: String, username: String, password: String) async throws -> (UnifiServer, String) {
        guard let statusURL = URL(string: "\(base)/status") else { throw IntegrationError.badURL }
        let server = UnifiServer(statusAnswer: try await fetchData(url: statusURL, storesCookies: false))

        guard let url = URL(string: base + server.loginPath) else { throw IntegrationError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 8
        request.httpShouldHandleCookies = false
        request.httpBody = try JSONSerialization.data(withJSONObject: ["username": username, "password": password])

        let (data, response) = try await IntegrationHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw IntegrationError.unexpectedFormat }
        if Redirect.happened(from: url, response: http) { throw IntegrationError.redirected }
        switch UnifiLogin(server: server, statusCode: http.statusCode,
                          setCookie: http.value(forHTTPHeaderField: "Set-Cookie"),
                          body: String(decoding: data.prefix(1000), as: UTF8.self)) {
        case .accepted(let cookie):
            return (server, cookie)
        case .refused:
            throw IntegrationError.authFailed
        case .secondStepNeeded:
            throw IntegrationError.signInNeeded("This account has two-factor login. Use a local UniFi account without it.")
        case .tooMany:
            // Not .transient: that would log in again with the next check.
            throw IntegrationError.signInNeeded("Too many logins in a short time. The app waits 15 minutes before it tries again.")
        case .unexpected(let statusCode):
            if (200..<300).contains(statusCode) { throw IntegrationError.unexpectedFormat }
            throw IntegrationError.serviceError(statusCode: statusCode)
        }
    }
}
