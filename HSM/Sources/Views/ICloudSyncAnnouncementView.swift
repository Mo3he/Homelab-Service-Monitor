import SwiftUI

/// One-time "what's new" sheet shown to existing installs updating into the build that added
/// iCloud sync (fresh installs learn about it in `OnboardingView` instead — see
/// `ContentView.hasSeenICloudSyncAnnouncement`, which onboarding also marks seen so upgraders
/// and fresh installs never see both).
struct ICloudSyncAnnouncementView: View {
    @AppStorage("icloudSyncEnabled") private var icloudSyncEnabled: Bool = true
    var onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            ZStack {
                Circle()
                    .fill(Color.cyan.opacity(0.12))
                    .frame(width: 100, height: 100)
                Image(systemName: "icloud")
                    .font(.system(size: 44, weight: .medium))
                    .foregroundStyle(.cyan)
            }
            .padding(.top, 32)

            VStack(spacing: 12) {
                Text("New: iCloud Sync")
                    .font(.title2.bold())
                Text("Your services, metric alerts, notification schedules, and settings now sync automatically across your devices via iCloud. Credentials always stay in Keychain, independent of this setting.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 32)
            }

            Toggle(isOn: $icloudSyncEnabled) {
                Label("iCloud Sync", systemImage: "icloud")
            }
            .padding()
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 32)

            Spacer(minLength: 16)

            Button {
                onDismiss()
            } label: {
                Text("Continue")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color.accentColor)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 32)
        }
    }
}
