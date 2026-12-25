import Foundation

/// Until 1.1.2 every single check was stored. Only read once, to take the history over.
private struct UptimeRecord: Codable {
    let timestamp: Date
    let isOnline: Bool
}

/// Counts per service how many checks found it online, for up to 31 days. On this device only.
@MainActor
final class UptimeStore {
    static let shared = UptimeStore()
    private init() { load() }

    private var logs: [UUID: UptimeLog] = [:]

    // MARK: - Record

    func record(serviceID: UUID, status: ServiceStatus) {
        logs[serviceID, default: UptimeLog()].add(online: status == .online, at: Date())
        scheduleSave()
    }

    /// DEMO: insert a check with an explicit timestamp (used by `DemoMode` only).
    func recordDemo(serviceID: UUID, status: ServiceStatus, timestamp: Date) {
        logs[serviceID, default: UptimeLog()].add(online: status == .online, at: timestamp)
    }

    // MARK: - Query

    /// When this service was first checked, as far as the counts go back.
    func firstRecord(for serviceID: UUID) -> Date? { logs[serviceID]?.first }

    /// Uptime percentage for this service over the last `days` days.
    /// Returns nil if there are fewer than 2 checks in that time.
    func uptimePercent(for serviceID: UUID, days: Int) -> Double? { logs[serviceID]?.percent(days: days) }

    // MARK: - Lifecycle

    func clearAll() {
        logs = [:]
        save()
    }

    func remove(serviceID: UUID) {
        logs.removeValue(forKey: serviceID)
        save()
    }

    // MARK: - Persistence (file-based)

    private lazy var saver = DebouncedSaver { [weak self] in self?.save() }

    private func scheduleSave() {
        saver.schedule()
    }

    /// Write pending counts immediately (app backgrounding / BG task about to suspend).
    func flush() {
        saver.flush()
    }

    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    private let fileURL = folder.appendingPathComponent("hsm_uptime_hours.json")
    private let oldFileURL = folder.appendingPathComponent("hsm_uptime.json")

    @discardableResult
    private func save() -> Bool {
        let encoded = Dictionary(uniqueKeysWithValues: logs.map { ($0.key.uuidString, $0.value) })
        guard let data = try? JSONEncoder().encode(encoded) else { return false }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        return (try? data.write(to: fileURL, options: .atomic)) != nil
    }

    private func load() {
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: UptimeLog].self, from: data) {
            logs = Dictionary(uniqueKeysWithValues: decoded.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
            return
        }
        guard let data = try? Data(contentsOf: oldFileURL),
              let old = try? JSONDecoder().decode([String: [UptimeRecord]].self, from: data) else { return }
        for (key, records) in old {
            guard let id = UUID(uuidString: key), !records.isEmpty else { continue }
            var log = UptimeLog()
            for record in records { log.add(online: record.isOnline, at: record.timestamp) }
            logs[id] = log
        }
        if save() { try? FileManager.default.removeItem(at: oldFileURL) }
    }
}
