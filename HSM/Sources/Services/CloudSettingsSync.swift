import Foundation
import WidgetKit

/// Mirrors configuration stored in `UserDefaults.standard` to the iCloud KV store so
/// settings, notification schedules, and view customization follow the user across devices.
///
/// The service list has its own richer merge in `ServiceStore`, and metric alert rules
/// sync inside `MetricAlertStore`; this class handles everything else via a key whitelist.
/// Device-specific keys (appearance, biometrics, background-refresh cadence, onboarding)
/// are intentionally NOT synced.
///
/// Conflict resolution is last-writer-wins per key: every push writes a wall-clock
/// timestamp to `<key>#ts` in the KV store, and the timestamp of the last value this
/// device pushed or adopted is kept in UserDefaults under `hsm.cloudSync.ts.<key>`.
/// A remote value is only applied when its timestamp is strictly newer.
@MainActor
final class CloudSettingsSync {
    static let shared = CloudSettingsSync()

    /// Posted after remote values have been written into UserDefaults.
    /// `userInfo[CloudSettingsSync.changedKeysUserInfoKey]` is the `[String]` of applied keys.
    nonisolated static let didApplyRemoteChanges = Notification.Name("net.mohome.hsm.cloudSettingsDidApply")
    nonisolated static let changedKeysUserInfoKey = "changedKeys"

    /// UserDefaults keys mirrored to iCloud. Values must be property-list types.
    nonisolated static let syncedKeys: [String] = [
        "autoRefreshInterval",
        "globalOfflineNotificationsEnabled",
        "globalRecoveryNotificationsEnabled",
        "historyRetentionDays",
        "requestTimeoutSeconds",
        "retryCountBeforeOffline",
        "hsm.groupOrder",
        "hsm.metricOrder",
        "hsm.hiddenMetrics",
        "hsm.metricColors",
        "hsm.problemsFirst",
        "hsm.summarySchedules"
    ]

    /// Keys with no `UserDefaults.register()` fallback (see HSMApp.init), so a non-nil local
    /// value unambiguously means something explicitly set it — never a registered default
    /// masquerading as a real value. These get two extra protections in `pullRemote` beyond
    /// plain last-writer-wins (mirroring MetricAlertStore's "local wins on collision"):
    /// (1) on this device's very first sync, prefer the local value over whatever's already in
    /// iCloud, and (2) at any time, never let an empty remote value overwrite a non-empty local
    /// one — otherwise a user's real customization could be silently discarded just because
    /// another device (e.g. one mid-fresh-install) synced first or pushed before it had a
    /// chance to adopt this device's value itself.
    nonisolated private static let preferLocalOnFirstSyncKeys: Set<String> = [
        "globalOfflineNotificationsEnabled",
        "hsm.groupOrder", "hsm.metricOrder", "hsm.hiddenMetrics", "hsm.summarySchedules"
    ]
    /// Exception to (1): the order in iCloud is one that the user made, so a device that joins takes it over.
    nonisolated private static let preferCloudOnFirstSyncKeys: Set<String> = ["hsm.groupOrder"]

    private let defaults = UserDefaults.standard
    private let groupDefaults = UserDefaults(suiteName: "group.net.mohome.hsm")
    private let icloud = NSUbiquitousKeyValueStore.default

    /// Last value pushed to (or adopted from) iCloud per key, used to detect local edits
    /// from the firehose that is `UserDefaults.didChangeNotification`.
    private var lastSynced: [String: Any] = [:]
    private var isApplyingRemote = false
    private var started = false
    /// False until iCloud was read once. Writing before that put the old values of this device over newer ones,
    /// and a device without a group order even deleted the one in iCloud.
    private var hasPulled = false
    /// The values at launch, to notice what the user changes before iCloud was read.
    private var atLaunch: [String: Any] = [:]

    private init() {}

    func start() {
        guard !started else { return }
        started = true

        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: icloud, queue: .main
        ) { [weak self] notification in
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            let changed = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
            guard reason == NSUbiquitousKeyValueStoreServerChange ||
                  reason == NSUbiquitousKeyValueStoreInitialSyncChange ||
                  reason == NSUbiquitousKeyValueStoreAccountChange else { return }
            Task { @MainActor in self?.pullRemote(changedKeys: changed) }
        }

        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.pushLocalChanges() }
        }

        // Seeding the snapshot from the CLOUD values (not local) is what makes the push pass
        // below upload local settings iCloud has never seen — e.g. the first run of this
        // build on an existing install.
        for key in Self.syncedKeys {
            lastSynced[key] = icloud.object(forKey: key)
            atLaunch[key] = defaults.object(forKey: key)
        }
        icloud.synchronize()
        // Give iCloud a brief window to deliver any already-existing remote values (the
        // external-change observer above is already registered, so a same-window
        // InitialSyncChange still updates `lastSynced` via pullRemote) before this device
        // pushes its own local values. Without this, a UserDefaults.register() fallback
        // (indistinguishable from a real explicit value once read via `object(forKey:)`) can
        // race a genuine value from another device and, if it lands a later timestamp,
        // permanently overwrite it.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            self.pullRemote(changedKeys: nil)   // adopts newer remote values, updating the snapshot
            self.hasPulled = true
            self.pushLocalChanges()             // uploads keys where local still differs from cloud
        }
    }

    // MARK: - Push (local -> iCloud)

    private func pushLocalChanges() {
        guard hasPulled, !isApplyingRemote, UserDefaults.standard.bool(forKey: "icloudSyncEnabled") else { return }
        var pushed = false
        for key in Self.syncedKeys {
            let current = defaults.object(forKey: key)
            // The app never removes one of these: nothing here only means that this device has no choice of its own.
            guard let current, !Self.plistEqual(current, lastSynced[key]) else { continue }
            let now = Date().timeIntervalSince1970
            icloud.set(current, forKey: key)
            icloud.set(now, forKey: Self.remoteTimestampKey(key))
            defaults.set(now, forKey: Self.localTimestampKey(key))
            lastSynced[key] = current
            pushed = true
            AppLogger.sync.debug("Pushed \(key, privacy: .public) to iCloud")
        }
        if pushed { icloud.synchronize() }
    }

    // MARK: - Pull (iCloud -> local)

    /// Applies remote values whose timestamp is newer than what this device last synced.
    /// `changedKeys` narrows the scan when provided by the external-change notification.
    private func pullRemote(changedKeys: [String]?) {
        guard UserDefaults.standard.bool(forKey: "icloudSyncEnabled") else { return }
        var candidates = Self.syncedKeys
        if let changedKeys {
            let normalized = Set(changedKeys.map { $0.hasSuffix("#ts") ? String($0.dropLast(3)) : $0 })
            candidates = candidates.filter { normalized.contains($0) }
        }

        var applied: [String] = []
        for key in candidates {
            let remoteTs = icloud.double(forKey: Self.remoteTimestampKey(key))
            let localTs = defaults.double(forKey: Self.localTimestampKey(key))
            guard let remoteValue = icloud.object(forKey: key) else { continue }
            guard remoteTs > localTs || defaults.object(forKey: key) == nil else { continue }
            // Changed since the launch: newer than anything in iCloud. The push that follows sends it.
            if !hasPulled, !Self.plistEqual(defaults.object(forKey: key), atLaunch[key]) { continue }
            if Self.preferLocalOnFirstSyncKeys.contains(key) {
                let localValue = defaults.object(forKey: key)
                if localTs == 0, localValue != nil,
                   !Self.preferCloudOnFirstSyncKeys.contains(key) || Self.isEffectivelyEmpty(remoteValue) {
                    // First sync for this key, and this device already has an explicit value —
                    // keep it. pushLocalChanges(), called right after pullRemote in start(),
                    // pushes it out with a fresh timestamp so it wins on other devices too.
                    continue
                }
                // Never let an empty/default remote value erase a real customization, no matter
                // whose timestamp is newer: there's no UI action that produces an empty group
                // order, metric order, hidden-metrics set, or schedule list, so an empty value
                // arriving from another device only ever means "that device has no preference
                // yet" — e.g. a fresh install that pushed before it had a chance to adopt this
                // device's real value. This is a second, timestamp-independent layer on top of
                // the first-sync guard above, since a device that already synced once (localTs
                // != 0) isn't covered by it but is just as vulnerable to this.
                if Self.isEffectivelyEmpty(remoteValue), !Self.isEffectivelyEmpty(localValue) {
                    continue
                }
            }
            isApplyingRemote = true
            defaults.set(remoteValue, forKey: key)
            atLaunch[key] = remoteValue
            defaults.set(remoteTs, forKey: Self.localTimestampKey(key))
            isApplyingRemote = false
            lastSynced[key] = remoteValue
            applied.append(key)
            AppLogger.sync.info("Applied remote \(key, privacy: .public) from iCloud")
        }
        guard !applied.isEmpty else { return }

        // Keep the widget's copy of hidden metrics in step (HomeViewModel dual-writes this key).
        if applied.contains("hsm.hiddenMetrics") {
            groupDefaults?.set(defaults.data(forKey: "hsm.hiddenMetrics"), forKey: "hsm.hiddenMetrics")
            WidgetCenter.shared.reloadTimelines(ofKind: "HSMMonitorWidget")
            WidgetCenter.shared.reloadTimelines(ofKind: "HSMServiceWidget")
        }
        if applied.contains("hsm.summarySchedules") {
            Task { await SummaryNotificationManager.shared.rescheduleAll() }
        }
        NotificationCenter.default.post(
            name: Self.didApplyRemoteChanges,
            object: nil,
            userInfo: [Self.changedKeysUserInfoKey: applied]
        )
    }

    // MARK: - Manual trigger

    /// Forces an immediate two-way reconcile with iCloud. Called when the user flips the
    /// "iCloud Sync" toggle back on, so this device catches up right away instead of waiting
    /// for the next local UserDefaults write or the next externally-triggered notification.
    func resyncNow() {
        icloud.synchronize()
        pullRemote(changedKeys: nil)
        hasPulled = true
        pushLocalChanges()
    }

    // MARK: - Helpers

    private static func remoteTimestampKey(_ key: String) -> String { key + "#ts" }
    private static func localTimestampKey(_ key: String) -> String { "hsm.cloudSync.ts." + key }

    /// True for nil, an empty array, or Data encoding an empty array/dictionary — i.e. "no
    /// customization set" for the keys in `preferLocalOnFirstSyncKeys`, every one of which is
    /// either a `[String]` (hsm.groupOrder) or JSON `Data` (hsm.metricOrder, hsm.hiddenMetrics,
    /// hsm.summarySchedules).
    private static func isEffectivelyEmpty(_ value: Any?) -> Bool {
        guard let value else { return true }
        if let array = value as? [Any] { return array.isEmpty }
        if let data = value as? Data {
            guard !data.isEmpty else { return true }
            guard let obj = try? JSONSerialization.jsonObject(with: data) else { return false }
            if let arr = obj as? [Any] { return arr.isEmpty }
            if let dict = obj as? [String: Any] { return dict.isEmpty }
        }
        return false
    }

    /// Property-list values bridge to NSObject subclasses, so isEqual gives deep equality.
    private static func plistEqual(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil):                return true
        case let (x as NSObject, y as NSObject): return x.isEqual(y)
        default:                        return false
        }
    }
}
