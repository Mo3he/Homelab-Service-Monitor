import Network
import SwiftUI
import os

/// Checks services. Every check goes through here: the regular ones in the open app, a refresh of
/// one service, the ones in the background and the Shortcut. So they all judge an answer the same
/// way, and a change is written to the Log and reported once.
@MainActor
enum ServiceChecker {
    struct Outcome {
        enum ErrorChange { case keep, set(String?) }

        /// The measured result. nil when the check says nothing about the service.
        var live: ServiceLiveData?
        /// nil = the values that are already shown stay.
        var metrics: [ServiceMetric]?
        var error = ErrorChange.keep
        /// The app was left during the check.
        var wasCancelled = false
    }

    // MARK: - Settings

    static var timeout: Double {
        let raw = UserDefaults.standard.double(forKey: "requestTimeoutSeconds")
        return max(1, min(raw > 0 ? raw : 5, 60))
    }

    private static var allowedFailures: Int {
        let raw = UserDefaults.standard.integer(forKey: "retryCountBeforeOffline")
        return raw > 0 ? raw : 3
    }

    // MARK: - Checking

    /// Checks all services at once, so that a slow one does not hold up the others, and shows the
    /// results together. Returns them by service.
    static func checkAll(_ services: [Service], haptics: Bool) async -> [UUID: Outcome] {
        let outcomes = await withTaskGroup(of: (UUID, Outcome).self) { group in
            for service in services {
                group.addTask { @MainActor in (service.id, await check(service, haptics: haptics)) }
            }
            var all: [UUID: Outcome] = [:]
            for await (id, outcome) in group { all[id] = outcome }
            return all
        }
        LiveDataStore.shared.apply(outcomes)
        return outcomes
    }

    /// Writes measured results to the saved list, so that they are there after a restart.
    static func save(_ outcomes: [UUID: Outcome]) {
        let updates = ServiceStore.shared.services.compactMap { service in
            outcomes[service.id]?.live.map { service.with($0) }
        }
        if !updates.isEmpty { ServiceStore.shared.batchUpdate(updates) }
    }

    /// Checks one service. Writes a change to the Log and sends its message, but does not show the
    /// result: that is up to the caller. `onStatus` is called when the status is known and the data
    /// of the service still has to be fetched.
    static func check(_ service: Service, haptics: Bool, onStatus: (ServiceLiveData) -> Void = { _ in }) async -> Outcome {
        let previous = LiveDataStore.shared.liveData[service.id]?.status ?? service.status
        if service.serviceType.isCloudService {
            return await checkCloud(service, previous: previous, haptics: haptics)
        }

        let live = LiveDataStore.shared
        var entry = ServiceLiveData(lastChecked: Date())
        do {
            let result = try await PingService.shared.check(service, timeout: timeout)
            entry.latencyMs      = result.latencyMs
            entry.httpStatusCode = result.httpStatusCode
            entry.usingFailover  = result.usedFailover
            entry.status = CheckRule.status(httpStatusCode: result.httpStatusCode, latencyMs: result.latencyMs,
                                            slowAbove: service.latencyDegradedMs)
            live.consecutiveFailures[service.id] = 0
            live.noAnswerAway.remove(service.id)
            lostInARow[service.id] = nil
        } catch {
            return await failed(service, error, entry: entry, previous: previous, haptics: haptics)
        }
        await record(service, entry, previous: previous, haptics: haptics)
        onStatus(entry)

        // The data must come from the address that answered.
        let target = entry.usingFailover ? service.atSecondAddress ?? service : service
        var outcome = Outcome(live: entry)
        let shown = live.metrics[service.id] ?? []
        do {
            let fetched = try await IntegrationProvider.fetchMetrics(for: target)
            // Nothing at all usually means that all requests timed out: keep the old values.
            let metrics = prepared(withResponseTime(fetched.isEmpty ? shown : fetched, entry.latencyMs), for: service.id)
            await postAlerts(for: service, metrics)
            outcome.metrics = metrics
            outcome.error = .set(nil)
            live.noteSignIn(nil, for: service.id)
        } catch let error as IntegrationError {
            live.noteSignIn(error, for: service.id)
            outcome.error = .set(error.localizedDescription)
            if error.isSignInProblem { outcome.metrics = [] }
        } catch where isInterruption(error) {
            // Says nothing, and is no message for the user.
        } catch {
            if !shown.isEmpty { outcome.metrics = withResponseTime(shown, entry.latencyMs) }
            outcome.error = .set(error.localizedDescription)
        }
        return outcome
    }

    /// The service gave no answer.
    private static func failed(_ service: Service, _ error: Error, entry: ServiceLiveData,
                               previous: ServiceStatus, haptics: Bool) async -> Outcome {
        let network = NetworkMonitor.shared
        let live = LiveDataStore.shared
        await network.waitForProbe()
        let counts = network.failureCounts(for: service)
        if network.isConnected, !counts, (error as? URLError)?.code != .cancelled { live.noAnswerAway.insert(service.id) }

        // A lost connection is usually iOS or a change of network. A server that drops every
        // connection while the app is open all the time is down.
        var interrupted = isInterruption(error)
        if interrupted, !Task.isCancelled, isLostConnection(error), AppPresence.wasOpen(since: entry.lastChecked) {
            lostInARow[service.id, default: 0] += 1
            interrupted = lostInARow[service.id, default: 0] < 2
        } else {
            lostInARow[service.id] = nil
        }

        switch CheckRule.failure(isInterruption: interrupted, counts: counts,
                                 earlier: live.consecutiveFailures[service.id] ?? 0, allowed: allowedFailures) {
        case .saysNothing:
            AppLogger.refresh.info("\(service.name, privacy: .public): no result, keeping the status")
            return Outcome(wasCancelled: Task.isCancelled)
        case .notYet(let failures):
            live.consecutiveFailures[service.id] = failures
            AppLogger.refresh.info("\(service.name, privacy: .public): failure \(failures)/\(allowedFailures), not yet offline")
            return Outcome()
        case .down(let failures):
            live.consecutiveFailures[service.id] = failures
            var entry = entry
            entry.status = .offline
            let detail = statusEventErrorDetail(error)
            await record(service, entry, previous: previous, errorDetail: detail, haptics: haptics)
            return Outcome(live: entry, metrics: [], error: .set(offlineHint(for: error, service: service) ?? detail))
        }
    }

    /// A cloud service has no address of its own to check. It is online when its data arrives.
    private static func checkCloud(_ service: Service, previous: ServiceStatus, haptics: Bool) async -> Outcome {
        let live = LiveDataStore.shared
        var entry = ServiceLiveData(lastChecked: Date())
        var message: String?
        var signIn = false
        var interrupted = false
        do {
            let fetched = try await IntegrationProvider.fetchMetrics(for: service)
            if !fetched.isEmpty {
                live.consecutiveFailures[service.id] = 0
                live.noteSignIn(nil, for: service.id)
                entry.status = .online
                await record(service, entry, previous: previous, haptics: haptics)
                let metrics = prepared(fetched, for: service.id)
                await postAlerts(for: service, metrics)
                return Outcome(live: entry, metrics: metrics, error: .set(nil))
            }
        } catch let error as IntegrationError {
            live.noteSignIn(error, for: service.id)
            message = error.localizedDescription
            if case .transient = error { return Outcome(error: .set(message)) }
            signIn = error.isSignInProblem
        } catch {
            message = error.localizedDescription
            interrupted = isInterruption(error)
        }

        // A refused key does not get better by trying again. Anything else may be a hiccup.
        switch CheckRule.failure(isInterruption: interrupted, counts: NetworkMonitor.shared.isConnected,
                                 earlier: live.consecutiveFailures[service.id] ?? 0,
                                 allowed: signIn ? 1 : allowedFailures) {
        case .saysNothing:
            return Outcome(wasCancelled: Task.isCancelled)
        case .notYet(let failures):
            live.consecutiveFailures[service.id] = failures
            return Outcome()
        case .down(let failures):
            live.consecutiveFailures[service.id] = failures
            entry.status = .degraded
            await record(service, entry, previous: previous, haptics: haptics)
            return Outcome(live: entry, metrics: [], error: .set(message))
        }
    }

    private static var lostInARow: [UUID: Int] = [:]

    private static func isLostConnection(_ error: Error) -> Bool {
        if case .posix(.ECONNABORTED)? = error as? NWError { return true }
        return (error as? URLError)?.code == .networkConnectionLost
    }

    /// iOS ends connections when the app is left. That is no outage.
    private static func isInterruption(_ error: Error) -> Bool {
        if case .posix(let code)? = error as? NWError { return code == .ECONNABORTED || code == .ECANCELED }
        let code = (error as? URLError)?.code
        return error is CancellationError || code == .cancelled || code == .networkConnectionLost
    }

    // MARK: - Log, history and messages

    private static func record(_ service: Service, _ entry: ServiceLiveData, previous: ServiceStatus,
                               errorDetail: String? = nil, haptics: Bool) async {
        AppLogger.refresh.info("\(service.name, privacy: .public) -> \(entry.status.rawValue, privacy: .public) \(errorDetail ?? "", privacy: .public)")
        if !service.serviceType.isCloudService {
            StatusHistoryStore.shared.record(serviceID: service.id, status: entry.status, latencyMs: entry.latencyMs)
        }
        UptimeStore.shared.record(serviceID: service.id, status: entry.status)

        let updated = service.with(entry)
        guard let change = StatusEventStore.shared.record(updated, previousStatus: previous, latencyMs: entry.latencyMs,
                                                          httpStatusCode: entry.httpStatusCode, errorDetail: errorDetail)
        else { return }
        #if !targetEnvironment(macCatalyst)
        if haptics, let message = change.message {
            UINotificationFeedbackGenerator().notificationOccurred(message == .offline ? .error : .success)
        }
        #endif
        await NotificationService.post(change, for: updated)
    }

    private static func postAlerts(for service: Service, _ metrics: [ServiceMetric]) async {
        guard service.notificationsEnabled else { return }
        for metric in metrics where MetricAlertStore.shared.shouldFire(metric: metric, serviceID: service.id) {
            await NotificationService.postMetricAlert(for: service, metric: metric)
        }
    }

    // MARK: - Values

    private static func withResponseTime(_ metrics: [ServiceMetric], _ latencyMs: Double?) -> [ServiceMetric] {
        guard let latencyMs else { return metrics }
        let new = ServiceMetric(label: "Response Time", value: "\(Int(latencyMs)) ms", icon: "clock", color: .secondary)
        var result = metrics
        if let index = result.firstIndex(where: { $0.label == new.label }) { result[index] = new } else { result.append(new) }
        return result
    }

    /// With the colours and in the order that the user chose.
    private static func prepared(_ metrics: [ServiceMetric], for id: UUID) -> [ServiceMetric] {
        let rules = MetricColorRules.load()[id.uuidString] ?? [:]
        return ordered(metrics.map { $0.applying(rules[$0.label]) }, for: id)
    }

    /// The order the user chose for the values of a service.
    private static func ordered(_ metrics: [ServiceMetric], for id: UUID) -> [ServiceMetric] {
        guard let data = UserDefaults.standard.data(forKey: "hsm.metricOrder"),
              let saved = (try? JSONDecoder().decode([String: [String]].self, from: data))?[id.uuidString],
              !saved.isEmpty else { return metrics }
        let byLabel = Dictionary(metrics.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
        return saved.compactMap { byLabel[$0] } + metrics.filter { !saved.contains($0.label) }
    }
}

/// Whether the app was on screen without a break.
@MainActor
enum AppPresence {
    private static var lastChange = Date()

    /// Call once when the app starts.
    static func start() {
        for name in [UIApplication.willResignActiveNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { lastChange = Date() }
            }
        }
    }

    static func wasOpen(since date: Date?) -> Bool {
        guard let date else { return false }
        return UIApplication.shared.applicationState == .active && lastChange < date
    }
}

private extension Service {
    func with(_ entry: ServiceLiveData) -> Service {
        var copy = self
        copy.status         = entry.status
        copy.latencyMs      = entry.latencyMs
        copy.httpStatusCode = entry.httpStatusCode
        copy.lastChecked    = entry.lastChecked
        return copy
    }
}
