import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var vm: HomeViewModel
    @ObservedObject private var net = NetworkMonitor.shared
    @AppStorage("autoRefreshInterval") private var interval: Double = 30
    @AppStorage("bgRefreshInterval") private var bgInterval: Double = 900
    @AppStorage("globalOfflineNotificationsEnabled") private var offlineNotificationsEnabled: Bool = true
    @AppStorage("globalRecoveryNotificationsEnabled") private var recoveryNotificationsEnabled: Bool = true
    @AppStorage("appearanceMode") private var appearanceMode: String = "system"
    @AppStorage("requireBiometrics") private var requireBiometrics: Bool = false
    @AppStorage("historyRetentionDays") private var historyRetentionDays: Int = 0
    @AppStorage("requestTimeoutSeconds") private var requestTimeout: Double = 5
    @AppStorage("retryCountBeforeOffline") private var retryCount: Int = 3
    @AppStorage("icloudSyncEnabled") private var icloudSyncEnabled: Bool = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var showImporter = false
    @State private var importResultMessage: String?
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

    private let retentionOptions: [(label: String, days: Int)] = [
        ("7 days",  7),
        ("30 days", 30),
        ("90 days", 90),
        ("Forever", 0),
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

                Section("Notifications") {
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
                                .foregroundStyle(.tertiary)
                        }
                    }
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
                    Picker("Interval", selection: $interval) {
                        ForEach(intervalOptions, id: \.seconds) { opt in
                            Text(opt.label).tag(opt.seconds)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                } header: {
                    Text("Auto-Refresh")
                } footer: {
                    Text("Services are checked concurrently on this schedule. Pull down on the home screen to refresh all immediately.")
                }

                Section {
                    Picker("Interval", selection: $bgInterval) {
                        ForEach(bgIntervalOptions, id: \.seconds) { opt in
                            Text(opt.label).tag(opt.seconds)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                } header: {
                    Text("Background Refresh")
                } footer: {
                    Text("How often HSM refreshes your services while in the background. iOS may delay or skip refreshes to preserve battery.")
                }



                Section {
                    Picker("Timeout", selection: $requestTimeout) {
                        Text("3 seconds").tag(3.0)
                        Text("5 seconds").tag(5.0)
                        Text("10 seconds").tag(10.0)
                        Text("15 seconds").tag(15.0)
                        Text("30 seconds").tag(30.0)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                } header: {
                    Text("Request Timeout")
                } footer: {
                    Text("How long to wait for each service to respond before marking it as offline.")
                }

                Section {
                    Stepper("\(retryCount)", value: $retryCount, in: 1...10)
                } header: {
                    Text("Retries Before Offline")
                } footer: {
                    Text("Number of consecutive refresh cycles that must fail before a service is marked offline. Each retry happens on the next scheduled refresh, not back-to-back.")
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

                    Picker("Keep history for", selection: $historyRetentionDays) {
                        ForEach(retentionOptions, id: \.days) { opt in
                            Text(opt.label).tag(opt.days)
                        }
                    }
                    .pickerStyle(.menu)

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
                            vm.clearEvents()
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes all sparkline history and the status event log. This cannot be undone.")
                    }
                } header: {
                    Text("Data")
                } footer: {
                    Text("Exported files never include API keys or passwords — credentials stay in the Keychain and sync to your other devices via iCloud Keychain.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                    Link(destination: feedbackURL) {
                        HStack {
                            Label("Send Feedback", systemImage: "envelope")
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Link(destination: URL(string: "https://mo3he.github.io/hsm-privacy/")!) {
                        HStack {
                            Label("Privacy Policy", systemImage: "hand.raised.fill")
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Link(destination: URL(string: "https://apps.apple.com/app/id6765596012?action=write-review")!) {
                        HStack {
                            Label("Rate HSM", systemImage: "star.fill")
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Link(destination: URL(string: "https://www.buymeacoffee.com/mo3he")!) {
                        HStack {
                            Label("Buy Me a Coffee", systemImage: "cup.and.saucer.fill")
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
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
                if net.likelyVPN {
                    Label("VPN", systemImage: "lock.shield")
                } else if net.isOnWiFi {
                    Label("WiFi", systemImage: "wifi")
                } else if net.isConnected {
                    Label("Cellular", systemImage: "antenna.radiowaves.left.and.right")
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
