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
            Feature(icon: "paintpalette.fill", title: "Choose your own colors",
                    text: "Decide when a value turns yellow, orange or red, or turn colors off. Tap any value, then Colors."),
            Feature(icon: "text.badge.checkmark", title: "See what needs attention",
                    text: "Home Assistant now names the devices with low batteries and the updates that are waiting. Portainer names stopped containers, and Nginx Proxy Manager shows which certificate expires next."),
            Feature(icon: "arrow.up.arrow.down", title: "Problems first",
                    text: "Have each service show its problems first, or keep the values in your own order. You'll find this in Settings, under Service list."),
            Feature(icon: "gauge.with.dots.needle.67percent", title: "More from your servers",
                    text: "See memory use on UGREEN, every disk in Glances, and failed backups in Proxmox."),
            Feature(icon: "server.rack", title: "More systems supported",
                    text: "Pi-hole 6, TrueNAS 26, and UniFi consoles such as the Dream Machine."),
            Feature(icon: "icloud.fill", title: "More reliable iCloud sync",
                    text: "Deleted services stay deleted, and your groups keep their order. For this to work, install 1.3.0 on all your devices."),
        ]),
        WhatsNew(version: "1.2.0", features: [
            Feature(icon: "waveform.path.ecg", title: "Uptime Kuma",
                    text: "See all your monitors in HSM and get alerts for the ones you choose."),
            Feature(icon: "arrow.triangle.2.circlepath", title: "Home and away",
                    text: "Add a second address to a service, for example for your VPN, and HSM uses it when you're away from home."),
            Feature(icon: "pause.circle.fill", title: "No false alarms when you're out",
                    text: "Services that only work at home are paused until you're back."),
            Feature(icon: "square.grid.2x2.fill", title: "New widgets",
                    text: "Check your services from the Home Screen."),
            Feature(icon: "chart.xyaxis.line", title: "Everything on one page",
                    text: "Each service has its graph, uptime and values together, with a better layout on iPad."),
            Feature(icon: "checkmark.circle.fill", title: "Test Connection",
                    text: "Check the address and login before you save a service."),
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
