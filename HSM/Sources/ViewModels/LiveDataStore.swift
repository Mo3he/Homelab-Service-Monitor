import SwiftUI
import WidgetKit

/// Holds all per-service live display state: ping results, metrics, errors, and checking indicators.
///
/// This is a **separate** ObservableObject from HomeViewModel deliberately.
/// HomeView observes HomeViewModel (for the service list, search, filter).
/// ServiceRowView and ServiceDetailView observe LiveDataStore (for per-row status/metrics).
/// Because HomeView never imports LiveDataStore, changes here do NOT cause the List to re-render,
/// which is what preserves scroll position during background refresh.
@MainActor
final class LiveDataStore: ObservableObject {
    static let shared = LiveDataStore()

    @Published var liveData: [UUID: ServiceLiveData] = [:]
    @Published var metrics: [UUID: [ServiceMetric]] = [:]
    @Published var metricsError: [UUID: String] = [:]
    @Published private(set) var checkingIDs: Set<UUID> = []
    @Published var lastRefreshed: Date?
    /// True once all services that can be reached were checked since the app started. Until then
    /// the shown status is the stored one.
    @Published var firstCheckDone = false
    /// Consecutive ping failures per service before marking offline.
    var consecutiveFailures: [UUID: Int] = [:]
    /// Home services whose second address did not answer away from home either.
    @Published var noAnswerAway: Set<UUID> = []
    /// Services that answer but refused the login or key.
    @Published var signInProblems: Set<UUID> = []
    /// Hidden metric labels per service - kept here so ServiceRowView can filter without vm.
    @Published var hiddenMetricLabels: [UUID: Set<String>] = [:]

    private let metricsStorageKey = "hsm.lastKnownMetrics"

    private init() {}

    // MARK: - Accessors

    func effectiveStatus(for service: Service) -> ServiceStatus {
        checkingIDs.contains(service.id) ? .checking : restingStatus(for: service)
    }

    /// The last known status stays while a refresh runs. Only the very first check has none to show.
    func health(of services: [Service]) -> HealthSummary {
        HealthSummary(services.map(restingStatus), isChecking: !firstCheckDone && !DemoMode.isEnabled)
    }

    /// The status to show when no check of this service is running.
    func restingStatus(for service: Service) -> ServiceStatus {
        let network = NetworkMonitor.shared
        if !network.canReachService(service)
            || (noAnswerAway.contains(service.id) && !network.failureCounts(for: service)) {
            return .paused
        }
        let status = liveData[service.id]?.status ?? service.status
        // It answers, but its data cannot be read: not healthy, and not worth a message either.
        return status == .online && signInProblems.contains(service.id) ? .degraded : status
    }

    /// The service at the address that answered last: the second one while that is in use.
    func addressInUse(of service: Service) -> Service {
        (liveData[service.id]?.usingFailover == true ? service.atSecondAddress : nil) ?? service
    }

    /// Why a service is not fine, in words, or nil.
    func reason(for service: Service) -> String? {
        let status = restingStatus(for: service)
        if status == .paused { return nil }   // the banner explains it
        if let error = metricsError[service.id] { return error }
        if status == .degraded, let code = liveData[service.id]?.httpStatusCode, code >= 400, code != 401, code != 403 {
            return "The server answers with an error (HTTP \(code))."
        }
        if status == .degraded, let limit = service.latencyDegradedMs,
           let latency = liveData[service.id]?.latencyMs, latency > limit {
            return "Slower than your limit of \(Int(limit)) ms."
        }
        return nil
    }

    /// Call after each try to fetch the data of a service. nil = it worked.
    func noteSignIn(_ error: Error?, for id: UUID) {
        let refused = (error as? IntegrationError)?.isSignInProblem == true
        if refused != signInProblems.contains(id) {
            if refused { signInProblems.insert(id) } else { signInProblems.remove(id) }
        }
    }

    // MARK: - Widget

    private static let displayStatusKey = "hsm.displayStatus"
    private var sharedStatus: [String: String]?

    /// Tells the widgets the status that the app shows. The stored list cannot carry it: it keeps
    /// the last measured status, and versions up to 1.1.2 do not know "paused".
    func shareStatusWithWidgets() {
        if DemoMode.isEnabled { return }
        let status = Dictionary(ServiceStore.shared.services.map {
            ($0.id.uuidString, restingStatus(for: $0).rawValue)
        }, uniquingKeysWith: { first, _ in first })
        guard status != sharedStatus else { return }
        sharedStatus = status
        UserDefaults(suiteName: "group.net.mohome.hsm")?.set(status, forKey: Self.displayStatusKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// The widgets show when the last check was. An old green dot says little.
    static func noteCheckForWidgets() {
        if DemoMode.isEnabled { return }
        UserDefaults(suiteName: "group.net.mohome.hsm")?.set(Date(), forKey: "hsm.lastCheck")
    }

    // MARK: - Live data mutators (called by HomeViewModel refresh paths)

    func setChecking(_ id: UUID, _ checking: Bool) {
        if checking { checkingIDs.insert(id) } else { checkingIDs.remove(id) }
    }

    func setLive(_ live: ServiceLiveData, for id: UUID) {
        liveData[id] = live
        shareStatusWithWidgets()
    }

    func setMetrics(_ m: [ServiceMetric], for id: UUID) {
        metrics[id] = m
        MetricHistoryStore.shared.record(serviceID: id, metrics: m)
        saveMetrics()
    }

    /// Shows new colour rules at once. The next check brings back the app's own colour where a rule was removed.
    func recolor() {
        let rules = MetricColorRules.load()
        for (id, own) in rules {
            guard let id = UUID(uuidString: id), let list = metrics[id] else { continue }
            metrics[id] = list.map { $0.applying(own[$0.label]) }
        }
        saveMetrics()
    }

    /// Shows the results of a check in one publish cycle each. Leaves out a service that was
    /// removed, or checked again on its own, while the check was running.
    func apply(_ outcomes: [UUID: ServiceChecker.Outcome]) {
        var (allLive, allMetrics, allErrors) = (liveData, metrics, metricsError)
        let existing = Set(ServiceStore.shared.services.map(\.id))
        for (id, outcome) in outcomes where existing.contains(id) {
            if let new = outcome.live {
                if let own = liveData[id]?.lastChecked, own > new.lastChecked ?? .distantPast { continue }
                allLive[id] = new
            }
            if let new = outcome.metrics {
                allMetrics[id] = new
                MetricHistoryStore.shared.record(serviceID: id, metrics: new)
            }
            if case .set(let text) = outcome.error { allErrors[id] = text }
        }
        liveData     = allLive
        metrics      = allMetrics
        metricsError = allErrors
        shareStatusWithWidgets()
        saveMetrics()
    }

    func remove(id: UUID) {
        liveData.removeValue(forKey: id)
        metrics.removeValue(forKey: id)
        metricsError.removeValue(forKey: id)
        hiddenMetricLabels.removeValue(forKey: id)
        consecutiveFailures.removeValue(forKey: id)
        checkingIDs.remove(id)
        noAnswerAway.remove(id)
        signInProblems.remove(id)
        MetricHistoryStore.shared.remove(serviceID: id)
        saveMetrics()
    }

    func visibleMetrics(for id: UUID) -> [ServiceMetric] {
        let all = metrics[id] ?? []
        let hidden = hiddenMetricLabels[id] ?? []
        return hidden.isEmpty ? all : all.filter { !hidden.contains($0.label) }
    }

    func seed(from services: [Service]) {
        for s in services where liveData[s.id] == nil {
            liveData[s.id] = ServiceLiveData(status: s.status, latencyMs: s.latencyMs,
                                             httpStatusCode: s.httpStatusCode, lastChecked: s.lastChecked)
        }
        loadMetrics()
    }

    // MARK: - Metrics persistence

    /// Lightweight Codable mirror of ServiceMetric for disk storage.
    private struct PersistedMetric: Codable {
        var label: String
        var value: String
        var icon: String
        var colorName: String
        var isAlert: Bool
        /// Missing in files of older versions.
        var names: [String]?

        init(from metric: ServiceMetric) {
            self.label = metric.label
            self.value = metric.value
            self.icon = metric.icon
            self.colorName = PersistedMetric.colorToName(metric.color)
            self.isAlert = metric.isAlert
            self.names = metric.names.isEmpty ? nil : metric.names
        }

        func toServiceMetric() -> ServiceMetric {
            ServiceMetric(label: label, value: value, icon: icon,
                          color: PersistedMetric.nameToColor(colorName), isAlert: isAlert, names: names ?? [])
        }

        private static func colorToName(_ color: Color) -> String {
            if color == .red { return "red" }
            if color == .orange { return "orange" }
            if color == .yellow { return "yellow" }
            if color == .green { return "green" }
            if color == .blue { return "blue" }
            if color == .purple { return "purple" }
            if color == .pink { return "pink" }
            if color == .gray { return "gray" }
            if color == .secondary { return "secondary" }
            if color == .mint { return "mint" }
            if color == .cyan { return "cyan" }
            if color == .indigo { return "indigo" }
            if color == .brown { return "brown" }
            if color == .teal { return "teal" }
            return "primary"
        }

        private static func nameToColor(_ name: String) -> Color {
            switch name {
            case "red": return .red
            case "orange": return .orange
            case "yellow": return .yellow
            case "green": return .green
            case "blue": return .blue
            case "purple": return .purple
            case "pink": return .pink
            case "gray": return .gray
            case "secondary": return .secondary
            case "mint": return .mint
            case "cyan": return .cyan
            case "indigo": return .indigo
            case "brown": return .brown
            case "teal": return .teal
            default: return .primary
            }
        }
    }

    private static let appGroupMetricsFileURL: URL? = {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.net.mohome.hsm")?            .appendingPathComponent("lastKnownMetrics.json")
    }()

    private static let metricsFileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("lastKnownMetrics.json")
    }()

    private lazy var saver = DebouncedSaver { [weak self] in self?.writeMetricsFile() }

    private func saveMetrics() {
        saver.schedule()
    }

    /// Write metrics to disk immediately (used when the app is about to background).
    func flushMetricsToDisk() {
        saver.flush()
    }

    private func writeMetricsFile() {
        let encoded: [String: [PersistedMetric]] = metrics.reduce(into: [:]) { dict, pair in
            dict[pair.key.uuidString] = pair.value.map(PersistedMetric.init)
        }
        guard let data = try? JSONEncoder().encode(encoded) else { return }
        try? data.write(to: Self.metricsFileURL, options: .atomic)
        if let url = Self.appGroupMetricsFileURL {
            try? data.write(to: url, options: .atomic)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: "HSMServiceWidget")
        WidgetCenter.shared.reloadTimelines(ofKind: "HSMMonitorWidget")
    }

    private func loadMetrics() {
        // Migrate from UserDefaults if the file doesn't exist yet.
        if !FileManager.default.fileExists(atPath: Self.metricsFileURL.path),
           let legacy = UserDefaults.standard.data(forKey: metricsStorageKey) {
            try? legacy.write(to: Self.metricsFileURL, options: .atomic)
            UserDefaults.standard.removeObject(forKey: metricsStorageKey)
        }
        guard let data = try? Data(contentsOf: Self.metricsFileURL),
              let decoded = try? JSONDecoder().decode([String: [PersistedMetric]].self, from: data)
        else { return }
        for (key, persisted) in decoded {
            guard let uuid = UUID(uuidString: key), metrics[uuid] == nil else { continue }
            metrics[uuid] = persisted.map { $0.toServiceMetric() }
        }
    }
}
