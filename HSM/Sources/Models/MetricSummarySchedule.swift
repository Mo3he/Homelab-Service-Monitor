import Foundation

/// A user-configured summary notification covering one or more services.
struct MetricSummarySchedule: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    /// User-visible name shown as the notification title.
    var name: String
    /// Services included in this summary.
    var serviceIDs: [UUID]
    /// Cached display names for services (used when a service is later deleted).
    var serviceNames: [String]
    /// Metric labels to include from each service. Empty = all metrics (up to 5 per service).
    var metricLabels: [String]
    var scheduleType: ScheduleType
    var isEnabled: Bool = true

    enum ScheduleType: Codable, Equatable, Hashable {
        case daily(hour: Int, minute: Int)
        case interval(hours: Int)

        /// The hours of the day for "every N hours", counted from 8:00. Fixed times, because a
        /// countdown would start again each time the app is opened, and might never end.
        static func hoursOfDay(every hours: Int) -> [Int] {
            stride(from: 0, to: 24, by: max(1, min(hours, 24))).map { (8 + $0) % 24 }.sorted()
        }

        var displayName: String {
            switch self {
            case .daily(let h, let m):
                let date = Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
                return "Daily at " + date.formatted(date: .omitted, time: .shortened)
            case .interval(let h):
                return h == 1 ? "Every hour" : "Every \(h) hours"
            }
        }
    }
}
