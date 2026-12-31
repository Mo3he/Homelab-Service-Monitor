import Foundation

protocol ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric]
}

/// Notes that a server refused the credentials while one integration runs. Most integrations
/// send several requests and ignore the failed ones; this keeps "all refused" from looking like
/// "no data".
final class RefusalLog: @unchecked Sendable {
    @TaskLocal static var current: RefusalLog?

    private let lock = NSLock()
    private var stored: IntegrationError?

    var error: IntegrationError? { lock.withLock { stored } }
    func note(_ error: IntegrationError) { lock.withLock { stored = stored ?? error } }
}

// Factory
enum IntegrationProvider {
    /// Fetches the metrics of a service. Throws when there are none because the server refused
    /// the credentials. After a refusal it throws the same error for a while without asking the
    /// server again, see LoginPause.
    static func fetchMetrics(for service: Service) async throws -> [ServiceMetric] {
        if let error = pauseLock.withLock({ loginPause.reason(for: service) }) { throw error }
        do {
            let log = RefusalLog()
            var metrics = try await RefusalLog.$current.withValue(log) {
                try await integration(for: service).fetchMetrics(service: service)
            }
            for (index, name) in uniqueNames(metrics.map(\.label)).enumerated() { metrics[index].label = name }
            if metrics.isEmpty, let error = log.error { throw error }
            return metrics
        } catch let error as IntegrationError where error.isSignInProblem {
            pauseLock.withLock { loginPause.note(error, for: service) }
            throw error
        }
    }

    private static let pauseLock = NSLock()
    private static var loginPause = LoginPause<IntegrationError>()

    /// The user asked for this service, or changed it: try the login again now.
    static func retryLogin(for id: UUID) { pauseLock.withLock { loginPause.forget(id) } }

    static func integration(for service: Service) -> ServiceIntegration {
        switch service.serviceType {
        case .glances:       return GlancesIntegration()
        case .adGuard:       return AdGuardIntegration()
        case .homeAssistant: return HomeAssistantIntegration()
        case .qBittorrent:   return QBittorrentIntegration()
        case .portainer:     return PortainerIntegration()
        case .jellyfin:      return JellyfinIntegration()
        case .github:        return GitHubIntegration()
        case .grafana:       return GrafanaIntegration()
        case .nginxProxyMgr: return NginxProxyManagerIntegration()
        case .openWrt:       return OpenWrtIntegration()
        case .plex:          return PlexIntegration()
        case .sonarr, .radarr: return ArrIntegration()
        case .prowlarr:      return ProwlarrIntegration()
        case .overseerr:     return OverseerrIntegration()
        case .proxmox:       return ProxmoxIntegration()
        case .truenas:       return TrueNASIntegration()
        case .traefik:       return TraefikIntegration()
        case .unifi:         return UnifiIntegration()
        case .pihole:        return PiholeIntegration()
        case .nextcloud:     return NextcloudIntegration()
        case .vaultwarden:   return VaultwardenIntegration()
        case .immich:        return ImmichIntegration()
        case .paperless:     return PaperlessIntegration()
        case .frigate:       return FrigateIntegration()
        case .ntfy:          return NtfyIntegration()
        case .claude:        return ClaudeIntegration()
        case .copilot:       return CopilotIntegration()
        case .ugreenNas:     return UGreenNASIntegration()
        case .synology:      return SynologyIntegration()
        case .axisCameraStation: return AxisCameraStationIntegration()
        case .uptimeKuma:    return UptimeKumaIntegration()
        default:             return GenericIntegration()
        }
    }
}

// Shared JSON fetch helper
extension ServiceIntegration {
    func fetchJSON(url: URL, headers: [String: String] = [:], storesCookies: Bool = true) async throws -> Any {
        let data = try await fetchData(url: url, headers: headers, storesCookies: storesCookies)
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw IntegrationError.unexpectedFormat
        }
    }

    /// `storesCookies`: false when `headers` has the session cookie. A stored cookie would replace it.
    func fetchData(url: URL, headers: [String: String] = [:], storesCookies: Bool = true) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = storesCookies
        request.timeoutInterval = 8
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await IntegrationHTTP.session.data(for: request)
        if let http = response as? HTTPURLResponse {
            switch http.statusCode {
            case 300..<400:
                // Not followed, see InsecureTrustRegistry.
                RefusalLog.current?.note(.redirected)
                throw IntegrationError.redirected
            case 401, 403:
                let error: IntegrationError = Redirect.happened(from: url, response: http) ? .redirected : .authFailed
                RefusalLog.current?.note(error)
                throw error
            case 429, 502, 503, 504:
                throw IntegrationError.transient(retryAfter: parseRetryAfter(http))
            case 500...:
                throw IntegrationError.serviceError(statusCode: http.statusCode)
            default:
                break
            }
        }
        return data
    }

    func baseURL(_ service: Service) -> String {
        service.baseURL
    }

    /// Reads a Retry-After header. RFC 7231 allows either delta-seconds or HTTP-date.
    private func parseRetryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        if let secs = TimeInterval(raw) { return secs }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            return max(0, date.timeIntervalSinceNow)
        }
        return nil
    }
}

/// Keeps the session of a login between checks, in memory only, instead of logging in at every check.
final class SessionStore<Session>: @unchecked Sendable {
    private struct Entry {
        let base: String
        let login: LoginPause<IntegrationError>.Login
        let session: Session
    }

    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]

    /// Runs `work` with the session kept for this service. Signs in when there is none, or when the
    /// server refuses it because it has ended. `work` throws `.authFailed` in that case.
    func run<Answer>(_ service: Service, signIn: () async throws -> Session,
                     work: (Session) async throws -> Answer) async throws -> Answer {
        let login = LoginPause<IntegrationError>.Login(service)
        // "Test Connection" keeps nothing.
        let isTest = IntegrationHTTP.testSession != nil

        if !isTest, let known = lock.withLock({ entries[service.id] }),
           known.base == service.baseURL, known.login == login {
            do {
                // A session that has ended is no refused login.
                return try await RefusalLog.$current.withValue(nil) { try await work(known.session) }
            } catch IntegrationError.authFailed {
                lock.withLock { entries[service.id] = nil }
            }
        }

        let session = try await signIn()
        let answer = try await work(session)
        if !isTest {
            lock.withLock { entries[service.id] = Entry(base: service.baseURL, login: login, session: session) }
        }
        return answer
    }
}

extension URLSession {
    /// Closes a session that has been replaced, once the checks that still use it are done.
    /// Starting a request in a closed session does not fail, it stops the app.
    func retire() {
        Task {
            try? await Task.sleep(for: .seconds(120))
            invalidateAndCancel()
        }
    }
}

/// Gives every host connections of its own. In one URLSession iOS sends requests for several names
/// over the same HTTP/2 connection when they share an address and a wildcard certificate, as behind
/// a reverse proxy. A proxy that offers HTTP/2 for only some of the names answers the others with
/// "421 Misdirected Request".
final class HostSessions: @unchecked Sendable {
    private let configuration: URLSessionConfiguration
    private let trust: InsecureTrustRegistry
    private let lock = NSLock()
    private var sessions: [String: URLSession] = [:]

    init(_ configuration: URLSessionConfiguration, _ trust: InsecureTrustRegistry) {
        self.configuration = configuration
        self.trust = trust
    }

    func session(for url: URL?) -> URLSession {
        let host = url?.host?.lowercased() ?? ""
        return lock.withLock {
            if let known = sessions[host] { return known }
            let new = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
            sessions[host] = new
            return new
        }
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session(for: request.url).data(for: request)
    }

    /// Later requests get new connections, running ones may finish.
    func reset() { takeAll().forEach { $0.retire() } }

    /// Ends everything at once, for sessions that are no longer needed.
    func close() { takeAll().forEach { $0.invalidateAndCancel() } }

    private func takeAll() -> [URLSession] {
        lock.withLock {
            defer { sessions = [:] }
            return Array(sessions.values)
        }
    }
}

/// The connections shared by all integrations. Mirrors the configuration
/// PingService uses so transport behavior (timeouts, redirects, no caching) is consistent.
enum IntegrationHTTP {
    private static let shared = makeSessions()
    static var session: HostSessions { testSession ?? shared }
    /// Used by "Test Connection" instead of the shared one, see ConnectionTest.
    @TaskLocal static var testSession: HostSessions?

    static func makeSessions(_ trust: InsecureTrustRegistry = .shared) -> HostSessions {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        return HostSessions(config, trust)
    }

    /// Discards cached TLS sessions and creates fresh ones. Called alongside
    /// PingService.resetSessions() when cert-trust settings change.
    static func resetSession() { shared.reset() }
}
