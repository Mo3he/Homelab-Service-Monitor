import SwiftUI
import LocalAuthentication
import StoreKit
import UserNotifications

struct ContentView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var vm: HomeViewModel
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("hasSeenICloudSyncAnnouncement") private var hasSeenICloudSyncAnnouncement = false
    @AppStorage("appearanceMode") private var appearanceMode: String = "system"
    @AppStorage("requireBiometrics") private var requireBiometrics: Bool = false
    @State private var isLocked: Bool = UserDefaults.standard.bool(forKey: "requireBiometrics")
    @State private var showOnboarding = false
    @State private var showICloudSyncAnnouncement = false
    @State private var showWhatsNew = false
    @State private var pendingSummary: MetricSummarySchedule?

    private var preferredColorScheme: ColorScheme? {
        switch appearanceMode {
        case "light": return .light
        case "dark":  return .dark
        default:      return nil
        }
    }

    var body: some View {
        Group {
            if let demo = DemoNavigator.current, demo != .home {
                DemoNavigator.view(for: demo, vm: vm)
            } else {
                SettledLayout(isWide: sizeClass == .regular) { isWide in
                    if isWide { iPadRootView() } else { iPhoneRootView() }
                }
            }
        }
        .disabled(isLocked)   // also the menu and keyboard shortcuts
        .modifier(AutoRefresh(vm: vm))
        .modifier(NotificationQuestion(isDue: hasCompletedOnboarding && !vm.services.isEmpty))
        .modifier(RatingQuestion(vm: vm))
        .preferredColorScheme(preferredColorScheme)
        .overlay {
            if isLocked {
                AppLockView(onAuthenticate: authenticate)
                    .transition(.opacity)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if requireBiometrics {
                if phase == .background { isLocked = true }
                if phase == .active && isLocked { authenticate() }
            }
        }
        .onChange(of: requireBiometrics) { _, enabled in
            if enabled { isLocked = true; authenticate() }
            else { isLocked = false }
        }
        .onAppear {
            if !hasCompletedOnboarding {
                showOnboarding = true
            } else if !hasSeenICloudSyncAnnouncement {
                // Fresh installs learn about iCloud sync as part of onboarding above (which
                // also marks this seen); this covers existing installs updating into the
                // build that added it.
                showICloudSyncAnnouncement = true
            } else {
                showNews()
            }
        }
        .onChange(of: isLocked) { _, _ in showNews() }
        .fullScreenCover(isPresented: $showOnboarding) {
            OnboardingView {
                hasCompletedOnboarding = true
                hasSeenICloudSyncAnnouncement = true
                WhatsNew.markSeen()   // everything is new in a new installation
                showOnboarding = false
            }
        }
        .sheet(isPresented: $showICloudSyncAnnouncement, onDismiss: {
            hasSeenICloudSyncAnnouncement = true
            showNews()
        }) {
            ICloudSyncAnnouncementView {
                showICloudSyncAnnouncement = false
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showWhatsNew, onDismiss: { WhatsNew.markSeen() }) {
            WhatsNewView(releases: WhatsNew.unseen(since: UserDefaults.standard.string(forKey: WhatsNew.seenKey))) {
                showWhatsNew = false
            }
        }
        .sheet(item: $pendingSummary) { schedule in
            SummaryDetailView(schedule: schedule)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openSummarySchedule)) { note in
            if let id = note.userInfo?["scheduleID"] as? UUID {
                pendingSummary = SummaryNotificationManager.shared.schedules.first { $0.id == id }
            }
        }
    }

    /// Once after an update, not over the lock screen or a summary the user has just opened.
    private func showNews() {
        guard hasCompletedOnboarding, hasSeenICloudSyncAnnouncement, !isLocked, pendingSummary == nil, !DemoMode.isEnabled,
              !WhatsNew.unseen(since: UserDefaults.standard.string(forKey: WhatsNew.seenKey)).isEmpty else { return }
        showWhatsNew = true
    }

    private func authenticate() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isLocked = false
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication,
                                localizedReason: "Unlock Homelab Service Monitor") { success, _ in
            DispatchQueue.main.async {
                if success { isLocked = false }
            }
        }
    }
}

// MARK: - Automatic checks

/// Runs the checks as long as the app is open, no matter which tab or screen is shown.
private struct AutoRefresh: ViewModifier {
    let vm: HomeViewModel
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("autoRefreshInterval") private var refreshInterval: Double = 30
    @State private var hasStarted = false

    func body(content: Content) -> some View {
        content
            .onAppear(perform: start)
            .onChange(of: hasCompletedOnboarding) { _, _ in start() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                vm.stopAutoRefresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                if hasStarted { vm.startAutoRefresh() }
            }
            .onChange(of: refreshInterval) { _, _ in
                if hasStarted { vm.startAutoRefresh() }
            }
    }

    /// Not before the welcome screens are done: until then the user has not been asked for
    /// access to the local network, and every check would fail.
    private func start() {
        guard hasCompletedOnboarding, !hasStarted else { return }
        hasStarted = true
        vm.refreshAll()
        vm.startAutoRefresh()
    }
}

// MARK: - Questions

/// iOS asks only once if the app may send messages. So not at the first start, but when there is a
/// service to be warned about.
private struct NotificationQuestion: ViewModifier {
    let isDue: Bool

    func body(content: Content) -> some View {
        content.task(id: isDue) {
            guard isDue, !DemoMode.isEnabled else { return }
            try? await Task.sleep(for: .seconds(1))   // the form is still closing
            guard !Task.isCancelled else { return }
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        }
    }
}

private struct RatingQuestion: ViewModifier {
    let vm: HomeViewModel
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hsm.ratingRule") private var stored = Data()

    func body(content: Content) -> some View {
        content.task(id: scenePhase) {
            guard scenePhase == .active, !DemoMode.isEnabled else { return }
            var rule = (try? JSONDecoder().decode(RatingRule.self, from: stored)) ?? RatingRule()
            rule.appOpened(on: Date())
            save(rule)

            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, LiveDataStore.shared.firstCheckDone, !OpenSheet.exists else { return }
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            let health = vm.health
            guard rule.mayAsk(version: version, services: vm.services.count,
                              allFine: health.count(.offline) == 0 && health.count(.degraded) == 0) else { return }
            save(rule)
            requestReview()
        }
    }

    private func save(_ rule: RatingRule) { stored = (try? JSONEncoder().encode(rule)) ?? stored }
}

// MARK: - Layout changes

@MainActor
private enum OpenSheet {
    /// A form or another sheet is open.
    static var exists: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .contains { $0.keyWindow?.rootViewController?.presentedViewController != nil }
    }
}

/// Folding a phone or resizing a window can ask for the other layout. Swapping it closes every sheet
/// it has opened, with all that was typed. So wait until the sheet is closed.
struct SettledLayout<Content: View>: View {
    private let isWide: Bool
    private let content: (Bool) -> Content
    @State private var shown: Bool

    init(isWide: Bool, @ViewBuilder content: @escaping (Bool) -> Content) {
        self.isWide = isWide
        self.content = content
        _shown = State(initialValue: isWide)
    }

    var body: some View {
        content(shown)
            .task(id: isWide) {
                while shown != isWide, OpenSheet.exists {
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                }
                if !Task.isCancelled { shown = isWide }
            }
    }
}

// MARK: - App lock overlay

private struct AppLockView: View {
    let onAuthenticate: () -> Void

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            VStack(spacing: 24) {
                Spacer()
                Image(systemName: "lock.circle.fill")
                    .font(.system(size: 72))
                    .foregroundStyle(.secondary)
                Text("HSM Locked")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button(action: onAuthenticate) {
                    Label("Unlock", systemImage: "faceid")
                        .padding(.horizontal, 32)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Spacer()
            }
        }
    }
}

/// iPhone: tab bar with Services, Status Log, Add, and Settings tabs.
private struct iPhoneRootView: View {
    @EnvironmentObject private var vm: HomeViewModel

    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("Services", systemImage: "square.grid.2x2.fill") }

            EventLogView(vm: vm)
                .tabItem { Label("Log", systemImage: "clock.arrow.circlepath") }

            SettingsView(vm: vm)
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}
