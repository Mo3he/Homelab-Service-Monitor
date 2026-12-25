import AppIntents
import Foundation

// MARK: - Refresh all services

struct RefreshAllServicesIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh All Services"
    static var description = IntentDescription("Refreshes all HSM services immediately and returns an overview.")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let services = await MainActor.run { ServiceStore.shared.services }
        guard !services.isEmpty else {
            return .result(dialog: "No services configured in HSM.")
        }
        // The same check as in the background, so that the app, the Log and the widgets see it too.
        await BackgroundRefreshCoordinator.refreshAll()
        let dialog = await MainActor.run {
            HealthSummary(ServiceStore.shared.services.map(LiveDataStore.shared.restingStatus), isChecking: false).sentence
        }
        return .result(dialog: IntentDialog(stringLiteral: dialog))
    }
}

// MARK: - App Shortcuts (appear automatically in Shortcuts app)

struct HSMShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshAllServicesIntent(),
            phrases: [
                "Refresh \(.applicationName)",
                "Refresh \(.applicationName) services",
                "Ping \(.applicationName)"
            ],
            shortTitle: "Refresh Services",
            systemImageName: "arrow.clockwise.circle.fill"
        )
    }
}
