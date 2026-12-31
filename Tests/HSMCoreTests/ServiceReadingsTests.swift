import XCTest
@testable import HSMCore

final class ServiceReadingsTests: XCTestCase {
    func testCertificatesThatEndSoon() {
        let now = ISO8601DateFormatter().date(from: "2025-10-01T00:00:00Z")!
        func read(_ dates: String?...) -> CertificateExpiry { CertificateExpiry(dates: dates, now: now) }
        // As sent by Nginx Proxy Manager, now and before.
        XCTAssertEqual(read("2025-10-28T04:17:54.000Z").text, "1 cert")
        XCTAssertEqual(read("2025-10-28 04:17:54").text, "1 cert")
        XCTAssertEqual(read("2025-10-28T04:17:54Z", "2025-09-01T00:00:00.000Z").text, "2 certs", "one has ended")
        XCTAssertEqual(read("2025-12-28T04:17:54.000Z").text, "0 certs")
        XCTAssertEqual(read().text, "0 certs")
        XCTAssertEqual(read("soon", "2025-12-28T04:17:54.000Z").text, "Unknown")
        XCTAssertEqual(read(nil, "2025-10-28T04:17:54.000Z").text, "1 cert")
        XCTAssertEqual(CertificateExpiry.date("2025-10-28 04:17:54"), CertificateExpiry.date("2025-10-28T04:17:54.000Z"))
    }

    func testOpenWrtWAN() {
        func interface(_ name: String, up: Bool, _ address: String? = nil, route: Bool = false) -> [String: Any] {
            ["interface": name, "up": up, "ipv4-address": address.map { [["address": $0, "mask": 24]] } ?? [],
             "route": route ? [["target": "0.0.0.0", "mask": 0, "nexthop": "192.0.2.1"]] : []]
        }
        let lan = interface("lan", up: true, "192.168.1.1"), loopback = interface("loopback", up: true, "127.0.0.1")

        let up = OpenWrtWAN(interfaces: [lan, loopback, interface("wan", up: true, "192.0.2.7"), interface("wan6", up: false)])
        XCTAssertEqual(up?.state, .connected)
        XCTAssertEqual(up?.address, "192.0.2.7")

        let down = OpenWrtWAN(interfaces: [lan, loopback, interface("wan", up: false), interface("wan6", up: false)])
        XCTAssertEqual(down?.state, .disconnected)
        XCTAssertNil(down?.address)

        XCTAssertEqual(OpenWrtWAN(interfaces: [lan, interface("wan", up: false), interface("wan6", up: true)])?.state, .onlyIPv6)
        XCTAssertEqual(OpenWrtWAN(interfaces: [interface("wan", up: false), interface("wan6", up: true), interface("wan6_4", up: true)])?.state,
                       .connected, "IPv4 over IPv6")
        XCTAssertEqual(OpenWrtWAN(interfaces: [interface("wan", up: false), interface("wanb", up: true, "192.0.2.8")])?.address, "192.0.2.8")
        XCTAssertEqual(OpenWrtWAN(interfaces: [lan, interface("fiber", up: true, "192.0.2.9", route: true)])?.address, "192.0.2.9")
        XCTAssertNil(OpenWrtWAN(interfaces: [loopback, interface("lan", up: true, "192.168.1.2", route: true)]), "access point")
    }

    func testTorrentStates() {
        let counts = TorrentCounts(states: ["uploading", "stalledUP", "forcedUP", "downloading", "stalledDL", "metaDL", "forcedDL",
                                            "error", "missingFiles", "stoppedUP", "pausedDL", "queuedDL", "unknown", nil])
        XCTAssertEqual(counts.total, 14)
        XCTAssertEqual(counts.seeding, 3)
        XCTAssertEqual(counts.downloading, 4)
        XCTAssertEqual(counts.errors, 2)
    }

    func testVaultwardenLogin() {
        XCTAssertEqual(VaultwardenLogin(statusCode: 200, setCookie: "VW_ADMIN=a.b-c; HttpOnly; SameSite=Strict; Path=/admin; Max-Age=1200"),
                       .accepted(cookie: "VW_ADMIN=a.b-c"))
        XCTAssertEqual(VaultwardenLogin(statusCode: 401, setCookie: nil), .refused)
        XCTAssertEqual(VaultwardenLogin(statusCode: 429, setCookie: nil), .tooMany)
        XCTAssertEqual(VaultwardenLogin(statusCode: 404, setCookie: nil), .notAvailable)
        XCTAssertEqual(VaultwardenLogin(statusCode: 200, setCookie: "VW_ADMIN=; Path=/admin; Max-Age=0"), .notAvailable)
    }

    func testProxmoxCluster() {
        let cluster = ProxmoxCluster(resources: [
            ["type": "node", "node": "pve2", "status": "online", "cpu": 0.91, "mem": 20, "maxmem": 100],
            ["type": "node", "node": "pve1", "status": "online", "cpu": 0, "mem": 70, "maxmem": 100],
            ["type": "node", "node": "pve3", "status": "offline"],
            ["type": "qemu", "vmid": 100, "status": "running", "template": 0],
            ["type": "qemu", "vmid": 101, "status": "stopped", "template": 0],
            ["type": "qemu", "vmid": 900, "status": "stopped", "template": 1],
            ["type": "lxc", "vmid": 200, "status": "running"],
            ["type": "storage", "storage": "local", "node": "pve1", "status": "available", "disk": 30, "maxdisk": 100],
            ["type": "storage", "storage": "tank", "node": "pve2", "status": "available", "disk": 93, "maxdisk": 100],
            ["type": "storage", "storage": "gone", "node": "pve3", "status": "unknown", "disk": 0, "maxdisk": 0],
            ["type": "sdn", "sdn": "localnetwork", "status": "ok"]
        ])
        XCTAssertEqual(cluster.onlineNodes, ["pve1", "pve2"])
        XCTAssertEqual(cluster.offlineNodes, ["pve3"])
        XCTAssertEqual(cluster.guests, 3)
        XCTAssertEqual(cluster.runningGuests, 2)
        XCTAssertEqual(cluster.cpu, .init(percent: 91, name: "pve2"))
        XCTAssertEqual(cluster.memory, .init(percent: 70, name: "pve1"))
        XCTAssertEqual(cluster.storage, .init(percent: 93, name: "tank"))
        XCTAssertNil(ProxmoxCluster(resources: []).cpu)

        XCTAssertEqual(ProxmoxCluster.failedBackups([
            ["type": "vzdump", "status": "OK"], ["type": "vzdump", "status": "WARNINGS: 1"], ["type": "vzdump"],
            ["type": "vzdump", "status": "job errors"], ["type": "vzstart", "status": "failed"]
        ]), 1)
    }

    func testArrHealthLeavesOutNewVersions() {
        func item(_ type: String, _ source: String, _ message: String) -> [String: Any] { ["type": type, "source": source, "message": message] }
        let update = item("warning", "UpdateCheck", "New update is available")
        XCTAssertEqual(ArrHealth([update, item("notice", "X", "x")]).text, "0")
        let both = ArrHealth([update, item("warning", "IndexerStatusCheck", "Indexer down"), item("error", "RootFolderCheck", "Folder missing")])
        XCTAssertEqual(both.text, "2: Folder missing +1")
        XCTAssertTrue(both.hasError)
        XCTAssertFalse(ArrHealth([item("warning", "IndexerStatusCheck", "Indexer down")]).hasError)
    }

    func testMoviesAndFreeSpace() {
        XCTAssertEqual(missingMovies([
            ["monitored": true, "hasFile": false, "isAvailable": true], ["monitored": true, "hasFile": false, "isAvailable": false],
            ["monitored": true, "hasFile": false], ["monitored": false, "hasFile": false, "isAvailable": true],
            ["monitored": true, "hasFile": true, "isAvailable": true]
        ]), 2)
        let space = ArrFreeSpace(rootFolders: [["path": "/a", "freeSpace": 900], ["path": "/b", "freeSpace": 5], ["path": "/gone", "accessible": false]])
        XCTAssertEqual(space?.bytes, 5)
        XCTAssertEqual(space?.path, "/b")
        XCTAssertNil(ArrFreeSpace(rootFolders: [["path": "/a", "freeSpace": 900]])?.path)
        XCTAssertNil(ArrFreeSpace(rootFolders: []))
    }

    func testAdGuardProtection() {
        XCTAssertEqual(AdGuardProtection(["protection_enabled": true, "running": true, "protection_disabled_duration": 0]), .on)
        XCTAssertEqual(AdGuardProtection(["protection_enabled": false, "running": true, "protection_disabled_duration": 0]), .off)
        XCTAssertEqual(AdGuardProtection(["protection_enabled": false, "running": true, "protection_disabled_duration": 90_000]), .paused(minutes: 2))
        XCTAssertEqual(AdGuardProtection(["protection_enabled": true, "running": false]), .notRunning)
        XCTAssertNil(AdGuardProtection([:]))
    }

    func testPortainerEnvironments() {
        XCTAssertTrue(isPortainerEnvironmentDown(["Type": 1, "Status": 2]))
        XCTAssertFalse(isPortainerEnvironmentDown(["Type": 2, "Status": 1, "Heartbeat": false]))
        XCTAssertTrue(isPortainerEnvironmentDown(["Type": 4, "Status": 1, "Heartbeat": false]))
        XCTAssertFalse(isPortainerEnvironmentDown(["Type": 7, "Status": 2, "Heartbeat": true]))
    }

    func testGlancesDisks() {
        func disk(_ path: String, _ percent: Double, _ device: String, _ type: String = "ext4") -> [String: Any] {
            ["mnt_point": path, "percent": percent, "device_name": device, "fs_type": type, "used": 5, "size": 10]
        }
        let root = disk("/", 40, "/dev/sda1")
        let disks = GlancesDisk.list([disk("/data", 96.5, "/dev/sdb1"), root, disk("/etc/hosts", 40, "/dev/sda1"),
                                      disk("/snap/core", 100, "/dev/loop1", "squashfs"), disk("/backup", 10, "/dev/sdc1")])
        XCTAssertEqual(disks.map(\.label), ["Disk", "Disk /backup", "Disk /data"])
        XCTAssertEqual(disks.map(\.path), ["/", "/backup", "/data"])
        XCTAssertEqual(disks.map(\.percent), [40, 10, 96.5])
        let container = GlancesDisk.list([disk("/etc/hostname", 11, "/dev/a"), disk("/etc/hosts", 11, "/dev/a"), disk("/data", 20, "/dev/b")])
        XCTAssertEqual(container.map(\.path), ["/etc/hosts", "/data"], "without / the first that Glances names stays the main one")
        XCTAssertEqual(container.map(\.label), ["Disk", "Disk /data"])
        XCTAssertEqual(GlancesDisk.list([]), [])
    }

    func testOpenWrtAnswers() {
        XCTAssertEqual(openWrtUsedMemory(["total": 100, "free": 10, "buffered": 5, "cached": 40, "available": 60]), 40)
        XCTAssertEqual(openWrtUsedMemory(["total": 100, "free": 10, "buffered": 5, "cached": 40]), 45)
        XCTAssertNil(openWrtUsedMemory(["total": 0, "free": 0]))

        func kind(_ text: String) -> String {
            switch UbusAnswer(Data(text.utf8)) {
            case .data: "data"
            case .denied: "denied"
            case .unexpected: "unexpected"
            }
        }
        XCTAssertEqual(kind(#"{"jsonrpc":"2.0","id":1,"result":[0,{"uptime":1}]}"#), "data")
        XCTAssertEqual(kind(#"{"jsonrpc":"2.0","id":1,"error":{"code":-32002,"message":"Access denied"}}"#), "denied")
        XCTAssertEqual(kind(#"{"jsonrpc":"2.0","id":1,"result":[6]}"#), "denied")
        XCTAssertEqual(kind(#"{"jsonrpc":"2.0","id":1,"result":[4]}"#), "unexpected")
        XCTAssertEqual(kind("<html>"), "unexpected")
    }

    func testRunsOfPullRequestsDoNotCount() {
        let runs = countedRuns([
            ["name": "Test", "event": "pull_request", "conclusion": "failure"], ["name": "Test", "event": "push", "conclusion": "success"],
            ["name": "Test", "event": "push", "conclusion": "failure"], ["name": "Deploy", "event": "schedule", "conclusion": "success"]
        ])
        XCTAssertEqual(runs.map { $0["name"] as? String }, ["Test", "Deploy"])
        XCTAssertEqual(runs.first?["conclusion"] as? String, "success")
    }

    func testPiholeLogin() {
        func read(_ code: Int, _ body: String) -> PiholeLogin { PiholeLogin(statusCode: code, body: Data(body.utf8)) }
        // As in the documentation of Pi-hole 6.
        XCTAssertEqual(read(200, #"{"session":{"valid":true,"totp":false,"sid":"vFA+EP4MQ5JJvJg+3Q2Jnw=","csrf":"x","validity":300,"message":null},"took":0.1}"#),
                       .accepted(sid: "vFA+EP4MQ5JJvJg+3Q2Jnw="))
        XCTAssertEqual(read(200, #"{"session":{"valid":true,"totp":false,"sid":null,"validity":-1,"message":null}}"#), .accepted(sid: nil))
        XCTAssertEqual(read(401, #"{"session":{"valid":false,"totp":false,"sid":null,"validity":-1,"message":null}}"#), .refused)
        XCTAssertEqual(read(400, #"{"error":{"key":"bad_request","message":"No 2FA token found in JSON payload","hint":null}}"#), .secondStepNeeded)
        XCTAssertEqual(read(429, #"{"error":{"key":"api_seats_exceeded","message":"API seats exceeded","hint":null}}"#), .tooMany)
        XCTAssertEqual(read(404, "<html>"), .otherVersion)
        XCTAssertEqual(read(200, "<html>"), .otherVersion)
    }

    func testPiholeSummaries() {
        let new = PiholeSummary(version6: ["queries": ["total": 7497, "blocked": 3465, "percent_blocked": 34.5],
                                           "clients": ["active": 10, "total": 22],
                                           "gravity": ["domains_being_blocked": 104756, "last_update": 1725194639]],
                                blocking: ["blocking": "enabled", "timer": NSNull()])
        XCTAssertEqual(new?.blocked, 3465)
        XCTAssertEqual(new?.percent, 34.5)
        XCTAssertEqual(new?.queries, 7497)
        XCTAssertEqual(new?.clients, 10)
        XCTAssertEqual(new?.domains, 104756)
        XCTAssertEqual(new?.gravityUpdated, Date(timeIntervalSince1970: 1725194639))
        XCTAssertEqual(new?.blocking, .on)
        func blocking(_ status: [String: Any]?) -> PiholeSummary.Blocking? {
            PiholeSummary(version6: ["queries": [String: Any](), "gravity": ["last_update": 0]], blocking: status)?.blocking
        }
        XCTAssertEqual(blocking(["blocking": "disabled", "timer": NSNull()]), .off)
        XCTAssertEqual(blocking(["blocking": "disabled", "timer": 61.5]), .paused(minutes: 2))
        XCTAssertNil(blocking(nil))
        XCTAssertNil(PiholeSummary(version6: ["error": [String: Any]()], blocking: nil))

        let old = PiholeSummary(version5: ["dns_queries_today": 100, "ads_blocked_today": 5, "ads_percentage_today": 5, "status": "disabled",
                                           "unique_clients": 3, "gravity_last_updated": ["absolute": 1725194639]])
        XCTAssertEqual(old?.percent, 5)
        XCTAssertEqual(old?.blocking, .off)
        XCTAssertEqual(old?.gravityUpdated, new?.gravityUpdated)
        XCTAssertNil(PiholeSummary(version5: [Any]()), "no token")
    }

    func testTrueNAS() {
        let pools = TrueNASPools([["name": "tank", "healthy": true, "size": 1000, "allocated": 910],
                                  ["name": "fast", "healthy": false, "size": 1000, "allocated": 100],
                                  ["name": "gone", "healthy": false, "size": NSNull(), "allocated": NSNull()]])
        XCTAssertEqual(pools.healthy, 1)
        XCTAssertEqual(pools.total, 3)
        XCTAssertEqual(pools.fullest?.percent, 91)
        XCTAssertEqual(pools.fullest?.name, "tank")

        let alerts = TrueNASAlerts([["level": "CRITICAL", "dismissed": true], ["level": "ALERT", "dismissed": false], ["level": "ERROR"],
                                    ["level": "WARNING", "dismissed": false], ["level": "INFO", "dismissed": false]])
        XCTAssertEqual(alerts.critical, 1)
        XCTAssertEqual(alerts.errors, 1)
        XCTAssertEqual(alerts.warnings, 1)

        XCTAssertEqual(trueNASUpdate(["code": "NORMAL", "status": ["new_version": ["version": "26.0.1"]]]), "26.0.1")
        XCTAssertNil(trueNASUpdate(["code": "NORMAL", "status": ["new_version": NSNull()]]))
        XCTAssertNil(trueNASUpdate(["code": "ERROR", "status": NSNull()]))
        XCTAssertEqual(trueNASUpdate(["status": "AVAILABLE", "version": "25.04.2"]), "25.04.2")
        XCTAssertNil(trueNASUpdate(["status": "UNAVAILABLE"]))
        let v25 = ["v25.04.0", "v25.10.0"], v26 = ["v25.10.0", "v26.0.0"]
        XCTAssertEqual(TrueNASAPI(versions: nil, isHTTPS: true), .rest)
        XCTAssertEqual(TrueNASAPI(versions: v25, isHTTPS: true), .webSocket)
        XCTAssertEqual(TrueNASAPI(versions: v25, isHTTPS: false), .rest)
        XCTAssertEqual(TrueNASAPI(versions: v26, isHTTPS: true), .webSocket)
        XCTAssertEqual(TrueNASAPI(versions: v26, isHTTPS: false), .needsHTTPS)
        XCTAssertEqual(TrueNASAPI(versions: ["message": "x"], isHTTPS: false), .rest)
        // A key must not go over HTTP by default.
        XCTAssertEqual(ServiceType.truenas.defaultScheme, .https)
        XCTAssertEqual(ServiceType.truenas.defaultPort, 443)
    }

    func testJSONRPCReplies() {
        func kind(_ text: String) -> String {
            switch JSONRPCReply(Data(text.utf8), id: 2) {
            case .result(let result): "result \(result)"
            case .failed(let code): "failed \(code)"
            case .other: "other"
            }
        }
        XCTAssertEqual(kind(#"{"jsonrpc":"2.0","id":2,"result":"x"}"#), "result x")
        XCTAssertEqual(kind(#"{"jsonrpc":"2.0","id":2,"error":{"code":-32601,"message":"Method not found"}}"#), "failed -32601")
        XCTAssertEqual(kind(#"{"jsonrpc":"2.0","id":1,"result":"x"}"#), "other")
        XCTAssertEqual(kind(#"{"jsonrpc":"2.0","method":"collection_update","params":{}}"#), "other")
    }
}
