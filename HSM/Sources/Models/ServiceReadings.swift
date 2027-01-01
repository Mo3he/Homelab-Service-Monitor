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

/// A disk that Glances knows, from `fs`.
struct GlancesDisk: Equatable {
    let path: String
    let percent: Double
    let used: Int
    let size: Int
    /// "Disk" for the main one, as before there were others: alerts, order and hidden values use this name.
    var label = "Disk"

    /// Every disk once, the main one first.
    static func list(_ items: [[String: Any]]) -> [GlancesDisk] {
        var found: [String: GlancesDisk] = [:]
        for item in items {
            guard let path = item["mnt_point"] as? String, let percent = (item["percent"] as? NSNumber)?.doubleValue,
                  // Read-only images are always full.
                  !["squashfs", "iso9660", "erofs"].contains(item["fs_type"] as? String ?? "") else { continue }
            // In a container one disk is there several times, such as for /etc/hosts.
            let device = item["device_name"] as? String ?? path
            if let known = found[device], (known.path.count, known.path) <= (path.count, path) { continue }
            found[device] = GlancesDisk(path: path, percent: percent, used: (item["used"] as? NSNumber)?.intValue ?? 0,
                                        size: (item["size"] as? NSNumber)?.intValue ?? 0)
        }
        var disks = found.values.sorted { $0.path < $1.path }
        // The one with "/", otherwise the first that Glances names.
        let first = items.first { $0["mnt_point"] as? String == "/" } ?? items.first
        let main = first.flatMap { found[$0["device_name"] as? String ?? $0["mnt_point"] as? String ?? ""] }
        if let main, let index = disks.firstIndex(of: main) { disks.insert(disks.remove(at: index), at: 0) }
        for index in disks.indices.dropFirst() { disks[index].label = "Disk \(disks[index].path)" }
        return disks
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

/// Reads the answers of Pi-hole 6 about a login.
enum PiholeLogin: Equatable {
    /// `sid` is nil when this Pi-hole has no password.
    case accepted(sid: String?)
    case refused
    /// Two-factor login is on. An app password works without the code.
    case secondStepNeeded
    /// Too many logins, or too many sessions that are still open.
    case tooMany
    /// No answer of version 6. Version 5 does not know `/api/auth`.
    case otherVersion

    init(statusCode: Int, body: Data) {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let session = json?["session"] as? [String: Any]
        let error = (json?["error"] as? [String: Any])?["key"] as? String
        if statusCode == 200, session?["valid"] as? Bool == true {
            self = .accepted(sid: (session?["sid"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        } else if session != nil {
            self = .refused
        } else if error != nil {
            switch statusCode {
            case 429: self = .tooMany
            // The code is missing: the password was right.
            case 400: self = .secondStepNeeded
            default:  self = .refused
            }
        } else {
            self = .otherVersion
        }
    }
}

/// What to show about a Pi-hole, from version 5 or 6.
struct PiholeSummary: Equatable {
    enum Blocking: Equatable {
        case on, off
        /// Turned off for a while; it goes on by itself.
        case paused(minutes: Int)
    }

    var blocked: Int?
    var percent: Double?
    var queries: Int?
    var clients: Int?
    var domains: Int?
    var gravityUpdated: Date?
    var blocking: Blocking?

    /// `api.php?summaryRaw`. nil when it is not that answer: without the token it is an empty list.
    init?(version5 json: Any) {
        guard let json = json as? [String: Any], json["dns_queries_today"] != nil || json["status"] != nil else { return nil }
        blocked = Self.number(json["ads_blocked_today"])?.intValue
        percent = Self.number(json["ads_percentage_today"])?.doubleValue
        queries = Self.number(json["dns_queries_today"])?.intValue
        clients = Self.number(json["unique_clients"])?.intValue
        domains = Self.number(json["domains_being_blocked"])?.intValue
        gravityUpdated = Self.date((json["gravity_last_updated"] as? [String: Any])?["absolute"])
        blocking = (json["status"] as? String).map { $0 == "enabled" ? .on : .off }
    }

    /// `stats/summary` and `dns/blocking`.
    init?(version6 json: Any, blocking status: [String: Any]?) {
        guard let json = json as? [String: Any], let queries = json["queries"] as? [String: Any] else { return nil }
        let gravity = json["gravity"] as? [String: Any]
        blocked = Self.number(queries["blocked"])?.intValue
        percent = Self.number(queries["percent_blocked"])?.doubleValue
        self.queries = Self.number(queries["total"])?.intValue
        clients = Self.number((json["clients"] as? [String: Any])?["active"])?.intValue
        domains = Self.number(gravity?["domains_being_blocked"])?.intValue
        gravityUpdated = Self.date(gravity?["last_update"])
        switch status?["blocking"] as? String {
        case "enabled":
            blocking = .on
        case "disabled", "failed":
            let seconds = Self.number(status?["timer"])?.doubleValue ?? 0
            blocking = seconds > 0 ? .paused(minutes: Int((seconds / 60).rounded(.up))) : .off
        default:
            blocking = nil
        }
    }

    private static func number(_ value: Any?) -> NSNumber? { value as? NSNumber }

    /// 0 means unknown.
    private static func date(_ value: Any?) -> Date? {
        guard let seconds = number(value)?.doubleValue, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}

/// One message of a JSON-RPC 2.0 connection, as TrueNAS uses.
enum JSONRPCReply {
    case result(Any)
    case failed(code: Int)
    /// Not the answer to this call, such as a notification.
    case other

    static let unknownMethod = -32601

    init(_ body: Data, id: Int) {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any], json["id"] as? Int == id else {
            self = .other
            return
        }
        if let error = json["error"] as? [String: Any] {
            self = .failed(code: error["code"] as? Int ?? 0)
        } else {
            self = .result(json["result"] ?? NSNull())
        }
    }
}

/// How to talk to a TrueNAS server.
enum TrueNASAPI: Equatable {
    /// Up to 25.10. Gives a warning there from 25.04 on.
    case rest
    /// From 25.04 on, and the only one from 26 on.
    case webSocket
    /// Only the WebSocket is left, and TrueNAS revokes a key for good when it arrives there over HTTP.
    case needsHTTPS

    /// `versions` is the answer of `/api/versions`, such as ["v25.04.0", "v25.10.0"]. Older ones do not know it.
    init(versions: Any?, isHTTPS: Bool) {
        guard let versions = versions as? [String], !versions.isEmpty else { self = .rest; return }
        if isHTTPS { self = .webSocket; return }
        let newest = versions.compactMap { Int($0.drop { !$0.isNumber }.prefix { $0.isNumber }) }.max() ?? 0
        self = newest >= 26 ? .needsHTTPS : .rest
    }
}

/// What to show about the pools of TrueNAS.
struct TrueNASPools: Equatable {
    let total: Int
    let healthy: Int
    /// The fullest one. nil when no pool tells its size.
    let fullest: (percent: Int, name: String)?

    init(_ pools: [[String: Any]]) {
        total = pools.count
        healthy = pools.filter { $0["healthy"] as? Bool == true }.count
        fullest = pools.compactMap { pool -> (percent: Int, name: String)? in
            guard let size = (pool["size"] as? NSNumber)?.doubleValue, size > 0,
                  let used = (pool["allocated"] as? NSNumber)?.doubleValue else { return nil }
            return (Int(used / size * 100), pool["name"] as? String ?? "")
        }.max { $0.percent < $1.percent }
    }

    static func == (a: Self, b: Self) -> Bool {
        a.total == b.total && a.healthy == b.healthy && a.fullest?.percent == b.fullest?.percent && a.fullest?.name == b.fullest?.name
    }
}

/// The alerts of TrueNAS that nobody has dismissed.
struct TrueNASAlerts: Equatable {
    let critical: Int
    let errors: Int
    let warnings: Int

    init(_ alerts: [[String: Any]]) {
        let levels = alerts.filter { $0["dismissed"] as? Bool != true }.map { $0["level"] as? String ?? "" }
        critical = levels.filter { ["CRITICAL", "ALERT", "EMERGENCY"].contains($0) }.count
        errors = levels.filter { $0 == "ERROR" }.count
        warnings = levels.filter { $0 == "WARNING" }.count
    }
}

/// The version of an update for TrueNAS, or nil when there is none.
/// `status` is the answer of `update.status` (25.10 and newer) or `update.check_available` (before).
func trueNASUpdate(_ status: [String: Any]) -> String? {
    if let new = (status["status"] as? [String: Any])?["new_version"] as? [String: Any] {
        return new["version"] as? String ?? "Available"
    }
    return status["status"] as? String == "AVAILABLE" ? status["version"] as? String ?? "Available" : nil
}

/// The certificate of Nginx Proxy Manager that ends first.
struct NextCertificate: Equatable {
    /// 0 when it has already ended.
    let days: Int
    let name: String

    /// nil when no date can be read.
    init?(_ certificates: [[String: Any]], now: Date = Date()) {
        let dated = certificates.compactMap { certificate -> (date: Date, name: String)? in
            guard let date = (certificate["expires_on"] as? String).flatMap(CertificateExpiry.date) else { return nil }
            let nice = certificate["nice_name"] as? String ?? ""
            return (date, nice.isEmpty ? (certificate["domain_names"] as? [String])?.first ?? "Certificate" : nice)
        }
        guard let next = dated.min(by: { $0.date < $1.date }) else { return nil }
        days = max(0, Int(next.date.timeIntervalSince(now) / 86400))
        name = next.date <= now ? "\(next.name) (expired)" : next.name
    }

    /// The number comes first: alert rules read it.
    var text: String { "\(days) day\(days == 1 ? "" : "s"): \(name)" }
}

/// The traffic of the interface to the network, from the `network` list of Glances. Bytes per second.
struct GlancesNetwork: Equatable {
    let received: Double
    let sent: Double

    init?(_ list: [[String: Any]]) {
        func number(_ item: [String: Any], _ key: String) -> Double? { (item[key] as? NSNumber)?.doubleValue }
        func name(_ item: [String: Any]) -> String { item["interface_name"] as? String ?? "" }
        /// Version 4 calls it "gauge", version 3 "cumulative". Counted since the start, so the choice does not jump.
        func total(_ item: [String: Any]) -> Double {
            let version4 = (number(item, "bytes_recv_gauge") ?? 0) + (number(item, "bytes_sent_gauge") ?? 0)
            return max(version4, number(item, "cumulative_cx") ?? 0)
        }
        // Those of containers, virtual machines and VPNs repeat traffic of the real one.
        let inner = ["lo", "docker", "br-", "veth", "virbr", "vnet", "tap", "tun", "wg", "tailscale", "cni", "flannel", "cali", "podman"]
        let outer = list.filter { item in !inner.contains { name(item).hasPrefix($0) } }
        guard let item = (outer.isEmpty ? list.filter { !name($0).hasPrefix("lo") } : outer).max(by: { total($0) < total($1) }) else { return nil }

        func rate(_ version4: String, _ version3: String) -> Double? {
            if let rate = number(item, version4) { return rate }
            // Version 3 gives the bytes since its last look.
            guard let bytes = number(item, version3), let seconds = number(item, "time_since_update"), seconds > 0 else { return nil }
            return bytes / seconds
        }
        guard let received = rate("bytes_recv_rate_per_sec", "rx"), let sent = rate("bytes_sent_rate_per_sec", "tx") else { return nil }
        self.received = received
        self.sent = sent
    }
}

/// The hottest parts, from the `sensors` list of Glances.
struct GlancesTemperatures: Equatable {
    struct Reading: Equatable {
        let name: String
        let value: Double
        let warning: Double
        let critical: Double
    }

    /// The hottest core or the processor as a whole.
    let cpu: Reading?
    /// The hottest of all others, such as disks.
    let other: Reading?

    init(_ sensors: [[String: Any]]) {
        /// Some sensors give 0 or 65261 as a limit.
        func limit(_ value: Any?, else usual: Double) -> Double {
            guard let number = (value as? NSNumber)?.doubleValue, (30..<200).contains(number) else { return usual }
            return number
        }
        let readings = sensors.compactMap { sensor -> (isCPU: Bool, reading: Reading)? in
            guard sensor["unit"] as? String == "C" || (sensor["type"] as? String ?? "").contains("temperature"),
                  let name = sensor["label"] as? String,
                  let value = (sensor["value"] as? NSNumber)?.doubleValue, value > 0, value < 200 else { return nil }
            let lower = name.lowercased()
            let isCPU = ["cpu", "core", "package", "tctl", "tdie"].contains { lower.contains($0) }
            return (isCPU, isCPU ? Reading(name: name, value: value, warning: 70, critical: 85)
                                 : Reading(name: name, value: value, warning: limit(sensor["warning"], else: 70),
                                           critical: limit(sensor["critical"], else: 85)))
        }
        func hottest(_ isCPU: Bool) -> Reading? {
            readings.filter { $0.isCPU == isCPU }.map(\.reading).max { $0.value < $1.value }
        }
        cpu = hottest(true)
        other = hottest(false)
    }

    /// Up to build 9 three cores had their own value, such as "Core 0". A rule for one of them now belongs to
    /// "CPU temp". `key` is "serviceID:label".
    static func currentRuleKey(_ key: String) -> String {
        key.replacingOccurrences(of: #":(Core|Package id) \d+$"#, with: ":CPU temp", options: .regularExpression)
    }
}

/// What Glances warns about now, from its `alert` list. That list also has what is over.
func glancesWarnings(_ list: [Any]) -> [String] {
    let names = ["CPU_TOTAL": "CPU", "CPU_IOWAIT": "Disk wait", "MEM": "Memory", "MEMSWAP": "Swap", "LOAD": "Load"]
    return list.compactMap { item -> String? in
        let end: Any?, type: String?
        if let item = item as? [String: Any] {
            (end, type) = (item["end"], item["type"] as? String)
        } else if let item = item as? [Any], item.count > 3 {   // version 3: [begin, end, state, type, ...]
            (end, type) = (item[1], item[3] as? String)
        } else {
            return nil
        }
        guard let end = (end as? NSNumber)?.doubleValue, end < 0, let type else { return nil }
        return names[type] ?? type
    }
}

/// Names from the states of Home Assistant.
enum HomeAssistantNames {
    static func updates(_ states: [[String: Any]]) -> [String] {
        states.filter { id($0).hasPrefix("update.") && $0["state"] as? String == "on" }
            .map { name($0, without: [" update"]) }.sorted()
    }

    /// Batteries at 20% or less, the emptiest first. nil without any battery.
    static func lowBatteries(_ states: [[String: Any]]) -> [String]? {
        var levels: [String: Double] = [:]
        var known = false
        for entity in states where attributes(entity)["device_class"] as? String == "battery" {
            guard let state = entity["state"] as? String else { continue }
            let name = name(entity, without: [" battery level", " battery"])
            if id(entity).hasPrefix("binary_sensor."), ["on", "off"].contains(state) {
                known = true   // "on" means low; it has no level
                if state == "on", levels[name] == nil { levels[name] = -1 }
            } else if id(entity).hasPrefix("sensor."), let level = Double(state), level.isFinite {
                known = true
                if level <= 20 { levels[name] = level }
            }
        }
        guard known else { return nil }
        return levels.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
            .map { $0.value < 0 ? $0.key : "\($0.key) \(Int($0.value))%" }
    }

    private static func id(_ entity: [String: Any]) -> String { entity["entity_id"] as? String ?? "" }
    private static func attributes(_ entity: [String: Any]) -> [String: Any] { entity["attributes"] as? [String: Any] ?? [:] }

    private static func name(_ entity: [String: Any], without endings: [String]) -> String {
        let name = attributes(entity)["friendly_name"] as? String ?? id(entity)
        for ending in endings where name.lowercased().hasSuffix(ending) && name.count > ending.count {
            return String(name.dropLast(ending.count))
        }
        return name
    }
}

/// The name of a container, from Docker's list.
func containerName(_ container: [String: Any]) -> String {
    let name = (container["Names"] as? [String])?.first.map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 }
    return name ?? (container["Id"] as? String).map { String($0.prefix(12)) } ?? "Container"
}

/// How much of a UGREEN NAS is in use, from `taskmgr/stat/get_all`, or from the shorter `stat/overview`.
struct UGreenUse: Equatable {
    let cpu: Double?
    let memory: Double?
    /// In bytes. nil when only the percentage is known.
    let memoryUsed: Double?
    let memoryTotal: Double?

    init(_ answer: Any?) {
        let data = (answer as? [String: Any])?["data"] as? [String: Any]
        let overview = data?["overview"] as? [String: Any]
        func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init) }
        /// The overview has a list for each part, the part itself has one named "series".
        func percent(_ part: String) -> Double? {
            let lists = [overview?[part], (data?[part] as? [String: Any])?["series"]]
            return lists.lazy.compactMap { number((($0 as? [[String: Any]])?.first ?? $0 as? [String: Any])?["used_percent"]) }.first
        }
        let structure = (data?["mem"] as? [String: Any])?["structure"] as? [String: Any]
        if let used = number(structure?["used"]), let total = number(structure?["total"]), total > 0 {
            (memoryUsed, memoryTotal) = (used, total)
            memory = percent("mem") ?? used / total * 100
        } else {
            (memoryUsed, memoryTotal) = (nil, nil)
            memory = percent("mem")
        }
        cpu = percent("cpu")
    }
}
