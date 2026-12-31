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

/// What Sonarr and Radarr say about themselves, from `health`.
struct ArrHealth: Equatable {
    let messages: [String]
    let hasError: Bool

    init(_ items: [[String: Any]]) {
        // A new version is no problem.
        let problems = items.filter {
            ["warning", "error"].contains($0["type"] as? String ?? "") && $0["source"] as? String != "UpdateCheck"
        }
        let errors = problems.filter { $0["type"] as? String == "error" }
        let others = problems.filter { $0["type"] as? String != "error" }
        messages = (errors + others).map { $0["message"] as? String ?? "Unknown problem" }
        hasError = !errors.isEmpty
    }

    /// The number comes first: alert rules read it.
    var text: String {
        guard let first = messages.first else { return "0" }
        return "\(messages.count): \(first)" + (messages.count > 1 ? " +\(messages.count - 1)" : "")
    }
}

/// Films that Radarr looks for and does not have. Those that are not out yet do not count.
func missingMovies(_ movies: [[String: Any]]) -> Int {
    movies.filter {
        $0["monitored"] as? Bool == true && $0["hasFile"] as? Bool == false && $0["isAvailable"] as? Bool != false
    }.count
}

/// The folder for films or series with the least free space, from `rootfolder`.
struct ArrFreeSpace: Equatable {
    let bytes: Int64
    /// nil when there is only one folder.
    let path: String?

    init?(rootFolders: [[String: Any]]) {
        let folders = rootFolders.compactMap { folder in
            (folder["freeSpace"] as? NSNumber).map { (bytes: $0.int64Value, path: folder["path"] as? String) }
        }
        guard let least = folders.min(by: { $0.bytes < $1.bytes }) else { return nil }
        bytes = least.bytes
        path = folders.count > 1 ? least.path : nil
    }
}

/// Whether AdGuard Home protects, from `control/status`.
enum AdGuardProtection: Equatable {
    case on, off
    /// Turned off for a while; it goes on by itself.
    case paused(minutes: Int)
    /// The DNS server itself does not run.
    case notRunning

    init?(_ status: [String: Any]) {
        guard let isOn = status["protection_enabled"] as? Bool else { return nil }
        let left = (status["protection_disabled_duration"] as? NSNumber)?.doubleValue ?? 0   // milliseconds
        if status["running"] as? Bool == false { self = .notRunning }
        else if isOn { self = .on }
        else { self = left > 0 ? .paused(minutes: Int((left / 60_000).rounded(.up))) : .off }
    }
}

/// Whether Portainer has lost an environment.
func isPortainerEnvironmentDown(_ environment: [String: Any]) -> Bool {
    // Edge agents (4 on Docker, 7 on Kubernetes) call in themselves, so only their heartbeat counts.
    if let type = environment["Type"] as? Int, [4, 7].contains(type) { return environment["Heartbeat"] as? Bool == false }
    return environment["Status"] as? Int == 2
}

/// The disk that is the fullest, from the `fs` list of Glances.
struct FullestDisk: Equatable {
    let percent: Double
    let path: String

    /// nil with fewer than two disks: "Disk" shows the only one.
    init?(_ list: [[String: Any]]) {
        var disks: [String: FullestDisk] = [:]
        for item in list {
            guard let path = item["mnt_point"] as? String, let percent = (item["percent"] as? NSNumber)?.doubleValue,
                  // Read-only images are always full.
                  !["squashfs", "iso9660", "erofs"].contains(item["fs_type"] as? String ?? "") else { continue }
            // In a container one disk is there several times, such as for /etc/hosts.
            let device = item["device_name"] as? String ?? path
            if let known = disks[device], known.path.count <= path.count { continue }
            disks[device] = FullestDisk(percent: percent, path: path)
        }
        guard disks.count > 1, let fullest = disks.values.max(by: { ($0.percent, $1.path) < ($1.percent, $0.path) }) else { return nil }
        self = fullest
    }

    private init(percent: Double, path: String) {
        self.percent = percent
        self.path = path
    }
}

/// Memory in use on an OpenWrt router. The cache is given back when needed, so it is not in use.
func openWrtUsedMemory(_ memory: [String: Int]) -> Int? {
    guard let total = memory["total"], let free = memory["free"], total > 0 else { return nil }
    let available = memory["available"] ?? free + (memory["buffered"] ?? 0) + (memory["cached"] ?? 0)
    return max(0, total - available)
}

/// The answer of an OpenWrt `ubus` call.
enum UbusAnswer {
    case data([String: Any])
    /// The session has ended, or the account may not use this part.
    case denied
    case unexpected

    init(_ body: Data) {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let result = json?["result"] as? [Any] ?? []
        if let code = (json?["error"] as? [String: Any])?["code"] as? Int {
            self = [-32001, -32002].contains(code) ? .denied : .unexpected
        } else if result.first as? Int == 6 {
            self = .denied
        } else if result.count >= 2, result[0] as? Int == 0, let data = result[1] as? [String: Any] {
            self = .data(data)
        } else {
            self = .unexpected
        }
    }
}

/// The last run of each workflow that counts for the state of the project: those of pull requests do not.
func countedRuns(_ runs: [[String: Any]]) -> [[String: Any]] {
    var seen = Set<String>()
    return runs.filter { run in
        guard let name = run["name"] as? String, run["event"] as? String != "pull_request" else { return false }
        return seen.insert(name).inserted
    }
}
