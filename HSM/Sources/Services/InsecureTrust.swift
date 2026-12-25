import Foundation

/// Tracks which hostnames the user has opted into trusting with invalid/self-signed TLS
/// certificates. Pure opt-in: services default to strict TLS validation.
///
/// Thread-safe — used from URLSession delegate callbacks (background queue) and from
/// the main actor (when ServiceStore mutates).
final class InsecureTrustRegistry: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = InsecureTrustRegistry()

    private let lock = NSLock()
    private var trustedHosts: Set<String> = []

    private override init() { super.init() }

    /// Only for "Test Connection": trusts what the form says, apart from the saved services.
    init(for service: Service) {
        trustedHosts = Set(service.trustedHosts)
        super.init()
    }

    func reload(from services: [Service]) {
        let hosts = Set(services.flatMap(\.trustedHosts))
        lock.lock(); defer { lock.unlock() }
        trustedHosts = hosts
    }

    func isTrusted(host: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return trustedHosts.contains(host.lowercased())
    }

    // MARK: - URLSessionTaskDelegate

    /// Never follow a redirect from HTTPS to plain HTTP. The caller gets the redirect as the answer.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let old = response.url ?? task.currentRequest?.url
        completionHandler(Redirect.isDowngrade(from: old, to: request.url) ? nil : request)
    }

    // MARK: - URLSessionDelegate

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              isTrusted(host: challenge.protectionSpace.host) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
