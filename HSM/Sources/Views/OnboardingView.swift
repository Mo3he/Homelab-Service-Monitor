import SwiftUI

struct OnboardingView: View {
    var onDismiss: () -> Void

    @State private var page = 0

    private let pages: [(icon: String, color: Color, title: String, body: String)] = [
        (
            "server.rack",
            .blue,
            "Welcome to Homelab Service Monitor",
            "Monitor all your self-hosted services in one place. Status, response times and live values at a glance."
        ),
        (
            "plus.circle.fill",
            .green,
            "Add Your Services",
            "Tap + and pick a service type. HSM auto-detects the right API and pre-fills the port. Just enter your host and any credentials."
        ),
        (
            "chart.line.uptrend.xyaxis",
            .purple,
            "Live Metrics",
            "For supported services like AdGuard, Grafana, Portainer and more, HSM fetches live stats directly from the API."
        ),
        (
            "wifi.exclamationmark",
            .orange,
            "Network Aware",
            "Local services are automatically paused when you're away from your home network - no false alarms, no timeouts."
        ),
        (
            "bell.badge.fill",
            .red,
            "Stay Notified",
            "HSM checks your services while it is open, and in the background when iOS allows it. With the app closed, an alert can come later than the outage."
        ),
        (
            "icloud",
            .cyan,
            "Sync Across Devices",
            "Your services, metric alerts, notification schedules, and settings sync automatically via iCloud. Credentials always stay in Keychain. Turn it off anytime in Settings."
        ),
    ]

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(Array(pages.enumerated()), id: \.offset) { idx, p in
                    pageView(p).tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(.easeInOut, value: page)

            VStack(spacing: 20) {
                // Dot indicators
                HStack(spacing: 8) {
                    ForEach(0..<pages.count, id: \.self) { i in
                        Circle()
                            .fill(i == page ? Color.primary : Color.secondary.opacity(0.35))
                            .frame(width: i == page ? 8 : 6, height: i == page ? 8 : 6)
                            .animation(.spring(duration: 0.3), value: page)
                    }
                }

                if page < pages.count - 1 {
                    HStack {
                        Button("Skip") { onDismiss() }
                            .foregroundStyle(.secondary)
                            .font(.subheadline)

                        Spacer()

                        Button {
                            withAnimation { page += 1 }
                        } label: {
                            Label("Next", systemImage: "arrow.right")
                                .labelStyle(.titleAndIcon)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 12)
                                .background(Color.accentColor)
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 32)
                } else {
                    Button {
                        onDismiss()
                    } label: {
                        Text("Get Started")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.accentColor)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .padding(.horizontal, 32)
                }
            }
            .frame(maxWidth: 520)
            .padding(.top, 12)
            .padding(.bottom, verticalSizeClass == .compact ? 16 : 48)
        }
    }

    private func pageView(_ p: (icon: String, color: Color, title: String, body: String)) -> some View {
        GeometryReader { geometry in
            // Scrolls when the window is short or the text is large.
            ScrollView {
                pageContent(p)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func pageContent(_ p: (icon: String, color: Color, title: String, body: String)) -> some View {
        VStack(spacing: 28) {
            Spacer(minLength: 0)

            ZStack {
                Circle()
                    .fill(p.color.opacity(0.12))
                    .frame(width: 120, height: 120)
                Image(systemName: p.icon)
                    .font(.system(size: 52, weight: .medium))
                    .foregroundStyle(p.color)
            }

            VStack(spacing: 12) {
                Text(p.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Text(p.body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
    }
}
