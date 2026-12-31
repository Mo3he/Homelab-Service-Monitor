import XCTest
@testable import HSMCore

final class ServiceAddressTests: XCTestCase {
    func testHostKinds() {
        for host in ["192.168.1.2", "10.0.0.1", "172.16.0.1", "172.31.255.1", "169.254.1.1", "127.0.0.1", "nas",
                     "NAS.local", "nas.lan", "nas.home.arpa", "nas.local.", "fd00::1", "[fe80::1]", "::1"] {
            XCTAssertEqual(HostKind(host: host), .local, host)
        }
        for host in ["100.64.0.1", "172.32.0.1", "8.8.8.8", "2001:db8::1"] {
            XCTAssertEqual(HostKind(host: host), .otherAddress, host)
        }
        for host in ["jellyfin.example.com", "1.2.3.example", "fd.example"] {
            XCTAssertEqual(HostKind(host: host), .name, host)
        }
    }

    func testNameIsLocalOnlyWhenEveryAddressIsPrivate() {
        XCTAssertTrue(HostKind.allPrivate(["192.168.1.5", "fd00::5"]))
        XCTAssertFalse(HostKind.allPrivate(["192.168.1.5", "2001:db8::5"]))
        XCTAssertFalse(HostKind.allPrivate([]))
    }

    func testOwnCertificateDoesNotWorkForFullNames() {
        for host in ["192.168.1.2", "100.64.0.5", "[fd00::1]", "nas", "nas.local", "NAS.Local.", "nas.tail1.ts.net"] {
            XCTAssertTrue(HostKind.acceptsOwnCertificate(host), host)
        }
        for host in ["nas.example.org", "nas.lan", "nas.home.arpa", "notts.net"] {
            XCTAssertFalse(HostKind.acceptsOwnCertificate(host), host)
        }
    }

    func testLocalReachability() {
        var r = LocalReachability()
        XCTAssertTrue(r.canReachLocal, "on Wi-Fi before the probe")
        r.isOnWiFi = false
        XCTAssertFalse(r.canReachLocal, "mobile data without a probe result")
        r.probe = true
        XCTAssertTrue(r.canReachLocal, "a VPN that iOS does not report, issue #2")
        r.likelyVPN = true
        r.probe = false
        XCTAssertFalse(r.canReachLocal, "a VPN that does not lead home")
        r.userOverride = true
        XCTAssertTrue(r.canReachLocal)
    }

    func testOutageAtHomeIsNotTakenForAnotherNetwork() {
        XCTAssertTrue(LocalReachability.result(answered: false, deviceIP: "192.168.1.9", lastHomeIP: "192.168.1.9"))
        XCTAssertFalse(LocalReachability.result(answered: false, deviceIP: "10.1.1.9", lastHomeIP: "192.168.1.9"))
        XCTAssertFalse(LocalReachability.result(answered: false, deviceIP: nil, lastHomeIP: nil))
        XCTAssertTrue(LocalReachability.result(answered: true, deviceIP: nil, lastHomeIP: nil))
    }

    func testFormBodyEscapesEverySpecialCharacter() {
        let body = FormBody.encode([("username", "a b"), ("password", "x&y+z=%ä")])
        XCTAssertEqual(String(decoding: body, as: UTF8.self), "username=a%20b&password=x%26y%2Bz%3D%25%C3%A4")
    }

    func testQBittorrentLogin() {
        XCTAssertEqual(QBittorrentLogin(statusCode: 200, setCookie: "SID=abc; HttpOnly; path=/", body: "Ok."),
                       .accepted(cookie: "SID=abc"))
        XCTAssertEqual(QBittorrentLogin(statusCode: 204, setCookie: "proxy=1; path=/, QBT_SID_8080=a+/b=; HttpOnly", body: ""),
                       .accepted(cookie: "QBT_SID_8080=a+/b="))
        XCTAssertEqual(QBittorrentLogin(statusCode: 200, setCookie: nil, body: "Ok."), .accepted(cookie: nil))
        XCTAssertEqual(QBittorrentLogin(statusCode: 200, setCookie: nil, body: "Fails."), .refused)
        XCTAssertEqual(QBittorrentLogin(statusCode: 401, setCookie: nil, body: ""), .refused)
        XCTAssertEqual(QBittorrentLogin(statusCode: 403, setCookie: nil, body: "banned"), .refused)
        XCTAssertEqual(QBittorrentLogin(statusCode: 200, setCookie: nil, body: "<html>"), .unexpected(statusCode: 200))
        XCTAssertEqual(QBittorrentLogin(statusCode: 502, setCookie: nil, body: ""), .unexpected(statusCode: 502))
    }

    func testUnifiServer() {
        let classic = UnifiServer(statusAnswer: Data(#"{"meta":{"rc":"ok","up":true},"data":[]}"#.utf8))
        XCTAssertEqual(classic, .classic)
        XCTAssertEqual(classic.loginPath, "/api/login")
        XCTAssertEqual(classic.healthPath, "/api/s/default/stat/health")
        let os = UnifiServer(statusAnswer: Data("<!doctype html><html>".utf8))
        XCTAssertEqual(os, .unifiOS)
        XCTAssertEqual(os.loginPath, "/api/auth/login")
        XCTAssertEqual(os.healthPath, "/proxy/network/api/s/default/stat/health")
        XCTAssertEqual(UnifiServer(statusAnswer: Data(#"{"error":{"code":401}}"#.utf8)), .unifiOS)
    }

    func testUnifiLogin() {
        func read(_ server: UnifiServer, _ code: Int, _ cookie: String? = nil, _ body: String = "") -> UnifiLogin {
            UnifiLogin(server: server, statusCode: code, setCookie: cookie, body: body)
        }
        let old = "TOKEN=; path=/; expires=Thu, 01 Jan 1970 00:00:00 GMT; secure; httponly"
        XCTAssertEqual(read(.unifiOS, 200, old + ", TOKEN=a.b-c_d; path=/; samesite=none; secure; httponly; partitioned"),
                       .accepted(cookie: "TOKEN=a.b-c_d"))
        XCTAssertEqual(read(.classic, 200, "csrf_token=x; Path=/; Secure, unifises=abc; Path=/; Secure; HttpOnly"),
                       .accepted(cookie: "unifises=abc"))
        XCTAssertEqual(read(.unifiOS, 200, old), .unexpected(statusCode: 200))
        XCTAssertEqual(read(.unifiOS, 401), .refused)
        XCTAssertEqual(read(.unifiOS, 403), .refused)
        XCTAssertEqual(read(.classic, 400, nil, #"{"meta":{"rc":"error","msg":"api.err.Invalid"}}"#), .refused)
        XCTAssertEqual(read(.classic, 400, nil, #"{"meta":{"msg":"api.err.Ubic2faTokenRequired"}}"#), .secondStepNeeded)
        XCTAssertEqual(read(.unifiOS, 499), .secondStepNeeded)
        XCTAssertEqual(read(.unifiOS, 429), .tooMany)
        XCTAssertEqual(read(.unifiOS, 400), .unexpected(statusCode: 400))
        XCTAssertEqual(read(.unifiOS, 502), .unexpected(statusCode: 502))
    }

    func testUnifiDevices() {
        // As sent by UniFi OS Server with two access points, and no switch or gateway.
        let small = UnifiDevices(health: [
            ["subsystem": "wlan", "status": "ok", "num_adopted": 2, "num_ap": 2, "num_disconnected": 0, "num_user": 53],
            ["subsystem": "wan", "status": "unknown", "num_adopted": 0, "num_disconnected": 0],
            ["subsystem": "www", "status": "unknown"],
            ["subsystem": "lan", "status": "unknown", "num_adopted": 0, "num_disconnected": 0]
        ])
        XCTAssertEqual(small.accessPoints, .init(online: 2, total: 2))
        XCTAssertNil(small.switches)
        XCTAssertEqual(small.offline, 0)

        let broken = UnifiDevices(health: [
            ["subsystem": "wlan", "num_adopted": 3, "num_disconnected": 1],
            ["subsystem": "lan", "num_adopted": 2, "num_disconnected": 2],
            ["subsystem": "wan", "num_adopted": 1, "num_disconnected": 1]
        ])
        XCTAssertEqual(broken.accessPoints, .init(online: 2, total: 3))
        XCTAssertEqual(broken.switches, .init(online: 0, total: 2))
        XCTAssertEqual(broken.offline, 4)
        XCTAssertEqual(broken.offlineText, "4")

        let uncounted = UnifiDevices(health: [["subsystem": "wlan", "status": "ok", "num_user": 7]])
        XCTAssertNil(uncounted.accessPoints)
        XCTAssertNil(uncounted.offline)
    }

    func testUnifiDeviceList() {
        let now = 1_798_721_481
        func device(_ name: String, _ changes: [String: Any] = [:]) -> UnifiDevice? {
            UnifiDevice(["name": name, "model": "UAPA693", "type": "uap", "adopted": true, "state": 1, "upgradable": false,
                         "satisfaction": 98, "num_sta": 37, "last_seen": now, "adopted_at": now - 9_000_000,
                         "connected_at": now - 800_000, "uptime": 800_060].merging(changes) { $1 })
        }
        // As sent by UniFi OS Server: running for 20 days, connected again 6 hours ago.
        let lost = device("Hall", ["connected_at": now - 23_192, "uptime": 1_766_875])
        XCTAssertEqual(lost?.interruption, .lostContact)
        let restarted = device("Garage", ["connected_at": now - 3_600, "uptime": 3_690, "satisfaction": 61])
        XCTAssertEqual(restarted?.interruption, .restarted)
        XCTAssertNil(device("Quiet")?.interruption)
        XCTAssertNil(device("New", ["connected_at": now - 60, "adopted_at": now - 90, "uptime": 200])?.interruption)
        let offline = device("Attic", ["state": 0, "connected_at": now - 3_600])
        XCTAssertNil(offline?.interruption)
        XCTAssertNil(offline?.experience)
        XCTAssertEqual(device("Updating", ["state": 4])?.isOffline, false)
        XCTAssertNil(device("Empty", ["num_sta": 0])?.experience)
        XCTAssertNil(device("Unrated", ["satisfaction": -1])?.experience)
        XCTAssertEqual(device("")?.name, "UAPA693")
        XCTAssertNil(device("Not set up", ["adopted": false]))

        let some = UnifiDevices(list: [lost, restarted, offline, device("Rack", ["type": "usw", "upgradable": true])].compactMap { $0 })
        XCTAssertEqual(some.accessPoints, .init(online: 2, total: 3))
        XCTAssertEqual(some.switches, .init(online: 1, total: 1))
        XCTAssertEqual(some.offlineText, "1: Attic")
        XCTAssertEqual(some.interruptionText, "2: Hall, Garage")
        XCTAssertEqual(some.worst?.name, "Garage")
        XCTAssertEqual(some.worst?.experience, 61)
        XCTAssertEqual(some.list.filter(\.hasUpdate).map(\.name), ["Rack"])

        XCTAssertEqual(UnifiDevices(list: [restarted].compactMap { $0 }).interruptionText, "1: Garage restarted")
        XCTAssertEqual(UnifiDevices(list: []).offlineText, "0")
        XCTAssertEqual(UnifiDevices.text(["A", "B", "C", "D"]), "4: A, B +2")
    }

    func testUnifiUpdates() {
        func system(network: Any = NSNull(), os: Any = NSNull()) -> [String: Any] {
            ["apps": ["controllers": [["name": "network", "isInstalled": true, "version": "11.1.65", "updateAvailable": network],
                                      ["name": "protect", "isInstalled": false, "updateAvailable": "7.0.1"]]],
             "devices": ["unifiOS": [["name": "Server", "firmware": "6.0.24", "updateAvailable": os]]]]
        }
        // As sent by UniFi OS Server.
        let both = UnifiUpdates.unifiOS(system(network: "11.1.69", os: "6.0.27"))
        XCTAssertEqual(both, ["UniFi Network 11.1.69", "UniFi OS 6.0.27"])
        XCTAssertEqual(UnifiUpdates.text(server: both, devices: []), "2: UniFi Network 11.1.69, UniFi OS 6.0.27")
        XCTAssertEqual(UnifiUpdates.text(server: both, devices: ["Rack"]), "3: UniFi Network 11.1.69, UniFi OS 6.0.27 +1")
        XCTAssertEqual(UnifiUpdates.unifiOS(system()), [])
        XCTAssertEqual(UnifiUpdates.text(server: [], devices: []), "0")

        // Unknown is not 0.
        XCTAssertNil(UnifiUpdates.unifiOS(nil))
        XCTAssertNil(UnifiUpdates.unifiOS(["error": ["code": 403]]))
        var half = system()
        half["devices"] = nil
        XCTAssertNil(UnifiUpdates.unifiOS(half))
        half = system(network: "11.1.69")
        half["devices"] = nil
        XCTAssertEqual(UnifiUpdates.unifiOS(half), ["UniFi Network 11.1.69"])
        XCTAssertEqual(UnifiUpdates.text(server: nil, devices: []), "Unknown")
        XCTAssertEqual(UnifiUpdates.text(server: nil, devices: ["Rack"]), "1: Rack (UniFi unknown)")

        let two = ["apps": ["controllers": [[String: Any]]()],
                   "devices": ["unifiOS": [["name": "Home"], ["name": "Office", "updateAvailable": "6.0.27"]]]]
        XCTAssertEqual(UnifiUpdates.unifiOS(two), ["Office 6.0.27"])

        XCTAssertEqual(UnifiUpdates.classic([["update_available": true]]), ["UniFi Network"])
        XCTAssertEqual(UnifiUpdates.classic([["update_available": false]]), [])
        XCTAssertNil(UnifiUpdates.classic([["version": "10.0.162"]]))
        XCTAssertNil(UnifiUpdates.classic(nil))
    }

    func testUsualPortIsLeftOut() {
        XCTAssertEqual(ServiceScheme.https.address(host: "a.example", port: 443), "https://a.example")
        XCTAssertEqual(ServiceScheme.http.address(host: "a.example", port: 80), "http://a.example")
        XCTAssertEqual(ServiceScheme.https.address(host: "a.example", port: 8443), "https://a.example:8443")
        XCTAssertEqual(ServiceScheme.http.address(host: "192.168.1.2", port: 443), "http://192.168.1.2:443")
        XCTAssertEqual(ServiceScheme.https.address(host: "[fd00::1]", port: 443), "https://[fd00::1]")
        XCTAssertEqual(ServiceScheme.tcp.address(host: "a.example", port: 22), "tcp://a.example:22")
    }

    func testLastPage() {
        let link = "<https://api.github.com/repositories/1/pulls?state=open&per_page=1&page=2>; rel=\"next\", "
            + "<https://api.github.com/repositories/1/pulls?state=open&per_page=1&page=37>; rel=\"last\""
        XCTAssertEqual(PageLinks.lastPage(in: link), 37)
        XCTAssertNil(PageLinks.lastPage(in: nil))
        XCTAssertNil(PageLinks.lastPage(in: "<https://api.github.com/x?per_page=1&page=1>; rel=\"prev\""))
    }

    func testRedirects() {
        func moved(_ a: String, _ b: String, _ code: Int = 200) -> Bool {
            Redirect.happened(from: URL(string: a), to: URL(string: b), statusCode: code)
        }
        XCTAssertTrue(moved("http://a.example:80/login", "https://a.example/login"))
        XCTAssertTrue(moved("https://a.example/login", "https://b.example/login"))
        XCTAssertTrue(moved("https://a.example/login", "https://a.example/login", 307))
        XCTAssertFalse(moved("https://a.example:443/login", "https://A.example/web"))
    }

    func testHTTPSNeverRedirectsToHTTP() {
        func downgrade(_ a: String, _ b: String) -> Bool {
            Redirect.isDowngrade(from: URL(string: a), to: URL(string: b))
        }
        for host in ["nas.example", "nas.tail.ts.net", "nas.netbird.cloud", "100.64.0.5", "192.168.1.2"] {
            XCTAssertTrue(downgrade("https://\(host)/", "http://\(host)/"), host)
            XCTAssertTrue(downgrade("HTTPS://\(host)/", "HTTP://\(host)/"), host)
            XCTAssertFalse(downgrade("http://\(host)/", "https://\(host)/"), host)
            XCTAssertFalse(downgrade("https://\(host)/", "https://\(host)/web"), host)
        }
    }

    /// Plain HTTP stays limited to the local network and the VPN addresses.
    func testInfoPlistAllowsPlainHTTPOnlyForVPNs() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HSM/Info.plist")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
        let ats = try XCTUnwrap((plist as? [String: Any])?["NSAppTransportSecurity"] as? [String: Any])
        XCTAssertEqual(Set(ats.keys), ["NSAllowsLocalNetworking", "NSExceptionDomains"])
        let domains = try XCTUnwrap(ats["NSExceptionDomains"] as? [String: [String: Bool]])
        XCTAssertEqual(Set(domains.keys), ["100.64.0.0/10", "ts.net", "netbird.cloud", "netbird.selfhosted"])
        for (name, rules) in domains {
            XCTAssertEqual(rules["NSExceptionAllowsInsecureHTTPLoads"], true, name)
        }
    }

    func testHostParts() {
        let full = HostParts("HTTPS://nas.example:8443/path")
        XCTAssertEqual([full.host, full.scheme?.rawValue], ["nas.example", "https"])
        XCTAssertEqual(full.port, 8443)
        XCTAssertEqual(HostParts("nas.example").host, "nas.example")
        XCTAssertNil(HostParts("nas.example").port)
        XCTAssertEqual(HostParts("nas:18443").port, 18443)
        XCTAssertEqual(HostParts("nas:18443").host, "nas")
        XCTAssertEqual(HostParts("nas:").host, "nas:", "still typing")
        XCTAssertNil(HostParts("fe80::1").port, "IPv6 address without a port")
        XCTAssertEqual(HostParts("fe80::1").host, "fe80::1")
        XCTAssertEqual(HostParts("[fe80::1]:8080").port, 8080)
        XCTAssertEqual(HostParts("[fe80::1]:8080").host, "[fe80::1]")
    }

    /// Splitting "nas:18443" after every key would stop at port 1.
    func testOnlyPastedTextIsSplitAtOnce() {
        XCTAssertFalse(HostParts.isPaste(from: "nas:", to: "nas:1"))
        XCTAssertFalse(HostParts.isPaste(from: "nas:18", to: "nas:1"))
        XCTAssertTrue(HostParts.isPaste(from: "", to: "https://nas:18443/path"))
    }
}
