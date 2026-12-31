import SwiftUI

struct UnifiIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        guard let username = service.username, !username.isEmpty,
              let password = service.password, !password.isEmpty else {
            return [ServiceMetric(label: "Credentials required", value: "Swipe → Edit", icon: "key.fill", color: .orange)]
        }
        let healthJSON = try await health(of: service, username: username, password: password)
        guard let data = (healthJSON as? [String: Any])?["data"] as? [[String: Any]] else {
            throw IntegrationError.unexpectedFormat
        }

        var metrics: [ServiceMetric] = []

        for subsystem in data {
            guard let sub = subsystem["subsystem"] as? String,
                  let status = subsystem["status"] as? String else { continue }
            switch sub {
            case "wlan":
                let clients = subsystem["num_user"] as? Int ?? 0
                metrics.append(ServiceMetric(label: "WiFi clients", value: "\(clients)", icon: "wifi", color: status == "ok" ? .green : .orange))
            case "lan":
                let clients = subsystem["num_user"] as? Int ?? 0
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

        return metrics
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

    private func health(of service: Service, username: String, password: String) async throws -> Any {
        let base = baseURL(service)
        let login = LoginPause<IntegrationError>.Login(service)
        // "Test Connection" keeps nothing.
        let isTest = IntegrationHTTP.testSession != nil

        if !isTest, let known = Self.lock.withLock({ Self.sessions[service.id] }),
           known.base == base, known.login == login {
            do {
                // A session that has ended is no refused login.
                return try await RefusalLog.$current.withValue(nil) { try await health(known) }
            } catch IntegrationError.authFailed {
                Self.lock.withLock { Self.sessions[service.id] = nil }
            }
        }

        let (server, cookie) = try await signIn(base: base, username: username, password: password)
        let session = Session(base: base, login: login, server: server, cookie: cookie)
        let answer = try await health(session)
        if !isTest { Self.lock.withLock { Self.sessions[service.id] = session } }
        return answer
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
