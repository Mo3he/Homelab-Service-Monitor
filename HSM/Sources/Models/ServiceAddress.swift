import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking   // URLResponse on Linux
#endif

// Address, network and sign-in rules without any UI or Apple-only framework, so that
// `swift test` can check them on any computer (see Package.swift).

/// What kind of address a host is.
enum HostKind: Equatable {
    /// Only reachable in the home network: private IP, `.local`, a name without a dot, `.lan` and similar.
    case local
    /// An IP address that is not in a private range. VPN addresses (100.64.0.0/10) count here too.
    case otherAddress
    /// A name. Only a DNS lookup shows whether it belongs to the home network.
    case name

    private static let localSuffixes = [".local", ".lan", ".home.arpa", ".internal", ".localdomain"]

    init(host raw: String) {
        let host = HostKind.normalized(raw)
        if let v4 = HostKind.ipv4(host) {
            self = HostKind.isPrivate(v4) ? .local : .otherAddress
        } else if host.contains(":") {
            self = HostKind.isPrivateIPv6(host) ? .local : .otherAddress
        } else if host == "localhost" || (!host.isEmpty && !host.contains("."))
                    || HostKind.localSuffixes.contains(where: host.hasSuffix) {
            self = .local
        } else {
            self = .name
        }
    }

    /// Lowercase, without brackets around an IPv6 address and without the final dot of a full name.
    static func normalized(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host = String(host.dropLast()) }
        return host
    }

    /// True when a name's addresses all belong to a private network. One public address is
    /// enough to make the service reachable from outside.
    static func allPrivate(_ addresses: [String]) -> Bool {
        !addresses.isEmpty && addresses.allSatisfy { HostKind(host: $0) == .local }
    }

    /// Whether iOS lets the app accept a self-signed certificate for this host. For a full name it
    /// refuses the connection itself and never asks the app. Names that may be reached over plain
    /// HTTP (see NSExceptionDomains in Info.plist) are not checked that strictly.
    static func acceptsOwnCertificate(_ raw: String) -> Bool {
        let host = normalized(raw)
        if ipv4(host) != nil || host.contains(":") || !host.contains(".") || host.hasSuffix(".local") { return true }
        return ["ts.net", "netbird.cloud", "netbird.selfhosted"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Whether iOS refuses plain HTTP to this host. The exceptions are the same as above.
    /// False for something that still looks like an unfinished IP address.
    static func blocksPlainHTTP(_ raw: String) -> Bool {
        let last = normalized(raw).split(separator: ".").last ?? ""
        return !acceptsOwnCertificate(raw) && !last.allSatisfy(\.isNumber)
    }

    private static func ipv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { UInt8($0) }
        return parts.count == 4 && bytes.count == 4 ? bytes : nil
    }

    private static func isPrivate(_ b: [UInt8]) -> Bool {
        b[0] == 10 || b[0] == 127
            || (b[0] == 172 && (16...31).contains(b[1]))
            || (b[0] == 192 && b[1] == 168)
            || (b[0] == 169 && b[1] == 254)
    }

    private static func isPrivateIPv6(_ host: String) -> Bool {
        if host == "::1" { return true }
        guard let first = host.split(separator: ":", omittingEmptySubsequences: false).first,
              let value = UInt16(first, radix: 16) else { return false }
        return value & 0xFE00 == 0xFC00 || value & 0xFFC0 == 0xFE80   // fc00::/7, fe80::/10
    }
}

/// Decides whether services in the home network are expected to answer.
struct LocalReachability: Equatable {
    var userOverride = false
    var isOnWiFi = true
    var likelyVPN = false
    /// Result of the last probe. nil = not probed on this network yet.
    var probe: Bool?

    /// A probe result always wins. iOS does not reliably report a VPN that carries only part of
    /// the traffic, and a VPN that is on does not have to lead home. Without a result, Wi-Fi or
    /// a VPN is taken as a good sign and mobile data is not.
    var canReachLocal: Bool {
        if userOverride { return true }
        return probe ?? (isOnWiFi || likelyVPN)
    }

    /// When no service answers although the device still has the address it had when one did,
    /// the network is the same and the services are really down. Pausing would hide the outage.
    static func result(answered: Bool, deviceIP: String?, lastHomeIP: String?) -> Bool {
        answered || (deviceIP != nil && deviceIP == lastHomeIP)
    }
}

/// Text for `application/x-www-form-urlencoded` bodies. `.urlQueryAllowed` and `URLComponents`
/// leave "+" (and the first one also "&") as they are, which breaks passwords that contain them.
enum FormBody {
    private static let allowed = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encode(_ fields: [(name: String, value: String)]) -> Data {
        let pairs = fields.map { "\(escape($0.name))=\(escape($0.value))" }
        return Data(pairs.joined(separator: "&").utf8)
    }

    static func escape(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}

/// Reads the answer of qBittorrent's login request.
enum QBittorrentLogin: Equatable {
    /// `cookie` is "NAME=value", or nil when the server needs no session.
    case accepted(cookie: String?)
    case refused
    /// Not an answer about the login at all (redirect, proxy error, other server).
    case unexpected(statusCode: Int)

    /// Up to 5.x a wrong password gives 200 with "Fails."; newer versions answer 401.
    /// 403 means that the address is banned after too many attempts.
    init(statusCode: Int, setCookie: String?, body: String) {
        switch statusCode {
        case 401, 403:
            self = .refused
        case 200..<300:
            let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if text == "Fails." {
                self = .refused
            } else if let cookie = QBittorrentLogin.sessionCookie(in: setCookie) {
                self = .accepted(cookie: cookie)
            } else if text.isEmpty || text == "Ok." {
                self = .accepted(cookie: nil)
            } else {
                self = .unexpected(statusCode: statusCode)
            }
        default:
            self = .unexpected(statusCode: statusCode)
        }
    }

    /// The session cookie is "SID", or "QBT_SID_<port>" on newer servers. A proxy can add its own
    /// cookies, which URLSession joins into one line with commas.
    static func sessionCookie(in header: String?) -> String? {
        SetCookie.first(in: header) { $0 == "SID" || $0.hasPrefix("QBT_SID_") }
    }
}

/// Reads a `Set-Cookie` header, in which URLSession joins several cookies into one line with commas.
enum SetCookie {
    /// The first cookie with a value whose name fits, as "NAME=value", without attributes such as Path.
    static func first(in header: String?, where fits: (String) -> Bool) -> String? {
        guard let header else { return nil }
        for part in header.components(separatedBy: CharacterSet(charactersIn: ";,")) {
            let pair = part.trimmingCharacters(in: .whitespaces)
            guard let equals = pair.firstIndex(of: "=") else { continue }
            if fits(String(pair[..<equals])), pair.index(after: equals) != pair.endIndex { return pair }
        }
        return nil
    }
}

/// The two kinds of UniFi server. UniFi OS runs on consoles such as the Dream Machine and in UniFi
/// OS Server; there the Network application sits behind a prefix and UniFi OS does the login.
enum UnifiServer: Equatable {
    case classic, unifiOS

    /// The classic controller answers /status with JSON, also without a login. UniFi OS sends its web page.
    init(statusAnswer: Data) {
        let root = (try? JSONSerialization.jsonObject(with: statusAnswer)) as? [String: Any]
        self = root?["meta"] is [String: Any] ? .classic : .unifiOS
    }

    var loginPath: String { self == .classic ? "/api/login" : "/api/auth/login" }
    var healthPath: String { path("stat/health") }

    func path(_ name: String) -> String { (self == .classic ? "" : "/proxy/network") + "/api/s/default/" + name }
}

/// Reads the answer of a UniFi login request.
enum UnifiLogin: Equatable {
    /// `cookie` is "NAME=value".
    case accepted(cookie: String)
    case refused
    /// The account has two-factor login, which the app cannot answer.
    case secondStepNeeded
    /// Too many logins in a short time.
    case tooMany
    case unexpected(statusCode: Int)

    init(server: UnifiServer, statusCode: Int, setCookie: String?, body: String) {
        let text = body.lowercased()
        switch statusCode {
        case 200..<300:
            let cookie = SetCookie.first(in: setCookie) {
                server == .classic ? $0 == "unifises" : $0 == "TOKEN" || $0.hasSuffix("_TOKEN")
            }
            self = cookie.map { .accepted(cookie: $0) } ?? .unexpected(statusCode: statusCode)
        case 499:
            self = .secondStepNeeded
        case 400 where server == .classic, 401, 403:
            self = text.contains("2fa") || text.contains("mfa") ? .secondStepNeeded : .refused
        case 429:
            self = .tooMany
        default:
            self = .unexpected(statusCode: statusCode)
        }
    }
}

/// One device from UniFi's device list.
struct UnifiDevice: Equatable {
    enum Interruption: Equatable { case restarted, lostContact }

    let name: String
    /// "uap" is an access point, "usw" a switch.
    let type: String
    let isOffline: Bool
    let hasUpdate: Bool
    /// UniFi's own rating of the WiFi connections, in percent. nil without WiFi clients.
    let experience: Int?
    /// In the last 24 hours. nil while the device is offline.
    let interruption: Interruption?

    /// nil for a device that is not set up in this UniFi.
    init?(_ json: [String: Any]) {
        guard json["adopted"] as? Bool == true, let type = json["type"] as? String else { return nil }
        func number(_ key: String) -> Int? { (json[key] as? NSNumber)?.intValue }
        self.type = type
        name = [json["name"], json["model"]].lazy.compactMap { $0 as? String }.first { !$0.isEmpty } ?? "Device"
        // Others are for a moment, such as 4 while it updates.
        isOffline = number("state") == 0
        hasUpdate = json["upgradable"] as? Bool ?? false
        let rating = number("satisfaction") ?? -1
        experience = type == "uap" && !isOffline && rating >= 0 && number("num_sta") ?? 0 > 0 ? rating : nil

        // `last_seen` is the server's clock, which can differ from the phone's.
        guard !isOffline, let now = number("last_seen"), let connected = number("connected_at"),
              let uptime = number("uptime"), now - connected < 24 * 3600,
              connected - (number("adopted_at") ?? 0) > 600 else {
            interruption = nil
            return
        }
        // After a start the device connects within minutes.
        interruption = uptime - (now - connected) < 300 ? .restarted : .lostContact
    }
}

/// What to show about the devices of a UniFi network.
struct UnifiDevices: Equatable {
    struct Count: Equatable {
        let online: Int
        let total: Int
    }

    /// nil without a device of that kind.
    let accessPoints: Count?
    let switches: Count?
    /// nil when the answer does not count devices.
    let offline: Int?
    /// Empty when only the counts are known.
    let list: [UnifiDevice]

    init(list: [UnifiDevice]) {
        func count(_ type: String) -> Count? {
            let devices = list.filter { $0.type == type }
            return devices.isEmpty ? nil : Count(online: devices.filter { !$0.isOffline }.count, total: devices.count)
        }
        accessPoints = count("uap")
        switches = count("usw")
        offline = list.filter(\.isOffline).count
        self.list = list
    }

    /// From the health answer, for when the device list cannot be read. It has one part for each
    /// kind: "wlan" for access points, "lan" for switches, "wan" for the gateway.
    init(health: [[String: Any]]) {
        func part(_ name: String) -> [String: Any]? { health.first { $0["subsystem"] as? String == name } }
        func count(_ name: String) -> Count? {
            guard let part = part(name), let total = part["num_adopted"] as? Int, total > 0 else { return nil }
            return Count(online: max(0, total - (part["num_disconnected"] as? Int ?? 0)), total: total)
        }
        accessPoints = count("wlan")
        switches = count("lan")
        let gone = ["wlan", "lan", "wan"].compactMap { part($0)?["num_disconnected"] as? Int }
        offline = gone.isEmpty ? nil : gone.reduce(0, +)
        list = []
    }

    var offlineText: String? {
        let names = list.filter(\.isOffline).map(\.name)
        return names.isEmpty ? offline.map(String.init) : Self.text(names)
    }

    var interruptionText: String {
        let affected = list.filter { $0.interruption != nil }
        guard affected.count == 1, let device = affected.first else { return Self.text(affected.map(\.name)) }
        return Self.text([device.name + (device.interruption == .restarted ? " restarted" : " lost contact")])
    }

    /// Each device with what happened to it.
    var interruptionNames: [String] {
        list.compactMap { device in device.interruption.map { device.name + ($0 == .restarted ? " restarted" : " lost contact") } }
    }

    /// The access point with the lowest rating.
    var worst: (name: String, experience: Int)? {
        list.compactMap { device in device.experience.map { (device.name, $0) } }.min { $0.1 < $1.1 }
    }

    /// The number comes first: alert rules read it.
    static func text(_ names: [String]) -> String {
        guard !names.isEmpty else { return "0" }
        let more = names.count > 2 ? " +\(names.count - 2)" : ""
        return "\(names.count): " + names.prefix(2).joined(separator: ", ") + more
    }
}

/// Updates of UniFi itself: its applications and UniFi OS. nil means unknown, which is not "none".
enum UnifiUpdates {
    /// From /api/system of UniFi OS. There `stat/sysinfo` says "no update" also when there is one.
    static func unifiOS(_ system: Any?) -> [String]? {
        let root = system as? [String: Any]
        let applications = (root?["apps"] as? [String: Any])?["controllers"] as? [[String: Any]]
        let consoles = (root?["devices"] as? [String: Any])?["unifiOS"] as? [[String: Any]]

        var found: [String] = []
        for application in applications ?? [] where application["isInstalled"] as? Bool != false {
            guard let version = newVersion(application) else { continue }
            let name = application["name"] as? String ?? ""
            found.append("UniFi \(name.isEmpty ? "application" : name.prefix(1).uppercased() + name.dropFirst()) \(version)")
        }
        for console in consoles ?? [] {
            guard let version = newVersion(console) else { continue }
            let name = (consoles?.count ?? 0) > 1 ? console["name"] as? String : nil
            found.append("\(name ?? "UniFi OS") \(version)")
        }
        return found.isEmpty && (applications == nil || consoles == nil) ? nil : found
    }

    /// From `stat/sysinfo` of the classic controller.
    static func classic(_ rows: [[String: Any]]?) -> [String]? {
        guard let isAvailable = rows?.first?["update_available"] as? Bool else { return nil }
        return isAvailable ? ["UniFi Network"] : []
    }

    static func text(server: [String]?, devices: [String]) -> String {
        guard let server else {
            return devices.isEmpty ? "Unknown" : UnifiDevices.text(devices) + " (UniFi unknown)"
        }
        return UnifiDevices.text(server + devices)
    }

    /// The new version, or null when there is none.
    private static func newVersion(_ json: [String: Any]) -> String? {
        (json["updateAvailable"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Jellyfin 12 ignores `X-MediaBrowser-Token` unless old sign-in methods are turned on again.
enum JellyfinAuth {
    static func headers(token: String) -> [String: String] {
        ["Authorization": "MediaBrowser Token=\"\(FormBody.escape(token))\""]
    }
}

/// Reads a `Link` header, with which GitHub tells how many pages there are. With one entry per
/// page that is the number of entries.
enum PageLinks {
    /// nil when there is only one page.
    static func lastPage(in header: String?) -> Int? {
        guard let link = header?.components(separatedBy: ",").first(where: { $0.contains("rel=\"last\"") }),
              let start = link.range(of: "[?&]page=", options: .regularExpression) else { return nil }
        return Int(link[start.upperBound...].prefix(while: \.isNumber))
    }
}

/// Redirects can lose a login, or carry it somewhere else.
enum Redirect {
    /// True for a redirect from HTTPS to anything else. It must not be followed: the key or
    /// password in the request would be sent unencrypted.
    static func isDowngrade(from old: URL?, to new: URL?) -> Bool {
        old?.scheme?.lowercased() == "https" && new?.scheme?.lowercased() != "https"
    }

    /// True when the answer comes from another scheme, host or port than the request was sent to
    /// (a POST login has then become a GET and the Authorization header can be gone), or is a
    /// redirect that was not followed.
    static func happened(from sent: URL?, to final: URL?, statusCode: Int?) -> Bool {
        if let statusCode, (300..<400).contains(statusCode) { return true }
        guard let sent, let final else { return false }
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return sent.scheme?.lowercased() != final.scheme?.lowercased()
            || sent.host?.lowercased() != final.host?.lowercased()
            || port(sent) != port(final)
    }

    static func happened(from sent: URL?, response: URLResponse) -> Bool {
        happened(from: sent, to: response.url, statusCode: (response as? HTTPURLResponse)?.statusCode)
    }
}

/// Splits what a user types or pastes into a host field: "https://nas.example:8443/path".
struct HostParts: Equatable {
    var host: String
    var port: Int?
    var scheme: ServiceScheme?

    init(_ raw: String) {
        var value = raw
        for candidate in ServiceScheme.allCases where value.lowercased().hasPrefix(candidate.rawValue + "://") {
            scheme = candidate
            value = String(value.dropFirst(candidate.rawValue.count + 3))
            break
        }
        if let slash = value.firstIndex(of: "/") { value = String(value[..<slash]) }
        // More than one colon without brackets is an IPv6 address, and not a port.
        let bareIPv6 = !value.hasPrefix("[") && value.filter { $0 == ":" }.count > 1
        if !bareIPv6, let colon = value.lastIndex(of: ":"),
           let number = Int(value[value.index(after: colon)...]), (1...65535).contains(number) {
            value = String(value[..<colon])
            port = number
        }
        host = value.trimmingCharacters(in: .whitespaces)
    }

    /// Whether a change of the text field came from pasting. Only for an empty field: fast typing
    /// can arrive as several characters at once and must not be split halfway.
    static func isPaste(from old: String, to new: String) -> Bool { old.isEmpty && new.count > 1 }
}
