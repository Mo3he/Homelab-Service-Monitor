import Foundation

/// "Test Connection" in the form: one check with what is typed in, before it is saved. It asks the
/// server for the same things as a normal check, and keeps nothing: no status, no history, no Log
/// entry, no message, no login.
enum ConnectionTest {
    struct Line: Identifiable, Equatable {
        enum Kind { case good, warning, bad }
        let id = UUID()
        let kind: Kind
        let text: String

        static func == (a: Line, b: Line) -> Bool { a.id == b.id }
    }

    static func run(_ draft: Service) async -> [Line] {
        var service = draft
        // An id of its own, so that nothing kept for the saved service is used or changed.
        service.id = UUID()

        let trust = InsecureTrustRegistry(for: service)
        let session = IntegrationHTTP.makeSession(trust)
        defer { session.invalidateAndCancel() }

        if service.serviceType.isCloudService {
            return await IntegrationHTTP.$testSession.withValue(session) { await data(of: service) }
        }

        let ping = PingService(trust: trust)
        var lines: [Line] = []
        var answering: Service?
        let second = service.atSecondAddress.map(alone)
        for (target, name) in [(alone(service), second == nil ? "" : "First address: "), (second, "Second address: ")] {
            guard let target else { continue }
            let (line, answers) = await address(target, name, ping)
            lines.append(line)
            if answers, answering == nil { answering = target }
        }
        await ping.close()

        if let answering, answering.serviceType != .generic {
            lines += await IntegrationHTTP.$testSession.withValue(session) { await data(of: answering) }
        }
        return lines
    }

    private static func alone(_ service: Service) -> Service {
        var copy = service
        copy.failoverHost = nil
        return copy
    }

    private static func address(_ service: Service, _ name: String, _ ping: PingService) async -> (Line, Bool) {
        do {
            let result = try await ping.check(service, timeout: await ServiceChecker.timeout)
            let ms = Int(result.latencyMs)
            switch CheckRule.status(httpStatusCode: result.httpStatusCode, latencyMs: result.latencyMs,
                                    slowAbove: service.latencyDegradedMs) {
            case .online:
                return (Line(kind: .good, text: "\(name)Answers in \(ms) ms."), true)
            default:
                if let limit = service.latencyDegradedMs, result.latencyMs > limit {
                    return (Line(kind: .warning, text: "\(name)Answers in \(ms) ms, slower than your limit of \(Int(limit)) ms."), true)
                }
                return (Line(kind: .warning, text: "\(name)Answers with an error (HTTP \(result.httpStatusCode ?? 0)). Check the path."), true)
            }
        } catch {
            let reason = offlineHint(for: error, service: service) ?? statusEventErrorDetail(error)
            return (Line(kind: .bad, text: name + inForm(reason)), false)
        }
    }

    private static func data(of service: Service) async -> [Line] {
        // Signing in to these uses up a one-time code and leaves a session behind.
        if service.serviceType == .synology || service.serviceType == .ugreenNas {
            return [Line(kind: .warning, text: "The login is checked after saving, because a one-time code works only once.")]
        }
        defer { IntegrationProvider.retryLogin(for: service.id) }
        do {
            let metrics = try await IntegrationProvider.fetchMetrics(for: service)
            // Some integrations show this instead of values.
            if metrics.isEmpty || metrics.contains(where: { $0.icon == "key.fill" }) {
                return [Line(kind: .warning, text: "No data from \(service.serviceType.displayName). Check the login or key, and the port.")]
            }
            return [Line(kind: .good, text: "\(service.serviceType.displayName) sends its data.")]
        } catch {
            return [Line(kind: .bad, text: inForm(statusEventErrorDetail(error)))]
        }
    }

    /// The hints are written for the list. Here the form is already open.
    private static func inForm(_ text: String) -> String {
        text.replacingOccurrences(of: " in Edit.", with: ".")
    }
}
