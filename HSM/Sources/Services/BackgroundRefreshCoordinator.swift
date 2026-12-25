import Foundation
import os
import WidgetKit

/// Checks every service while the app is not open, or for the Shortcut. Unlike the checks in the
/// open app it saves everything at once, because iOS may stop the app right after.
@MainActor
enum BackgroundRefreshCoordinator {
    static func refreshAll() async {
        if DemoMode.isEnabled { return }
        let network = NetworkMonitor.shared
        guard !ServiceStore.shared.services.isEmpty else { return }
        await network.refreshForBackgroundTask()

        let services = ServiceStore.shared.services.filter(network.canReachService)
        ServiceChecker.save(await ServiceChecker.checkAll(services, haptics: false))

        LiveDataStore.noteCheckForWidgets()
        // Delayed saves would come too late.
        LiveDataStore.shared.flushMetricsToDisk()
        UptimeStore.shared.flush()
        StatusHistoryStore.shared.flush()
        MetricHistoryStore.shared.flush()
        WidgetCenter.shared.reloadAllTimelines()
        await SummaryNotificationManager.shared.valuesChanged()
        AppLogger.refresh.debug("Background refresh complete: \(services.count) service(s)")
    }
}
