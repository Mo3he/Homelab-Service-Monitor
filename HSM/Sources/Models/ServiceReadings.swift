import Foundation

// What the answers of some services mean, without any UI, so that `swift test` can check it.

/// How many certificates of Nginx Proxy Manager end soon.
struct CertificateExpiry: Equatable {
    let soon: Int
    /// Certificates whose date cannot be read. They must not count as fine.
    let unreadable: Int

    init(dates: [String?], now: Date = Date()) {
        let read = dates.map { $0.flatMap(Self.date) }
        soon = read.compactMap { $0 }.filter { $0.timeIntervalSince(now) < 30 * 86400 }.count
        unreadable = read.filter { $0 == nil }.count
    }

    var text: String {
        if soon == 0, unreadable > 0 { return "Unknown" }
        return "\(soon) cert\(soon == 1 ? "" : "s")"
    }

    /// Nginx Proxy Manager sends "2025-10-28T04:17:54.000Z", older versions "2025-10-28 04:17:54".
    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withSpaceBetweenDateAndTime]
        return formatter.date(from: text)
    }
}

/// The internet connection of an OpenWrt router, from `network.interface dump`.
struct OpenWrtWAN: Equatable {
    enum State: Equatable {
        case connected
        /// IPv6 works and IPv4 does not.
        case onlyIPv6
        case disconnected
    }

    let state: State
    let address: String?

    /// nil when the device has no WAN interface, such as an access point.
    init?(interfaces: [[String: Any]]) {
        func name(_ interface: [String: Any]) -> String { (interface["interface"] as? String)?.lowercased() ?? "" }
        func isUp(_ interface: [String: Any]) -> Bool { interface["up"] as? Bool == true }

        var wans = interfaces.filter { name($0).contains("wan") }
        if wans.isEmpty {
            // Another name: the one with the route to the internet. On an access point that is "lan".
            wans = interfaces.filter { interface in
                !name(interface).hasPrefix("lan") && (interface["route"] as? [[String: Any]] ?? []).contains {
                    $0["target"] as? String == "0.0.0.0" && $0["mask"] as? Int == 0
                }
            }
        }
        guard !wans.isEmpty else { return nil }

        // "wan6" has the IPv6 connection beside "wan". Without IPv6 from the provider it is always down.
        let ipv4 = wans.filter { !name($0).hasSuffix("6") }
        if let up = (ipv4.isEmpty ? wans : ipv4).first(where: isUp) {
            state = .connected
            address = (up["ipv4-address"] as? [[String: Any]])?.first?["address"] as? String
        } else {
            state = wans.contains(where: isUp) ? .onlyIPv6 : .disconnected
            address = nil
        }
    }
}

/// Counts torrents by the states of qBittorrent's web API.
struct TorrentCounts: Equatable {
    private(set) var total = 0, downloading = 0, seeding = 0, errors = 0

    /// Stopped and queued torrents only count in the total.
    init(states: [String?]) {
        total = states.count
        for state in states {
            switch state {
            case "downloading", "stalledDL", "forcedDL", "metaDL", "forcedMetaDL", "checkingDL", "allocating":
                downloading += 1
            case "uploading", "stalledUP", "forcedUP", "checkingUP":
                seeding += 1
            case "error", "missingFiles":
                errors += 1
            default:
                break
            }
        }
    }
}

/// Reads the answer of Vaultwarden's admin login.
enum VaultwardenLogin: Equatable {
    /// `cookie` is "NAME=value".
    case accepted(cookie: String)
    case refused
    /// It allows three logins, then one every five minutes.
    case tooMany
    /// No admin page: turned off, or blocked by a proxy.
    case notAvailable

    init(statusCode: Int, setCookie: String?) {
        if let cookie = SetCookie.first(in: setCookie, where: { $0 == "VW_ADMIN" }) {
            self = .accepted(cookie: cookie)
        } else {
            switch statusCode {
            case 401: self = .refused
            case 429: self = .tooMany
            default:  self = .notAvailable
            }
        }
    }
}

/// What to show about a Proxmox cluster, from `cluster/resources`.
struct ProxmoxCluster: Equatable {
    /// `name` is the node or storage it is about.
    struct Peak: Equatable {
        let percent: Int
        let name: String
    }

    let onlineNodes: [String]
    let offlineNodes: [String]
    /// Virtual machines and containers, without templates.
    let guests: Int
    let runningGuests: Int
    /// Of the busiest node and the fullest storage. nil when the account may not see it.
    let cpu: Peak?
    let memory: Peak?
    let storage: Peak?

    init(resources: [[String: Any]]) {
        func number(_ item: [String: Any], _ key: String) -> Double? { (item[key] as? NSNumber)?.doubleValue }
        func items(_ types: String...) -> [[String: Any]] {
            resources.filter { types.contains($0["type"] as? String ?? "") }
        }
        func peak(_ items: [[String: Any]], name: String, _ share: ([String: Any]) -> Double?) -> Peak? {
            items.compactMap { item in
                share(item).map { Peak(percent: Int($0 * 100), name: item[name] as? String ?? "") }
            }.max { $0.percent < $1.percent }
        }
        func used(_ part: String, of whole: String) -> ([String: Any]) -> Double? {
            { item in
                guard let part = number(item, part), let whole = number(item, whole), whole > 0 else { return nil }
                return part / whole
            }
        }

        let nodes = items("node")
        let online = nodes.filter { $0["status"] as? String == "online" }
        onlineNodes = online.compactMap { $0["node"] as? String }.sorted()
        offlineNodes = nodes.filter { $0["status"] as? String != "online" }.compactMap { $0["node"] as? String }.sorted()

        let machines = items("qemu", "lxc").filter { number($0, "template") != 1 }
        guests = machines.count
        runningGuests = machines.filter { $0["status"] as? String == "running" }.count

        cpu = peak(online, name: "node") { number($0, "cpu") }
        memory = peak(online, name: "node", used("mem", of: "maxmem"))
        storage = peak(items("storage"), name: "storage", used("disk", of: "maxdisk"))
    }

    /// The number of failed backups in a list of finished tasks.
    static func failedBackups(_ tasks: [[String: Any]]) -> Int {
        tasks.filter { task in
            guard task["type"] as? String == "vzdump", let status = task["status"] as? String else { return false }
            return status != "OK" && !status.hasPrefix("WARNINGS")
        }.count
    }
}
