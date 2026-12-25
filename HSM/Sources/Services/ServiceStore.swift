import Foundation
import Security
import os

/// Persists service metadata to an App Group UserDefaults container (shared with the widget)
/// and syncs it via iCloud KV store. Credentials are never synced - they stay in the local Keychain.
@MainActor
final class ServiceStore: ObservableObject {
    static let shared = ServiceStore()

    @Published private(set) var services: [Service] = []

    private let key = "hsm.services.v3"
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    /// Last-saved credential snapshot per service. Used to skip redundant Keychain writes
    /// on every `save()` (move/reorder/status updates don't touch creds, so we shouldn't
    /// hit `SecItem*` for every one).
    private var savedCredsSnapshot: [UUID: CredsTriple] = [:]
    private struct CredsTriple: Equatable {
        let apiKey: String?
        let username: String?
        let password: String?
    }
    private let icloud = NSUbiquitousKeyValueStore.default

    private let defaults = UserDefaults(suiteName: "group.net.mohome.hsm") ?? .standard

    // MARK: - Deletion tombstones
    //
    // `mergeFromiCloud` is otherwise a pure union merge (it only ever adds/updates services
    // it sees in the remote payload) — a device that already has a service locally has no way
    // to learn another device deleted it, so it keeps re-pushing it back to iCloud forever.
    // Deletions are tracked as explicit {id, deletedAt} tombstones, synced under their own key
    // and merged additively (unlike the services list, absence from a tombstone payload means
    // nothing — only *presence* triggers a removal), so a fresh device with an empty local list
    // never wipes anyone else's services: it has no tombstones of its own, and none of the
    // remote services it pulls are tombstoned either.
    private let tombstonesKey = "hsm.deletedServices.v1"
    private var tombstones: [UUID: Date] = [:]
    /// Tombstone snapshot as of the last iCloud push, gating pushes the same way
    /// `lastCloudDefinitions` gates the services push.
    private var lastCloudTombstones: [UUID: Date]?
    private struct Tombstone: Codable {
        let id: UUID
        let deletedAt: Date
    }
    /// How long a tombstone is kept around before being pruned. Long enough to reach any
    /// device that hasn't opened the app in a while; once pruned, a device that still has
    /// the service locally will simply stop getting it removed — by then every other device
    /// has long since dropped it too, so there's nothing left to resurrect it.
    private static let tombstoneRetention: TimeInterval = 90 * 24 * 60 * 60

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: icloud, queue: .main
        ) { [weak self] notification in
            guard let self, UserDefaults.standard.bool(forKey: "icloudSyncEnabled") else { return }
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            if reason == NSUbiquitousKeyValueStoreServerChange ||
               reason == NSUbiquitousKeyValueStoreInitialSyncChange {
                Task { @MainActor in self.mergeFromiCloud() }
            }
        }
        icloud.synchronize()
        loadTombstones()
        load()
    }

    func add(_ service: Service) {
        AppLogger.store.debug("Adding service: \(service.name, privacy: .public)")
        var new = service
        new.definitionRevision = Date()
        services.append(new)
        save()
    }

    func remove(at offsets: IndexSet) {
        for idx in offsets {
            AppLogger.store.debug("Removing service: \(self.services[idx].name, privacy: .public)")
            deleteCredentials(for: services[idx].id)
            tombstones[services[idx].id] = Date()
        }
        services.remove(atOffsets: offsets)
        save()
    }

    func remove(id: UUID) {
        if let svc = services.first(where: { $0.id == id }) {
            AppLogger.store.debug("Removing service by id: \(svc.name, privacy: .public)")
        }
        deleteCredentials(for: id)
        tombstones[id] = Date()
        services.removeAll { $0.id == id }
        save()
    }

    /// `update()` is called both for real definition edits (AddServiceView's edit flow) and
    /// for routine status refreshes (checkAndFetch writes latency/status through here too) —
    /// so it must tell the two apart to know whether to bump `definitionRevision`.
    func update(_ service: Service) {
        guard let idx = services.firstIndex(where: { $0.id == service.id }) else { return }
        var updated = service
        if Self.normalizedForComparison(services[idx]) != Self.normalizedForComparison(updated) {
            updated.definitionRevision = Date()
        } else {
            updated.definitionRevision = services[idx].definitionRevision
        }
        services[idx] = updated
        save()
    }

    /// Saves the results of checks in a single `@Published` assignment (one objectWillChange, one
    /// save). Takes over only the status fields: the user may have edited the service meanwhile.
    func batchUpdate(_ updates: [Service]) {
        var copy = services
        var changed = false
        for updated in updates {
            if let idx = copy.firstIndex(where: { $0.id == updated.id }) {
                copy[idx].status         = updated.status
                copy[idx].lastChecked    = updated.lastChecked
                copy[idx].latencyMs      = updated.latencyMs
                copy[idx].httpStatusCode = updated.httpStatusCode
                changed = true
            }
        }
        if changed {
            services = copy
            save()
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        services.move(fromOffsets: source, toOffset: destination)
        save()
    }

    func reorder(to ordered: [Service]) {
        services = ordered
        save()
    }

    /// Forces an immediate two-way reconcile with iCloud. Called when the user flips the
    /// "iCloud Sync" toggle back on, so this device catches up right away instead of waiting
    /// for the next status check (which is what would otherwise trigger the next `save()`)
    /// or the next externally-triggered change notification.
    func resyncWithiCloud() {
        icloud.synchronize()
        mergeFromiCloud()
        save()
    }

    /// DEMO: replaces the in-memory list without writing to Keychain or UserDefaults.
    /// Used only by `DemoMode` for App Store screenshots.
    func replaceForDemo(_ list: [Service]) {
        services = list
    }

    // MARK: - Persistence

    /// Trusted-host set as of the last session reset. Sessions are only torn down when this
    /// changes: save() runs after every status check, and invalidateAndCancel() on every save
    /// kills in-flight checks and defeats TLS/connection reuse.
    private var lastTrustedHosts: Set<String>?
    /// Definitions (volatile status fields zeroed) as of the last iCloud push. Status checks
    /// mutate only volatile fields, which must not each trigger a KV push — the KV store
    /// throttles frequent writers. Compared as structs (not re-encoded) so a routine
    /// status-only save stays cheap. Starts nil each launch, so the first save of a session
    /// always pushes once even if nothing changed — acceptable, since it's a single push.
    private var lastCloudDefinitions: [Service]?

    private func save() {
        AppLogger.store.debug("Saving \(self.services.count) service(s)")
        // Strip credentials before writing; push them to Keychain instead.
        let sanitized = services.map { s -> Service in
            saveCredentials(for: s)
            var copy = s
            copy.apiKey   = nil
            copy.username = nil
            copy.password = nil
            return copy
        }
        guard let data = try? encoder.encode(sanitized) else { return }
        // Write to UserDefaults (App Group suite when entitlements are active - see PAID_ACCOUNT above)
        defaults.set(data, forKey: key)
        syncTrustRegistryIfChanged()
        // Push to iCloud only when service definitions changed. The payload still carries the
        // volatile fields — this gates WHEN we push, not what. mergeFromiCloud resolves
        // conflicts using `definitionRevision`, NOT these volatile fields, so a device that
        // simply checks a service more often never "wins" a definition merge by accident.
        //
        // While the user has iCloud Sync disabled, `lastCloudDefinitions` is deliberately
        // left stale (not updated) so the accumulated diff is detected and pushed the moment
        // sync is re-enabled, rather than being silently absorbed as "no change."
        if UserDefaults.standard.bool(forKey: "icloudSyncEnabled") {
            let definitions = Self.definitionsOnly(sanitized)
            if definitions != lastCloudDefinitions {
                lastCloudDefinitions = definitions
                icloud.set(data, forKey: key)
                icloud.synchronize()
            }
        }
        persistTombstones()
    }

    /// Prunes expired tombstones, writes the remainder locally, and pushes to iCloud when
    /// they've changed since the last push (same gating pattern as the services list).
    private func persistTombstones() {
        let cutoff = Date().addingTimeInterval(-Self.tombstoneRetention)
        tombstones = tombstones.filter { $0.value > cutoff }
        let list = tombstones.map { Tombstone(id: $0.key, deletedAt: $0.value) }
        guard let data = try? encoder.encode(list) else { return }
        defaults.set(data, forKey: tombstonesKey)
        guard UserDefaults.standard.bool(forKey: "icloudSyncEnabled") else { return }
        if tombstones != lastCloudTombstones {
            lastCloudTombstones = tombstones
            icloud.set(data, forKey: tombstonesKey)
            icloud.synchronize()
        }
    }

    private func loadTombstones() {
        guard let data = defaults.data(forKey: tombstonesKey),
              let list = try? decoder.decode([Tombstone].self, from: data)
        else { return }
        let cutoff = Date().addingTimeInterval(-Self.tombstoneRetention)
        tombstones = Dictionary(list.filter { $0.deletedAt > cutoff }.map { ($0.id, $0.deletedAt) }, uniquingKeysWith: max)
    }

    /// Reloads the TLS-trust registry and invalidates URLSessions, but only when the set of
    /// user-trusted hosts actually changed. The session reset is a security requirement:
    /// iOS must not resume a cached TLS session from a time when allowSelfSignedCert was
    /// enabled, bypassing the auth challenge.
    private func syncTrustRegistryIfChanged() {
        let trustedHosts = Set(services.flatMap(\.trustedHosts))
        guard trustedHosts != lastTrustedHosts else { return }
        lastTrustedHosts = trustedHosts
        InsecureTrustRegistry.shared.reload(from: services)
        Task { await PingService.shared.resetSessions() }
        IntegrationHTTP.resetSession()
    }

    /// Zeroes volatile status fields so two services/lists compare equal iff their
    /// user-editable definitions are the same. Used both to gate iCloud pushes and (per-service)
    /// inside `update()` to decide whether an edit actually touched the definition.
    private static func normalizedForComparison(_ s: Service) -> Service {
        var copy = s
        copy.status             = .unknown
        copy.lastChecked        = nil
        copy.latencyMs          = nil
        copy.httpStatusCode     = nil
        copy.definitionRevision = nil
        return copy
    }

    private static func definitionsOnly(_ list: [Service]) -> [Service] {
        list.map(normalizedForComparison)
    }

    private func mergeFromiCloud() {
        // Pull remote tombstones first (union with local — a tombstone is never removed by
        // merging, only added or its timestamp bumped) so they can filter the services merge
        // below regardless of whether the deleting device's push has arrived yet.
        if let tData = icloud.data(forKey: tombstonesKey),
           let remoteTombstones = try? decoder.decode([Tombstone].self, from: tData) {
            for t in remoteTombstones {
                tombstones[t.id] = max(tombstones[t.id] ?? .distantPast, t.deletedAt)
            }
        }

        guard let data = icloud.data(forKey: key),
              let remote = try? decoder.decode([Service].self, from: data)
        else {
            persistTombstones()
            return
        }

        var merged = services
        for var remoteService in remote {
            remoteService.apiKey   = KeychainHelper.load(account: keychainKey("apikey",   id: remoteService.id))
            remoteService.username = KeychainHelper.load(account: keychainKey("username", id: remoteService.id))
            remoteService.password = KeychainHelper.load(account: keychainKey("password", id: remoteService.id))

            if let localIdx = merged.firstIndex(where: { $0.id == remoteService.id }) {
                let local = merged[localIdx]
                // Resolve using `definitionRevision`, NOT `lastChecked`: lastChecked advances
                // on every status poll independent of definition edits, so a device that
                // simply checks a service more often would otherwise always "win" and starve
                // definition edits made on other devices.
                let useRemote: Bool
                switch (local.definitionRevision, remoteService.definitionRevision) {
                case (.none, .some): useRemote = true
                case (.some, .none): useRemote = false
                case (.some(let l), .some(let r)): useRemote = r > l
                case (.none, .none): useRemote = false
                }
                if useRemote {
                    var updated = remoteService.keepingNewerFields(of: local)
                    updated.status         = local.status
                    updated.latencyMs      = local.latencyMs
                    updated.lastChecked    = local.lastChecked
                    updated.httpStatusCode = local.httpStatusCode
                    merged[localIdx] = updated
                }
            } else {
                // Never inherit another device's live status for a service new to THIS device.
                // "online" is a per-device, per-network-path assessment (this device may not even
                // be able to reach it), so treating a synced status as an established local
                // baseline lets the very first local check — which on a fresh install commonly
                // fails simply because the Local Network permission prompt hasn't been resolved
                // yet — read as a genuine "went offline" transition and fire a false notification
                // before this device has ever verified anything itself.
                var newService = remoteService
                newService.status         = .unknown
                newService.lastChecked    = nil
                newService.latencyMs      = nil
                newService.httpStatusCode = nil
                merged.append(newService)
            }
        }

        // Drop anything tombstoned — covers both a service just adopted from `remote` above
        // and one this device already had locally that another device deleted, whose smaller
        // array may not even have reached this device yet. An edit made after the deletion
        // (definitionRevision newer than the tombstone) wins over the tombstone, so a
        // delete/re-add race resolves in favor of the re-add rather than silently vanishing.
        merged.removeAll { svc in
            guard let deletedAt = tombstones[svc.id] else { return false }
            return (svc.definitionRevision ?? .distantPast) <= deletedAt
        }

        services = merged
        // A remote merge can introduce or remove trusted hosts — keep the registry current.
        syncTrustRegistryIfChanged()
        let sanitized = merged.map { s -> Service in
            var copy = s; copy.apiKey = nil; copy.username = nil; copy.password = nil; return copy
        }
        if let data = try? encoder.encode(sanitized) {
            defaults.set(data, forKey: key)
            // Local now matches the cloud; record that so the next status-only save
            // doesn't echo a push back.
            lastCloudDefinitions = Self.definitionsOnly(sanitized)
        }
        persistTombstones()
    }

    private func load() {
        // Migrate any data written to UserDefaults.standard before App Group was added
        if defaults.data(forKey: key) == nil,
           let legacy = UserDefaults.standard.data(forKey: key) {
            defaults.set(legacy, forKey: key)
        }

        guard
            let data = defaults.data(forKey: key),
            let decoded = try? decoder.decode([Service].self, from: data)
        else {
            AppLogger.store.info("No persisted services found, loading sample data")
            services = Self.sampleServices
            // Keep the trust registry in sync even on the empty path so it never lags
            // behind `services` on a code path that skips `save()`.
            InsecureTrustRegistry.shared.reload(from: services)
            return
        }
        // Restore credentials from Keychain, falling back to any value still in UserDefaults JSON
        // (migration path for users upgrading from a build that stored credentials in UserDefaults).
        services = decoded.map { s in
            var copy = s
            copy.apiKey   = KeychainHelper.load(account: keychainKey("apikey",    id: s.id))
                         ?? legacyKeychainLoad(account: keychainKey("apikey",    id: s.id))
                         ?? s.apiKey
            copy.username = KeychainHelper.load(account: keychainKey("username",  id: s.id))
                         ?? legacyKeychainLoad(account: keychainKey("username",  id: s.id))
                         ?? s.username
            copy.password = KeychainHelper.load(account: keychainKey("password",  id: s.id))
                         ?? legacyKeychainLoad(account: keychainKey("password",  id: s.id))
                         ?? s.password
            return copy
        }
        AppLogger.store.info("Loaded \(self.services.count) service(s) from storage")
        // Older builds kept the list, credentials included, in the standard defaults. The App
        // Group copy has replaced it, so do not leave the old one behind.
        if defaults != UserDefaults.standard { UserDefaults.standard.removeObject(forKey: key) }
        // Persist immediately so any migrated credentials land in the new Keychain format
        // and are removed from UserDefaults.
        save()
    }

    /// Reads keychain items stored by older builds that did not set kSecAttrService.
    private func legacyKeychainLoad(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String:       kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String:  kSecMatchLimitOne,
            kSecReturnData as String:  true
        ]
        var result: AnyObject?
        guard Security.SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Keychain helpers

    private func keychainKey(_ field: String, id: UUID) -> String {
        "hsm.\(field).\(id.uuidString)"
    }

    private func saveCredentials(for service: Service) {
        let id = service.id
        let current = CredsTriple(
            apiKey:   service.apiKey?.isEmpty   == false ? service.apiKey   : nil,
            username: service.username?.isEmpty == false ? service.username : nil,
            password: service.password?.isEmpty == false ? service.password : nil
        )
        if savedCredsSnapshot[id] == current { return }

        let prev = savedCredsSnapshot[id]
        if current.apiKey != prev?.apiKey {
            if let v = current.apiKey { KeychainHelper.save(v, account: keychainKey("apikey", id: id)) }
            else                      { KeychainHelper.delete(account: keychainKey("apikey", id: id)) }
        }
        if current.username != prev?.username {
            if let v = current.username { KeychainHelper.save(v, account: keychainKey("username", id: id)) }
            else                        { KeychainHelper.delete(account: keychainKey("username", id: id)) }
        }
        if current.password != prev?.password {
            if let v = current.password { KeychainHelper.save(v, account: keychainKey("password", id: id)) }
            else                        { KeychainHelper.delete(account: keychainKey("password", id: id)) }
        }
        savedCredsSnapshot[id] = current
    }

    private func deleteCredentials(for id: UUID) {
        KeychainHelper.delete(account: keychainKey("apikey",   id: id))
        KeychainHelper.delete(account: keychainKey("username", id: id))
        KeychainHelper.delete(account: keychainKey("password", id: id))
        savedCredsSnapshot.removeValue(forKey: id)
    }

    private static let sampleServices: [Service] = []
}
