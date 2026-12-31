import SwiftUI
import UserNotifications
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationsBlocked = false
    @ObservedObject var vm: HomeViewModel
    @ObservedObject private var net = NetworkMonitor.shared
    @AppStorage("autoRefreshInterval") private var interval: Double = 30
    @AppStorage("bgRefreshInterval") private var bgInterval: Double = 900
    @AppStorage("globalOfflineNotificationsEnabled") private var offlineNotificationsEnabled: Bool = true
    @AppStorage("globalRecoveryNotificationsEnabled") private var recoveryNotificationsEnabled: Bool = true
    @AppStorage("appearanceMode") private var appearanceMode: String = "system"
    @AppStorage(ServiceMetric.problemsFirstKey) private var problemsFirst: Bool = false
    @AppStorage("requireBiometrics") private var requireBiometrics: Bool = false
    @AppStorage("requestTimeoutSeconds") private var requestTimeout: Double = 5
    @AppStorage("retryCountBeforeOffline") private var retryCount: Int = 3
    @AppStorage("icloudSyncEnabled") private var icloudSyncEnabled: Bool = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var showImporter = false
    @State private var importResultMessage: String?
    @State private var showWhatsNew = false
    @State private var showNotificationSchedules = false
    @State private var showClearHistoryConfirm = false

    private let intervalOptions: [(label: String, seconds: Double)] = [
        ("5 seconds",   5),
        ("10 seconds",  10),
        ("15 seconds",  15),
        ("30 seconds",  30),
        ("45 seconds",  45),
        ("1 minute",    60),
        ("90 seconds",  90),
        ("2 minutes",   120),
        ("3 minutes",   180),
        ("5 minutes",   300),
        ("10 minutes",  600),
        ("15 minutes",  900),
        ("30 minutes",  1800),
        ("1 hour",      3600),
        ("Manual only", 0),
    ]

    private let bgIntervalOptions: [(label: String, seconds: Double)] = [
        ("5 minutes",  300),
        ("10 minutes", 600),
        ("15 minutes", 900),
        ("30 minutes", 1800),
        ("1 hour",     3600),
        ("2 hours",    7200),
        ("4 hours",    14400),
        ("Disabled",   0),
    ]

    private var feedbackURL: URL {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let osv = ProcessInfo.processInfo.operatingSystemVersion
        let os = "\(osv.majorVersion).\(osv.minorVersion).\(osv.patchVersion)"
        let subject = "HSM Feedback – v\(version)"
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let body = "App Version: \(version)\niOS: \(os)\n\n"
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return URL(string: "mailto:feedback@mohome.net?subject=\(subject)&body=\(body)")!
    }

    var body: some View {
        NavigationStack {
            Form {
                networkInfoSection

                Section("Appearance") {
                    Picker("Color scheme", selection: $appearanceMode) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Picker("Values", selection: $problemsFirst) {
                        Text("My order").tag(false)
                        Text("Problems first").tag(true)
                    }
                } header: {
                    Text("Service list")
                } footer: {
                    Text("My order: the values in each row have the order of the service's own page. Problems first: values that need attention move to the front.")
                }

                Section {
                    if notificationsBlocked {
                        Button {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                        } label: {
                            Label("Notifications are turned off for this app. Tap to change.", systemImage: "bell.slash.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    Toggle(isOn: $offlineNotificationsEnabled) {
                        Label("Offline Alerts", systemImage: "bell.badge.waveform")
                    }
                    Toggle(isOn: $recoveryNotificationsEnabled) {
                        Label("Recovery Alerts", systemImage: "bell.fill")
                    }

                    NavigationLink {
                        MetricAlertsSettingsView(vm: vm)
                    } label: {
                        HStack {
                            Label("Metric Alerts", systemImage: "chart.line.uptrend.xyaxis")
                            Spacer()
                            let count = MetricAlertStore.shared.rules.count
                            if count > 0 {
                                Text("\(count)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Button {
                        showNotificationSchedules = true
                    } label: {
                        HStack {
                            Label { Text("Summary Notifications").foregroundStyle(Color.primary) } icon: { Image(systemName: "bell.badge") }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                    }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("While the app is closed, iOS decides when it may check. An alert can then come hours later, or when you open the app. If you need to know at once, also run a monitor at home, such as Uptime Kuma. HSM can show its results.")
                }
                .task(id: scenePhase) {
                    notificationsBlocked = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
                }

                Section {
                    Toggle(isOn: $icloudSyncEnabled) {
                        Label("iCloud Sync", systemImage: "icloud")
                    }
                    .onChange(of: icloudSyncEnabled) { _, enabled in
                        guard enabled else { return }
                        ServiceStore.shared.resyncWithiCloud()
                        MetricAlertStore.shared.resyncWithiCloud()
                        CloudSettingsSync.shared.resyncNow()
                    }
                } header: {
                    Text("iCloud Sync")
                } footer: {
                    Text("Syncs your services, metric alert rules, notification schedules, and app settings across your devices via iCloud. Saved credentials always sync separately through iCloud Keychain, independent of this setting.")
                }

                Section {
                    Picker("While the app is open", selection: $interval) {
                        ForEach(intervalOptions, id: \.seconds) { opt in
                            Text(opt.label).tag(opt.seconds)
                        }
                    }
                    Picker("In the background", selection: $bgInterval) {
                        ForEach(bgIntervalOptions, id: \.seconds) { opt in
                            Text(opt.label).tag(opt.seconds)
                        }
                    }
                    Picker("Wait for an answer", selection: $requestTimeout) {
                        ForEach([3.0, 5, 10, 15, 30], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    Stepper(value: $retryCount, in: 1...10) {
                        LabeledContent("Failed checks before offline", value: "\(retryCount)")
                    }
                } header: {
                    Text("Checks")
                } footer: {
                    Text("With more failed checks before offline, a short hiccup sends no alert.")
                }

                Section("Security") {
                    Toggle(isOn: $requireBiometrics) {
                        Label("Require Face ID", systemImage: "faceid")
                    }
                }

                Section {
                    if let data = vm.exportJSON() {
                        let jsonFile = JSONFile(data: data, filename: "hsm-services.json")
                        ShareLink(
                            item: jsonFile,
                            preview: SharePreview("HSM Services", image: Image(systemName: "square.and.arrow.up"))
                        ) {
                            Label("Export Services", systemImage: "square.and.arrow.up")
                        }
                    }

                    let reportHTML = UptimeReportGenerator.generate(services: vm.services)
                    let reportFile = HTMLFile(data: reportHTML, filename: "hsm-report.html")
                    ShareLink(
                        item: reportFile,
                        preview: SharePreview("HSM Status Report", image: Image(systemName: "chart.bar.doc.horizontal"))
                    ) {
                        Label("Export Status Report", systemImage: "chart.bar.doc.horizontal")
                    }
                    .disabled(vm.services.isEmpty)

                    Button {
                        showImporter = true
                    } label: {
                        Label("Import Services", systemImage: "square.and.arrow.down")
                    }

                    Button(role: .destructive) {
                        showClearHistoryConfirm = true
                    } label: {
                        Label("Clear All History", systemImage: "trash")
                    }
                    .confirmationDialog(
                        "Clear All History?",
                        isPresented: $showClearHistoryConfirm,
                        titleVisibility: .visible
                    ) {
                        Button("Clear History", role: .destructive) {
                            StatusHistoryStore.shared.clearAll()
                            UptimeStore.shared.clearAll()
                            MetricHistoryStore.shared.clearAll()
                            vm.clearEvents()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("The response times, uptime, earlier values and the log of all services are removed. This cannot be undone.")
                    }
                } header: {
                    Text("Data")
                } footer: {
                    Text("Exported files never include API keys or passwords — credentials stay in the Keychain and sync to your other devices via iCloud Keychain.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                    Button { showWhatsNew = true } label: {
                        Label("What's New", systemImage: "sparkles")
                    }
                    WebLink("Help and Website", icon: "questionmark.circle", url: Website.home)
                    WebLink("Send Feedback", icon: "envelope", url: feedbackURL)
                    WebLink("Privacy Policy", icon: "hand.raised.fill", url: Website.privacy)
                    WebLink("Rate HSM", icon: "star.fill", url: URL(string: "https://apps.apple.com/app/id6765596012?action=write-review")!)
                    WebLink("Buy Me a Coffee", icon: "cup.and.saucer.fill", url: URL(string: "https://www.buymeacoffee.com/mo3he")!)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isPresented {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $showWhatsNew) {
                WhatsNewView(releases: WhatsNew.releases) { showWhatsNew = false }
            }
            .sheet(isPresented: $showNotificationSchedules) {
                NotificationSchedulesView(vm: vm)
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
                switch result {
                case .success(let url):
                    guard url.startAccessingSecurityScopedResource() else {
                        importResultMessage = "Could not access the file."
                        return
                    }
                    defer { url.stopAccessingSecurityScopedResource() }
                    do {
                        let data = try Data(contentsOf: url)
                        let count = vm.importServices(from: data)
                        importResultMessage = count > 0 ? "Imported \(count) service(s)." : "No new services found."
                    } catch {
                        importResultMessage = "Import failed: \(error.localizedDescription)"
                    }
                case .failure(let error):
                    importResultMessage = "Import failed: \(error.localizedDescription)"
                }
            }
            .alert("Import",
                   isPresented: Binding(get: { importResultMessage != nil },
                                        set: { if !$0 { importResultMessage = nil } })) {
                Button("OK", role: .cancel) { importResultMessage = nil }
            } message: {
                Text(importResultMessage ?? "")
            }
        }
    }

    // MARK: - Network Info

    private var networkInfoSection: some View {
        Section {
            HStack {
                if net.isOnWiFi {
                    Label(net.isVPNOn ? "Wi-Fi + VPN" : "Wi-Fi", systemImage: net.isVPNOn ? "lock.shield" : "wifi")
                } else if net.isConnected {
                    Label(net.isVPNOn ? "Cellular + VPN" : "Cellular",
                          systemImage: net.isVPNOn ? "lock.shield" : "antenna.radiowaves.left.and.right")
                } else {
                    Label("Offline", systemImage: "wifi.slash")
                }
                Spacer()
                Text(net.canReachLocal ? "Local reachable" : "Local unreachable")
                    .font(.subheadline)
                    .foregroundStyle(net.canReachLocal ? .green : .orange)
            }
        } header: {
            Text("Network")
        } footer: {
            Text("Local refreshes are automatically paused when your services can't be reached on the current network.")
        }
    }
}

/// The pages of the app's website. They come from `docs` in this repository.
enum Website {
    static let home = URL(string: "https://mo3he.github.io/Homelab-Service-Monitor/")!
    static let privacy = URL(string: "https://mo3he.github.io/Homelab-Service-Monitor/privacy")!
    /// The answer about addresses and logins, already opened.
    static let connectionHelp = URL(string: "https://mo3he.github.io/Homelab-Service-Monitor/#connection")!
}

/// A row that opens a page outside the app.
struct WebLink: View {
    let title: LocalizedStringKey
    let icon: String
    let url: URL

    init(_ title: LocalizedStringKey, icon: String, url: URL) {
        self.title = title
        self.icon = icon
        self.url = url
    }

    var body: some View {
        Link(destination: url) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "arrow.up.right.square")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
