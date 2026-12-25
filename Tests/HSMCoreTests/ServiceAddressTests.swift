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

    func testRedirects() {
        func moved(_ a: String, _ b: String) -> Bool { wasRedirectedElsewhere(from: URL(string: a), to: URL(string: b)) }
        XCTAssertTrue(moved("http://a.example:80/login", "https://a.example/login"))
        XCTAssertTrue(moved("https://a.example/login", "https://b.example/login"))
        XCTAssertFalse(moved("https://a.example:443/login", "https://A.example/web"))
    }

    func testHostParts() {
        let full = HostParts("HTTPS://nas.example:8443/path")
        XCTAssertEqual([full.host, full.scheme?.rawValue], ["nas.example", "https"])
        XCTAssertEqual(full.port, 8443)
        XCTAssertEqual(HostParts("nas.example").host, "nas.example")
        XCTAssertNil(HostParts("nas.example").port)
    }
}
