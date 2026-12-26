import Foundation

struct Service: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var scheme: ServiceScheme
    var serviceType: ServiceType { didSet { typeName = serviceType.nameForNewerVersions } }
    /// The real type, when `serviceType` is stored as "generic" for older versions. Can also be the
    /// name of a type that this version does not know yet: it is kept, so that nothing is lost.
    private(set) var typeName: String?
    var group: String?       // user-defined group/tag for organization
    var apiKey: String?      // token-based auth (Home Assistant, Portainer, Jellyfin, GitHub)
    var username: String?    // credential-based auth (AdGuard, qBittorrent)
    var password: String?    // credential-based auth
    var status: ServiceStatus
    var lastChecked: Date?
    var latencyMs: Double?
    var httpStatusCode: Int?
    /// Override the global auto-refresh interval for this service (seconds). nil = use global setting.
    var checkInterval: Double?
    /// Whether offline/recovery notifications are enabled for this service. Defaults to true.
    var notificationsEnabled: Bool
    /// User opt-in: trust self-signed / invalid TLS certificates for this service. Off by default.
    var allowSelfSignedCert: Bool
    /// Override the ping path (e.g. "/health"). nil = use ServiceType's default.
    var customPingPath: String?
    /// Latency above this (ms) should report as `.degraded` even on 2xx. nil = no threshold.
    var latencyDegradedMs: Double?
    /// User-chosen SF Symbol name override. nil = use serviceType default.
    var customIcon: String?
    /// Fallback host (e.g. VPN address) tried if the primary host is unreachable.
    var failoverHost: String?
    /// Port and scheme of the second address. nil = same as the primary address, which is also
    /// what data written by 1.1.2 and older means.
    var failoverPort: Int?
    var failoverScheme: ServiceScheme?
    /// Same opt-in as `allowSelfSignedCert`, for the second address.
    var failoverAllowSelfSignedCert: Bool?
    /// User setting: this service only exists in the home network, so never report it as offline
    /// elsewhere. nil/false = decide from the address.
    var homeNetworkOnly: Bool?
    /// Subnet prefix this service lives on (e.g. "192.168.1"). Only checked when device
    /// IP matches this prefix; ignored if nil (any local network).
    var homeNetwork: String?
    /// Bumped to the current time whenever a user-editable field changes (see
    /// `ServiceStore.bumpDefinitionRevision`). Used ONLY to resolve which device's copy of a
    /// service's definition wins during iCloud merge — deliberately separate from `lastChecked`,
    /// which advances on every status poll and would otherwise make the device that checks a
    /// service most often always "win", starving definition edits made on other devices.
    var definitionRevision: Date?

    // Explicit CodingKeys so that adding new optional fields never breaks
    // decoding of older stored data (missing keys decode as nil).
    enum CodingKeys: String, CodingKey {
        case id, name, host, port, scheme, serviceType, typeName, group
        case apiKey, username, password
        case status, lastChecked, latencyMs, httpStatusCode
        case checkInterval, notificationsEnabled
        case allowSelfSignedCert, customPingPath, latencyDegradedMs
        case customIcon, failoverHost, homeNetwork, definitionRevision
        case failoverPort, failoverScheme, failoverAllowSelfSignedCert, homeNetworkOnly
    }

    init(id: UUID = UUID(), name: String, host: String, port: Int, scheme: ServiceScheme = .http,
         group: String? = nil, apiKey: String? = nil, username: String? = nil, password: String? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.scheme = scheme
        self.serviceType = ServiceType.detect(from: name)
        self.typeName = serviceType.nameForNewerVersions
        self.group = group
        self.apiKey = apiKey
        self.username = username
        self.password = password
        self.status = .unknown
        self.checkInterval = nil
        self.notificationsEnabled = true
        self.allowSelfSignedCert = false
        self.customPingPath = nil
        self.latencyDegradedMs = nil
        self.customIcon = nil
    }

    /// Custom decoder so that new fields added after initial release default gracefully.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id              = try c.decode(UUID.self,          forKey: .id)
        name            = try c.decode(String.self,        forKey: .name)
        host            = try c.decode(String.self,        forKey: .host)
        port            = try c.decode(Int.self,           forKey: .port)
        scheme          = try c.decode(ServiceScheme.self, forKey: .scheme)
        let newerType   = (try? c.decodeIfPresent(String.self, forKey: .typeName)).flatMap { $0 }
        typeName        = newerType
        serviceType     = try newerType.flatMap(ServiceType.init) ?? c.decode(ServiceType.self, forKey: .serviceType)
        group           = try c.decodeIfPresent(String.self,        forKey: .group)
        apiKey          = try c.decodeIfPresent(String.self,        forKey: .apiKey)
        username        = try c.decodeIfPresent(String.self,        forKey: .username)
        password        = try c.decodeIfPresent(String.self,        forKey: .password)
        status          = try c.decode(ServiceStatus.self,          forKey: .status)
        lastChecked     = try c.decodeIfPresent(Date.self,          forKey: .lastChecked)
        latencyMs       = try c.decodeIfPresent(Double.self,        forKey: .latencyMs)
        httpStatusCode  = try c.decodeIfPresent(Int.self,           forKey: .httpStatusCode)
        checkInterval   = try c.decodeIfPresent(Double.self,        forKey: .checkInterval)
        notificationsEnabled = try c.decodeIfPresent(Bool.self,     forKey: .notificationsEnabled) ?? true
        allowSelfSignedCert  = try c.decodeIfPresent(Bool.self,     forKey: .allowSelfSignedCert)  ?? false
        customPingPath       = try c.decodeIfPresent(String.self,   forKey: .customPingPath)
        latencyDegradedMs    = try c.decodeIfPresent(Double.self,   forKey: .latencyDegradedMs)
        customIcon           = try c.decodeIfPresent(String.self,   forKey: .customIcon)
        failoverHost         = try c.decodeIfPresent(String.self,   forKey: .failoverHost)
        homeNetwork          = try c.decodeIfPresent(String.self,   forKey: .homeNetwork)
        definitionRevision   = try c.decodeIfPresent(Date.self,     forKey: .definitionRevision)
        // `try?`: one bad value here must not make the whole service list unreadable.
        failoverPort         = (try? c.decodeIfPresent(Int.self,    forKey: .failoverPort))
            .flatMap { $0 }.flatMap { (1...65535).contains($0) ? $0 : nil }
        failoverScheme       = (try? c.decodeIfPresent(ServiceScheme.self, forKey: .failoverScheme)).flatMap { $0 }
        failoverAllowSelfSignedCert = (try? c.decodeIfPresent(Bool.self, forKey: .failoverAllowSelfSignedCert)).flatMap { $0 }
        homeNetworkOnly      = (try? c.decodeIfPresent(Bool.self,   forKey: .homeNetworkOnly)).flatMap { $0 }
    }

    var url: URL? {
        URL(string: baseURL)
    }

    /// Scheme, host and port for requests.
    var baseURL: String { scheme.address(host: host, port: port) }

    /// URL used for latency measurement. Uses a lightweight path for services
    /// whose root URL is heavier (e.g. Proxmox, Nextcloud serve heavy pages at root).
    /// A user-supplied `customPingPath` overrides the type's default.
    var pingURL: URL? {
        if serviceType.prefersTCPPing { return url } // will be handled as TCP in PingService
        if let custom = customPingPath, !custom.isEmpty {
            let path = custom.hasPrefix("/") ? custom : "/\(custom)"
            return URL(string: baseURL + path)
        }
        if let path = serviceType.pingPath {
            return URL(string: baseURL + path)
        }
        return url
    }

    var displayURL: String {
        "\(scheme.rawValue)://\(host):\(port)"
    }

    /// Label shown in row subtitles. GitHub shows the repo path (owner/repo) when configured;
    /// everything else shows the full URL with port.
    var friendlyDisplayURL: String {
        if serviceType == .github,
           let repo = username?.trimmingCharacters(in: .whitespaces),
           !repo.isEmpty, repo.contains("/") {
            return repo
        }
        return displayURL
    }

    var icon: String { customIcon ?? serviceType.icon }

    /// This service at its second address, or nil when none is set.
    var atSecondAddress: Service? {
        guard let host = failoverHost?.trimmingCharacters(in: .whitespaces), !host.isEmpty else { return nil }
        var copy = self
        copy.host = host
        copy.port = failoverPort ?? port
        copy.scheme = failoverScheme ?? scheme
        copy.allowSelfSignedCert = failoverAllowSelfSignedCert ?? false
        return copy
    }

    var failoverDisplayURL: String? { atSecondAddress?.displayURL }

    /// Hosts for which the user accepts any certificate.
    var trustedHosts: [String] {
        [self, atSecondAddress].compactMap { $0 }
            .filter(\.allowSelfSignedCert)
            .map { $0.host.lowercased() }
    }

    /// Takes over the newer fields from this device's copy when `remote` was last edited by an
    /// app version that does not know them (1.1.2 and older drop them when they save).
    /// This version always writes port and scheme together with a second address, and always
    /// writes `homeNetworkOnly` when a service is edited, so missing means "unknown", not "removed".
    func keepingNewerFields(of local: Service) -> Service {
        var result = self
        if failoverPort == nil, failoverScheme == nil,
           let host = failoverHost, host == local.failoverHost {
            result.failoverPort = local.failoverPort
            result.failoverScheme = local.failoverScheme
            result.failoverAllowSelfSignedCert = local.failoverAllowSelfSignedCert
        }
        if homeNetworkOnly == nil { result.homeNetworkOnly = local.homeNetworkOnly }
        // The type of a service cannot be changed after it was added.
        if serviceType == .generic, typeName == nil, local.typeName != nil {
            result.serviceType = local.serviceType
            result.typeName = local.typeName
        }
        return result
    }

    /// Whether the address alone shows that this service is in a local network. For names see
    /// `NetworkMonitor.isLocal`, which also knows what they resolve to.
    var isLocalNetwork: Bool {
        !serviceType.isCloudService && (homeNetworkOnly == true || HostKind(host: host) == .local)
    }
}
