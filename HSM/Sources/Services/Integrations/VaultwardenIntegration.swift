import SwiftUI

struct VaultwardenIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        let base = baseURL(service)

        // Public alive endpoint - no auth needed
        guard let aliveURL = URL(string: "\(base)/alive") else { throw IntegrationError.badURL }
        var aliveReq = URLRequest(url: aliveURL)
        aliveReq.timeoutInterval = 8
        let (_, aliveResp) = try await IntegrationHTTP.session.data(for: aliveReq)
        let alive = (aliveResp as? HTTPURLResponse)?.statusCode == 200

        var metrics: [ServiceMetric] = [
            ServiceMetric(label: "Status", value: alive ? "Running" : "Down", icon: alive ? "checkmark.circle.fill" : "xmark.circle.fill", color: alive ? .green : .red, isAlert: !alive)
        ]

        if let version = await version(base) {
            metrics.insert(ServiceMetric(label: "Version", value: version, icon: "tag.fill", color: .secondary), at: 0)
        }

        if let token = service.apiKey, !token.isEmpty {
            do {
                let users = try await Self.sessions.run(service) {
                    try await signIn(base: base, token: token)
                } work: { cookie in
                    try await userCount(base: base, cookie: cookie)
                }
                metrics.append(ServiceMetric(label: "Users", value: "\(users)", icon: "person.2.fill", color: .primary))
            } catch let error as IntegrationError where error.isSignInProblem {
                throw error
            } catch {
                metrics.append(ServiceMetric(label: "Users", value: "Admin page not available", icon: "person.2.fill", color: .orange))
            }
        }

        return metrics
    }

    private func version(_ base: String) async -> String? {
        guard let url = URL(string: "\(base)/api/version"), let data = try? await fetchData(url: url),
              let version = try? JSONDecoder().decode(String.self, from: data), !version.isEmpty else { return nil }
        return version
    }

    // MARK: - Admin page

    /// The cookie. Vaultwarden refuses logins that follow each other too quickly, as with one per check.
    private static let sessions = SessionStore<String>()

    private func signIn(base: String, token: String) async throws -> String {
        guard let url = URL(string: "\(base)/admin") else { throw IntegrationError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 8
        request.httpShouldHandleCookies = false
        request.httpBody = FormBody.encode([("token", token)])

        let (_, response) = try await IntegrationHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw IntegrationError.unexpectedFormat }
        switch VaultwardenLogin(statusCode: http.statusCode, setCookie: http.value(forHTTPHeaderField: "Set-Cookie")) {
        case .accepted(let cookie):
            return cookie
        case .refused:
            throw IntegrationError.authFailed
        case .tooMany:
            // Not .transient: that would log in again with the next check.
            throw IntegrationError.signInNeeded("Too many logins in a short time. The app waits 15 minutes before it tries again.")
        case .notAvailable:
            throw IntegrationError.unexpectedFormat
        }
    }

    private func userCount(base: String, cookie: String) async throws -> Int {
        guard let url = URL(string: "\(base)/admin/users") else { throw IntegrationError.badURL }
        guard let users = try await fetchJSON(url: url, headers: ["Cookie": cookie], storesCookies: false) as? [Any] else {
            throw IntegrationError.unexpectedFormat
        }
        return users.count
    }
}
