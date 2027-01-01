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
    // The list alone cannot tell another device that a service was deleted: a device that still has
    // it would keep bringing it back. So deletions are kept as {id, deletedAt}, synced under their
    // own key. They are only ever added up (see `ServiceSync`), and only their presence removes a
    // service, so a new device with an empty list never wipes anyone else's services.
    private let tombstonesKey = "hsm.deletedServices.v1"
    private var tombstones: [UUID: Date] = [:]

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: icloud, queue: .main
        ) { [weak self] notification in
            guard let self, UserDefaults.standard.bool(forKey: "icloudSyncEnabled") else { return }
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            if reason == NSUbiquitousKeyValueStoreServerChange ||
               reason == NSUbiquitousKeyValueStoreInitialSyncChange {
                Task { @MainActor in self.syncWithiCloud() }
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
        syncWithiCloud()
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
    /// Definitions (volatile status fields zeroed) as of the last sync with iCloud. Status checks
    /// change only volatile fields, which must not each trigger a push: iCloud throttles frequent
    /// writers. Starts nil at each launch, so that `load()` syncs once.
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
        persistTombstones()
        // While the user has iCloud Sync disabled, `lastCloudDefinitions` is deliberately left
        // stale, so that the changes are found when sync is enabled again.
        guard UserDefaults.standard.bool(forKey: "icloudSyncEnabled") else { return }
        let definitions = Self.definitionsOnly(sanitized)
        guard definitions != lastCloudDefinitions else { return }
        // At launch nothing was changed here yet: this list may be old, so it is only combined.
        syncWithiCloud(changedHere: lastCloudDefinitions != nil)
    }

    private func persistTombstones() {
        guard let data = try? encoder.encode(tombstoneList) else { return }
        defaults.set(data, forKey: tombstonesKey)
    }

    private var tombstoneList: [ServiceSync.Deletion] {
        tombstones.map { ServiceSync.Deletion(id: $0.key, deletedAt: $0.value) }
    }

    private func decodeTombstones(_ data: Data?) -> [UUID: Date] {
        guard let data, let list = try? decoder.decode([ServiceSync.Deletion].self, from: data) else { return [:] }
        return Dictionary(list.map { ($0.id, $0.deletedAt) }, uniquingKeysWith: max)
    }

    private func loadTombstones() {
        tombstones = decodeTombstones(defaults.data(forKey: tombstonesKey))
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

    /// Combines this device's list and deletions with those in iCloud, and writes to iCloud only
    /// what is out of date there. Always reads before it writes: a device that was away for a while
    /// used to overwrite the newer list, and the deletions of the other devices, with its own.
    /// `changedHere`: the user just changed the list, so also push what `isOutdated` leaves out (the order).
    private func syncWithiCloud(changedHere: Bool = false) {
        let remoteTombstones = decodeTombstones(icloud.data(forKey: tombstonesKey))
        tombstones = ServiceSync.combine(tombstones, remoteTombstones)
        persistTombstones()

        let remoteData = icloud.data(forKey: key)
        let remote = remoteData.flatMap { try? decoder.decode([Service].self, from: $0) }
        let own = Set(services.map(\.id))
        let merged = ServiceSync.merge(local: services, remote: remote ?? [], deletions: tombstones).map { service in
            // Credentials are never in the list; they come from the Keychain.
            guard !own.contains(service.id) || service.definitionRevision != definitionRevision(of: service.id) else { return service }
            var copy = service
            copy.apiKey   = KeychainHelper.load(account: keychainKey("apikey",   id: service.id))
            copy.username = KeychainHelper.load(account: keychainKey("username", id: service.id))
            copy.password = KeychainHelper.load(account: keychainKey("password", id: service.id))
            return copy
        }
        if merged != services {
            services = merged
            // Can bring or remove trusted hosts.
            syncTrustRegistryIfChanged()
        }

        let sanitized = merged.map { s -> Service in
            var copy = s; copy.apiKey = nil; copy.username = nil; copy.password = nil; return copy
        }
        guard let data = try? encoder.encode(sanitized) else { return }
        defaults.set(data, forKey: key)
        lastCloudDefinitions = Self.definitionsOnly(sanitized)

        var pushed = false
        // A list that cannot be read may come from a newer version: leave it until the user changes something.
        let isUnreadable = remoteData != nil && remote == nil
        if changedHere || (!isUnreadable && ServiceSync.isOutdated(remote: remote ?? [], comparedWith: merged)) {
            icloud.set(data, forKey: key)
            pushed = true
        }
        if tombstones != remoteTombstones, let data = try? encoder.encode(tombstoneList) {
            icloud.set(data, forKey: tombstonesKey)
            pushed = true
        }
        if pushed { icloud.synchronize() }
    }

    private func definitionRevision(of id: UUID) -> Date? {
        services.first { $0.id == id }?.definitionRevision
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
