import SwiftUI

struct GenericIntegration: ServiceIntegration {
    func fetchMetrics(service: Service) async throws -> [ServiceMetric] {
        guard service.scheme.isHTTP else { return [] }   // TCP: an open port has no page to read
        // For services without a specific integration, just return HTTP status
        guard let url = service.url else { return [] }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        var (_, response) = try await IntegrationHTTP.session.data(for: request)
        if CheckRule.needsGet(afterHead: (response as? HTTPURLResponse)?.statusCode) {
            request.httpMethod = "GET"
            (_, response) = try await IntegrationHTTP.session.data(for: request)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        return [ServiceMetric(
            label: "HTTP Status",
            value: "\(code)",
            icon: code < 400 ? "checkmark.circle.fill" : "xmark.circle.fill",
            color: code < 400 ? .green : .red
        )]
    }
}

enum IntegrationError: LocalizedError, Equatable {
    case badURL
    case unexpectedFormat
    case authFailed
    /// The sign-in needs something else from the user, such as a new one-time code.
    case signInNeeded(String)
    /// The address redirects to another one and the sign-in got lost on the way.
    case redirected
    /// Transient upstream issue (429/502/503/504). Caller should preserve previous
    /// metrics and back off rather than wipe the row.
    case transient(retryAfter: TimeInterval?)
    /// Non-transient 5xx. Report to user as a service-side error.
    case serviceError(statusCode: Int)

    /// The user has to change something in Edit. Trying again will not help.
    var isSignInProblem: Bool {
        switch self {
        case .authFailed, .signInNeeded: return true
        default:                         return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .badURL:                     return "Invalid URL"
        case .unexpectedFormat:           return "Unexpected API response"
        case .authFailed:                 return "Login or key was refused. Check it in Edit."
        case .signInNeeded(let what):     return what
        case .redirected:                 return "This address redirects to another one. Enter the final address (often HTTPS) in Edit."
        case .transient(let retryAfter):
            if let r = retryAfter { return "Temporarily unavailable. Retry in \(Int(r))s." }
            return "Temporarily unavailable. Backing off."
        case .serviceError(let code):     return "Service error (HTTP \(code))"
        }
    }
}
