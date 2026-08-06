import Foundation
import UserNotifications
import os

/// Single source of truth for "refresh every service and update both the persisted store
/// and the live UI cache." Used by the BG task path so live state stays consistent with
/// `store.services` after the system wakes the app.
///
/// HomeViewModel.performBackgroundRefresh handles the foreground path because it also
/// updates events/haptics/etc. on the active view model. This coordinator covers the
/// lower bar of "BG refresh must not let LiveDataStore go stale."
@MainActor
enum BackgroundRefreshCoordinator {
    static func refreshAll() async {
        if DemoMode.isEnabled { return }
        let store        = ServiceStore.shared
        let live         = LiveDataStore.shared
        let network      = NetworkMonitor.shared
        let historyStore = StatusHistoryStore.shared
        let uptimeStore  = UptimeStore.shared
        let eventStore   = StatusEventStore.shared

        let services = store.services
        guard !services.isEmpty else { return }

        AppLogger.refresh.debug("Background refresh started for \(services.count) service(s)")

        var newLiveData = live.liveData
        var newMetrics  = live.metrics
        var newErrors   = live.metricsError
        var pendingStoreUpdates: [Service] = []

        // Pre-filter: determine which services to check (synchronous, no I/O).
        var toCheck: [(Service, ServiceStatus)] = []
        for service in services {
            guard !Task.isCancelled else { break }
            if !network.canReachService(service) { continue }
            let previousStatus = live.liveData[service.id]?.status ?? service.status
            toCheck.append((service, previousStatus))
        }

        // Run all checks concurrently so a slow/timing-out service doesn't block others.
        // @MainActor is explicit here because BackgroundRefreshCoordinator has no `self`
        // for the compiler to infer isolation from — unlike HomeViewModel's task group.
        await withTaskGroup(of: Void.self) { group in
            for (service, previousStatus) in toCheck {
                group.addTask { @MainActor in
                    var liveEntry = ServiceLiveData(lastChecked: Date())

                    if service.serviceType.isCloudService {
                        let integration = IntegrationProvider.integration(for: service)

                        // A failed cloud check (or one that comes back empty because every
                        // sub-request inside the integration silently swallowed an error) is
                        // often just a momentary network blip, not a real degradation. Mirror
                        // the ping path: preserve the previous status while offline entirely,
                        // and require consecutive failures before actually flipping to
                        // degraded, instead of reacting to a single bad cycle.
                        @MainActor func degradeCloud(errorMessage: String?) {
                            guard network.isConnected else { return }
                            let failures = (LiveDataStore.shared.consecutiveFailures[service.id] ?? 0) + 1
                            LiveDataStore.shared.consecutiveFailures[service.id] = failures
                            let retryThreshold = UserDefaults.standard.integer(forKey: "retryCountBeforeOffline")
                            let threshold = retryThreshold > 0 ? retryThreshold : 3
                            guard failures >= threshold else {
                                AppLogger.refresh.info("[BG] \(service.name, privacy: .public) (cloud) failure \(failures)/\(threshold), not yet degraded")
                                return
                            }
                            AppLogger.refresh.error("[BG] \(service.name, privacy: .public) (cloud) error: \(errorMessage ?? "empty result", privacy: .public)")
                            liveEntry.status = .degraded
                            newLiveData[service.id] = liveEntry
                            newMetrics[service.id]  = []
                            if let errorMessage {
                                newErrors[service.id] = errorMessage
                            } else {
                                newErrors.removeValue(forKey: service.id)
                            }
                            uptimeStore.record(serviceID: service.id, status: liveEntry.status)
                            pendingStoreUpdates.append(merged(service: service, liveEntry: liveEntry))
                            eventStore.recordTransition(previousStatus: previousStatus,
                                                        newStatus: liveEntry.status,
                                                        service: service)
                        }

                        do {
                            var fetched = try await integration.fetchMetrics(service: service)
                            fetched = applyMetricOrder(fetched, serviceID: service.id)
                            if fetched.isEmpty {
                                degradeCloud(errorMessage: nil)
                            } else {
                                LiveDataStore.shared.consecutiveFailures[service.id] = 0
                                liveEntry.status = .online
                                AppLogger.refresh.info("[BG] \(service.name, privacy: .public) (cloud) -> \(liveEntry.status.rawValue, privacy: .public)")
                                newLiveData[service.id] = liveEntry
                                newMetrics[service.id]  = fetched
                                newErrors.removeValue(forKey: service.id)
                                uptimeStore.record(serviceID: service.id, status: liveEntry.status)
                                pendingStoreUpdates.append(merged(service: service, liveEntry: liveEntry))
                                eventStore.recordTransition(previousStatus: previousStatus,
                                                            newStatus: liveEntry.status,
                                                            service: service)
                                // Check per-metric alert rules
                                if service.notificationsEnabled {
                                    let alertStore = MetricAlertStore.shared
                                    for metric in fetched where alertStore.shouldFire(metric: metric, serviceID: service.id) {
                                        await NotificationService.postMetricAlert(for: service, metric: metric)
                                    }
                                }
                            }
                        } catch IntegrationError.authFailed {
                            // Not transient — a bad/expired token won't fix itself on retry.
                            AppLogger.refresh.error("[BG] \(service.name, privacy: .public) (cloud) auth failed")
                            liveEntry.status = .degraded
                            newLiveData[service.id] = liveEntry
                            newMetrics[service.id]  = []
                            newErrors[service.id]   = "Authentication failed. Check your credentials in Edit."
                            uptimeStore.record(serviceID: service.id, status: liveEntry.status)
                            pendingStoreUpdates.append(merged(service: service, liveEntry: liveEntry))
                        } catch IntegrationError.transient(let retryAfter) {
                            AppLogger.refresh.info("[BG] \(service.name, privacy: .public) (cloud) rate-limited, retryAfter=\(retryAfter ?? 0)")
                            newErrors[service.id] = IntegrationError.transient(retryAfter: retryAfter).localizedDescription
                        } catch {
                            degradeCloud(errorMessage: error.localizedDescription)
                        }
                        return
                    }

                    do {
                        let rawTimeout = UserDefaults.standard.double(forKey: "requestTimeoutSeconds")
                        let timeout = max(1, min(rawTimeout > 0 ? rawTimeout : 5, 60))
                        let result = try await PingService.shared.check(service, timeout: timeout)
                        liveEntry.latencyMs      = result.latencyMs
                        liveEntry.httpStatusCode = result.httpStatusCode
                        liveEntry.usingFailover  = result.usedFailover
                        let baseStatus: ServiceStatus = result.httpStatusCode.map {
                            (200..<400).contains($0) || $0 == 401 || $0 == 403 ? .online : .degraded
                        } ?? .online
                        if baseStatus == .online,
                           let threshold = service.latencyDegradedMs, result.latencyMs > threshold {
                            liveEntry.status = .degraded
                        } else {
                            liveEntry.status = baseStatus
                        }
                        AppLogger.refresh.info("[BG] \(service.name, privacy: .public) -> \(liveEntry.status.rawValue, privacy: .public) (\(Int(result.latencyMs))ms)")
                        await MainActor.run { LiveDataStore.shared.consecutiveFailures[service.id] = 0 }
                    } catch {
                        // If connectivity dropped entirely while the check was in flight,
                        // preserve last-known status.
                        if !network.isConnected { return }
                        // If the network probe says we're not on the local network, preserve
                        // last-known status instead of marking offline.
                        if service.isLocalNetwork && !network.canReachLocal { return }
                        // Cancelled or connection-lost errors are transient — iOS resets open
                        // TCP connections when suspending the app. Not a genuine outage.
                        if let ue = error as? URLError, ue.code == .cancelled || ue.code == .networkConnectionLost {
                            AppLogger.refresh.info("[BG] \(service.name, privacy: .public) ping cancelled/reset (transient), preserving previous status")
                            return
                        }
                        let failures = await MainActor.run {
                            let f = (LiveDataStore.shared.consecutiveFailures[service.id] ?? 0) + 1
                            LiveDataStore.shared.consecutiveFailures[service.id] = f
                            return f
                        }
                        let retryThreshold = UserDefaults.standard.integer(forKey: "retryCountBeforeOffline")
                        let threshold = retryThreshold > 0 ? retryThreshold : 3
                        if failures < threshold {
                            AppLogger.refresh.info("[BG] \(service.name, privacy: .public) failure \(failures)/\(threshold), not yet offline")
                            return
                        }
                        AppLogger.refresh.error("[BG] \(service.name, privacy: .public) ping failed: \(error.localizedDescription, privacy: .public)")
                        liveEntry.status = .offline
                        newLiveData[service.id] = liveEntry
                        newMetrics[service.id]  = []
                        let certError: Bool
                        if let urlError = error as? URLError,
                           (urlError.code == .serverCertificateUntrusted || urlError.code == .serverCertificateHasUnknownRoot),
                           !service.allowSelfSignedCert {
                            certError = true
                        } else {
                            certError = false
                        }
                        if certError {
                            newErrors[service.id] = "Certificate not trusted. Enable \"Allow Self-Signed Certificate\" in Edit."
                        } else {
                            newErrors.removeValue(forKey: service.id)
                        }
                        historyStore.record(serviceID: service.id, status: .offline, latencyMs: nil)
                        uptimeStore.record(serviceID: service.id, status: .offline)
                        pendingStoreUpdates.append(merged(service: service, liveEntry: liveEntry))
                        eventStore.recordTransition(previousStatus: previousStatus,
                                                    newStatus: .offline,
                                                    service: service,
                                                    errorDetail: statusEventErrorDetail(error))
                        let globalOffline = UserDefaults.standard.object(forKey: "globalOfflineNotificationsEnabled") as? Bool ?? true
                        if (previousStatus == .online || previousStatus == .degraded)
                           && service.notificationsEnabled && globalOffline {
                            await NotificationService.postOfflineAlert(for: service)
                        }
                        return
                    }

                    newLiveData[service.id] = liveEntry
                    historyStore.record(serviceID: service.id, status: liveEntry.status, latencyMs: liveEntry.latencyMs)
                    uptimeStore.record(serviceID: service.id, status: liveEntry.status)
                    pendingStoreUpdates.append(merged(service: service, liveEntry: liveEntry))
                    eventStore.recordTransition(previousStatus: previousStatus,
                                                newStatus: liveEntry.status,
                                                service: service,
                                                latencyMs: liveEntry.latencyMs,
                                                httpStatusCode: liveEntry.httpStatusCode)
                    let globalRecovery = UserDefaults.standard.object(forKey: "globalRecoveryNotificationsEnabled") as? Bool ?? true
                    if previousStatus == .offline && (liveEntry.status == .online || liveEntry.status == .degraded)
                       && service.notificationsEnabled && globalRecovery {
                        await NotificationService.postRecoveryAlert(for: service)
                    }

                    let integration = IntegrationProvider.integration(for: service)
                    do {
                        var fetched = try await integration.fetchMetrics(service: service)
                        if fetched.isEmpty && liveEntry.status != .offline {
                            updateResponseTime(in: &newMetrics, serviceID: service.id, latencyMs: liveEntry.latencyMs)
                        } else {
                            if let latency = liveEntry.latencyMs {
                                fetched.append(ServiceMetric(label: "Response Time", value: "\(Int(latency)) ms", icon: "clock", color: .secondary))
                            }
                            fetched = applyMetricOrder(fetched, serviceID: service.id)
                            newMetrics[service.id] = fetched
                        }
                        // Check per-metric alert rules
                        if service.notificationsEnabled {
                            let alertStore = MetricAlertStore.shared
                            for metric in (newMetrics[service.id] ?? []) where alertStore.shouldFire(metric: metric, serviceID: service.id) {
                                await NotificationService.postMetricAlert(for: service, metric: metric)
                            }
                        }
                        newErrors.removeValue(forKey: service.id)
                    } catch IntegrationError.transient(let retryAfter) {
                        newErrors[service.id] = IntegrationError.transient(retryAfter: retryAfter).localizedDescription
                    } catch {
                        updateResponseTime(in: &newMetrics, serviceID: service.id, latencyMs: liveEntry.latencyMs)
                        newErrors[service.id] = error.localizedDescription
                    }
                }
            }
        }

        // One publish for the persisted store, one publish for the live cache.
        if !pendingStoreUpdates.isEmpty {
            store.batchUpdate(pendingStoreUpdates)
        }
        live.applyBatch(liveData: newLiveData, metrics: newMetrics, errors: newErrors)
        // The BG task completes right after this returns and the process may suspend —
        // debounced saves would never fire, so flush everything now.
        live.flushMetricsToDisk()
        uptimeStore.flush()
        historyStore.flush()
        MetricHistoryStore.shared.flush()
        AppLogger.refresh.debug("Background refresh complete — \(pendingStoreUpdates.count) service(s) updated")
    }

    private static func applyMetricOrder(_ fetched: [ServiceMetric], serviceID: UUID) -> [ServiceMetric] {
        guard let data = UserDefaults.standard.data(forKey: "hsm.metricOrder"),
              let dict = try? JSONDecoder().decode([String: [String]].self, from: data),
              let saved = dict[serviceID.uuidString], !saved.isEmpty else { return fetched }
        let indexed = Dictionary(uniqueKeysWithValues: fetched.map { ($0.label, $0) })
        let ordered = saved.compactMap { indexed[$0] }
        let remaining = fetched.filter { !saved.contains($0.label) }
        return ordered + remaining
    }

    private static func merged(service: Service, liveEntry: ServiceLiveData) -> Service {
        var updated = service
        updated.status         = liveEntry.status
        updated.latencyMs      = liveEntry.latencyMs
        updated.httpStatusCode = liveEntry.httpStatusCode
        updated.lastChecked    = liveEntry.lastChecked
        return updated
    }

    private static func updateResponseTime(in metricsDict: inout [UUID: [ServiceMetric]], serviceID: UUID, latencyMs: Double?) {
        guard var existing = metricsDict[serviceID] else { return }
        if let idx = existing.firstIndex(where: { $0.label == "Response Time" }) {
            if let latency = latencyMs {
                existing[idx] = ServiceMetric(label: "Response Time", value: "\(Int(latency)) ms", icon: "clock", color: .secondary)
            } else {
                existing.remove(at: idx)
            }
        } else if let latency = latencyMs {
            existing.append(ServiceMetric(label: "Response Time", value: "\(Int(latency)) ms", icon: "clock", color: .secondary))
        }
        metricsDict[serviceID] = existing
    }
}
