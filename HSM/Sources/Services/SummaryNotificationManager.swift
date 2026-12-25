import Foundation
import UserNotifications

/// Manages scheduling and content for summary notifications.
@MainActor
final class SummaryNotificationManager {
    static let shared = SummaryNotificationManager()
    private init() {}

    private let storageKey = "hsm.summarySchedules"

    var schedules: [MetricSummarySchedule] {
        get {
            guard let data = UserDefaults.standard.data(forKey: storageKey),
                  let decoded = try? JSONDecoder().decode([MetricSummarySchedule].self, from: data)
            else { return [] }
            return decoded
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: storageKey)
            Task { await rescheduleAll() }
        }
    }

    // MARK: - Scheduling

    private var lastPlanned: Date?

    /// Call after a check, so that the next summary has the latest values. Not more often than
    /// every 10 minutes.
    func valuesChanged() async {
        if DemoMode.isEnabled { return }
        if let lastPlanned, Date().timeIntervalSince(lastPlanned) < 600 { return }
        await rescheduleAll()
    }

    /// Cancel and re-create all UNNotificationRequests from current schedules.
    func rescheduleAll() async {
        lastPlanned = Date()
        let center = UNUserNotificationCenter.current()

        // Remove all existing summary notifications
        let pending = await center.pendingNotificationRequests()
        let ids = pending.filter { $0.identifier.hasPrefix("summary-") }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: ids)

        let enabled = schedules.filter(\.isEnabled)
        guard !enabled.isEmpty else { return }

        // Only prompt for authorization if it's still undetermined; otherwise honor the
        // existing setting. Repeatedly calling requestAuthorization on every schedule write
        // is noisy and pointless once the user has answered.
        guard await ensureAuthorization(center: center) else { return }

        let services = ServiceStore.shared.services
        let liveMetrics = LiveDataStore.shared.metrics

        for schedule in enabled {
            let content = buildContent(for: schedule, services: services, liveMetrics: liveMetrics)
            for (number, time) in times(for: schedule.scheduleType).enumerated() {
                let request = UNNotificationRequest(
                    identifier: "summary-\(schedule.id.uuidString)-\(number)",
                    content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: time, repeats: true)
                )
                try? await center.add(request)
            }
        }
    }

    private func ensureAuthorization(center: UNUserNotificationCenter) async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: - Content building

    private func buildContent(for schedule: MetricSummarySchedule,
                              services: [Service],
                              liveMetrics: [UUID: [ServiceMetric]]) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = schedule.name

        // Collect matching services
        let matchedServices = schedule.serviceIDs.compactMap { id in
            services.first(where: { $0.id == id })
        }

        if matchedServices.isEmpty {
            content.body = "No data available."
            content.interruptionLevel = .passive
            return content
        }

        var bodyLines: [String] = []
        var problems: [String] = []   // first, because a banner shows only the first lines
        var totalAlerts = 0
        var oldestCheck: Date?
        let live = LiveDataStore.shared

        for service in matchedServices {
            // Its values are from before: say what is wrong instead.
            let problem = live.restingStatus(for: service) == .offline ? "offline"
                        : live.metricsError[service.id] != nil ? "no current values" : nil
            if let problem {
                problems.append("\(service.name): \(problem)")
                continue
            }
            if let checked = live.liveData[service.id]?.lastChecked {
                oldestCheck = min(oldestCheck ?? checked, checked)
            }
            let allMetrics = liveMetrics[service.id] ?? []
            totalAlerts += allMetrics.filter(\.isAlert).count

            let metricsToShow: [ServiceMetric]
            if schedule.metricLabels.isEmpty {
                metricsToShow = Array(allMetrics.prefix(matchedServices.count > 1 ? 3 : 5))
            } else {
                metricsToShow = allMetrics.filter { schedule.metricLabels.contains($0.label) }
            }

            if metricsToShow.isEmpty {
                // A plain web address has no values, only a status.
                bodyLines.append("\(service.name): " + (live.restingStatus(for: service) == .online ? "online" : "no data"))
            } else {
                let metricStr = metricsToShow.map { "\($0.label): \($0.value)" }.joined(separator: ", ")
                if matchedServices.count > 1 {
                    bodyLines.append("\(service.name): \(metricStr)")
                } else {
                    bodyLines.append(metricStr)
                }
            }
        }

        // iOS shows this text later, and the app cannot check at that moment.
        if let oldestCheck {
            bodyLines.append("Checked " + oldestCheck.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
        }
        content.body = (problems + bodyLines).joined(separator: "\n")
        content.sound = .default

        if totalAlerts > 0 {
            content.badge = totalAlerts as NSNumber
            content.interruptionLevel = .timeSensitive
        } else {
            content.interruptionLevel = .active   // asked for by the user: show it
        }

        return content
    }

    // MARK: - Times

    private func times(for type: MetricSummarySchedule.ScheduleType) -> [DateComponents] {
        switch type {
        case .daily(let hour, let minute):
            return [DateComponents(hour: hour, minute: minute)]
        case .interval(1):
            return [DateComponents(minute: 0)]
        case .interval(let hours):
            return MetricSummarySchedule.ScheduleType.hoursOfDay(every: hours).map { DateComponents(hour: $0, minute: 0) }
        }
    }
}
