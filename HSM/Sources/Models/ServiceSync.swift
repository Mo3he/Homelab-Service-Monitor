import Foundation

/// The rules for combining this device's services with the copy in iCloud. `ServiceStore` does the
/// reading and writing.
///
/// Every device must come to the same result, whatever the order in which they sync, and a device
/// with an old list must never undo what another one did. So nothing is written to iCloud without
/// combining it with what is there first.
enum ServiceSync {
    /// A service that was deleted. The list alone cannot tell "deleted" from "not known here".
    struct Deletion: Codable, Equatable {
        let id: UUID
        let deletedAt: Date
    }

    /// Deletions do not expire: a device that was not used for a long time still has the service and
    /// would bring it back. Only the number is limited, as iCloud gives an app 1 MB (one takes about 80 bytes).
    static let maxDeletions = 1000

    /// The deletions of both sides, the latest date for each.
    static func combine(_ a: [UUID: Date], _ b: [UUID: Date]) -> [UUID: Date] {
        let all = a.merging(b, uniquingKeysWith: max)
        guard all.count > maxDeletions else { return all }
        let newest = all.sorted { ($0.value, $0.key.uuidString) > ($1.value, $1.key.uuidString) }
        return Dictionary(uniqueKeysWithValues: newest.prefix(maxDeletions).map { ($0.key, $0.value) })
    }

    /// A service that was added again or edited after the deletion stays.
    static func isDeleted(_ service: Service, _ deletions: [UUID: Date]) -> Bool {
        guard let deletedAt = deletions[service.id] else { return false }
        return (service.definitionRevision ?? .distantPast) <= deletedAt
    }

    /// `definitionRevision` decides, not `lastChecked`: that one advances with every check, so the
    /// device that checks most often would always win.
    static func isNewer(_ a: Service, than b: Service) -> Bool {
        (a.definitionRevision ?? .distantPast) > (b.definitionRevision ?? .distantPast)
    }

    /// This device's list after taking over what is newer in iCloud. Keeps the order of this device.
    static func merge(local: [Service], remote: [Service], deletions: [UUID: Date]) -> [Service] {
        var merged = local
        for remoteService in remote {
            if let index = merged.firstIndex(where: { $0.id == remoteService.id }) {
                let own = merged[index]
                guard isNewer(remoteService, than: own) else { continue }
                var updated = remoteService.keepingNewerFields(of: own)
                updated.status         = own.status
                updated.latencyMs      = own.latencyMs
                updated.lastChecked    = own.lastChecked
                updated.httpStatusCode = own.httpStatusCode
                merged[index] = updated
            } else {
                // Never take over the status another device saw: this one may not even reach the
                // service, and its first check would then report a false "went offline".
                var new = remoteService
                new.status         = .unknown
                new.lastChecked    = nil
                new.latencyMs      = nil
                new.httpStatusCode = nil
                merged.append(new)
            }
        }
        return merged.filter { !isDeleted($0, deletions) }
    }

    /// Whether the list in iCloud is out of date compared with `merged`: it has a deleted service,
    /// misses one or has an older version of one. A different order does not count, otherwise two
    /// devices with a different order would keep overwriting each other.
    static func isOutdated(remote: [Service], comparedWith merged: [Service]) -> Bool {
        let remoteByID = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard Set(remoteByID.keys) == Set(merged.map(\.id)) else { return true }
        return merged.contains { service in
            remoteByID[service.id].map { isNewer(service, than: $0) } ?? true
        }
    }
}
