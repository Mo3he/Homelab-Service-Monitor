import Foundation

/// What each version brought, for the screen after an update. Newest first.
/// For a next version: add it on top. Versions the user has seen are left out then.
struct WhatsNew: Equatable {
    struct Feature: Equatable {
        let icon: String
        let title: String
        let text: String
    }

    let version: String
    let features: [Feature]

    /// The newest version whose news this device has shown. Not synced: every device is updated on its own.
    static let seenKey = "hsm.whatsNewSeen"

    static let releases = [
        WhatsNew(version: "1.3.0", features: [
            Feature(icon: "icloud.fill", title: "Update all your devices",
                    text: "With iCloud sync, a device with an older version can bring back services you deleted, or lose the order of your groups. Both are fixed here."),
            Feature(icon: "paintpalette.fill", title: "Your own colors",
                    text: "Tap a value, then Colors. Choose from which number it turns yellow, orange or red, or turn its colors off."),
            Feature(icon: "arrow.up.arrow.down", title: "Your order, or problems first",
                    text: "Choose how the list shows the values of a service, in Settings under Service list."),
            Feature(icon: "text.badge.checkmark", title: "Names, not only numbers",
                    text: "See which batteries are low, which updates are waiting, which containers have stopped and which certificate expires next."),
            Feature(icon: "gauge.with.dots.needle.67percent", title: "More useful values",
                    text: "Memory in use on a UGREEN NAS, every disk in Glances, failed Proxmox backups, and problems that Sonarr and Radarr report."),
            Feature(icon: "server.rack", title: "Newly supported",
                    text: "Pi-hole 6, TrueNAS 26 over HTTPS, UniFi consoles such as the Dream Machine, and UniFi OS Server."),
        ]),
        WhatsNew(version: "1.2.0", features: [
            Feature(icon: "waveform.path.ecg", title: "Uptime Kuma",
                    text: "See all your monitors in the app, and set an alert for each one."),
            Feature(icon: "arrow.triangle.2.circlepath", title: "A second address",
                    text: "Give a service another address for when you are away, for example over VPN, with its own port and HTTP or HTTPS."),
            Feature(icon: "pause.circle.fill", title: "Paused while you are away",
                    text: "Services at home pause when you leave, instead of sending false alarms."),
            Feature(icon: "checkmark.circle.fill", title: "Test Connection",
                    text: "Check an address and login before you save. The list tells you why a login was refused."),
            Feature(icon: "chart.xyaxis.line", title: "One page per service",
                    text: "Graph, uptime and all values together, with a better layout on iPad."),
            Feature(icon: "square.grid.2x2.fill", title: "New widgets",
                    text: "They show your services right away, and when they were last checked."),
        ]),
    ]

    /// The news since `seen`. nil, as before 1.3.0, gives everything.
    static func unseen(since seen: String?, in releases: [WhatsNew] = releases) -> [WhatsNew] {
        guard let seen else { return releases }
        return releases.filter { $0.version.compare(seen, options: .numeric) == .orderedDescending }
    }

    static func markSeen(_ defaults: UserDefaults = .standard) {
        defaults.set(releases.first?.version, forKey: seenKey)
    }
}
