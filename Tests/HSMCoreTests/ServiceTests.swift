import XCTest
@testable import HSMCore

final class ServiceTests: XCTestCase {
    /// The JSON that 1.1.2 stores and syncs. Keys must not change.
    private func oldJSON(extra: String = "") -> Data {
        Data("""
        {"id":"6F1D3C5E-0000-4000-8000-000000000001","name":"Jellyfin","host":"192.168.1.10","port":8096,
         "scheme":"http","serviceType":"jellyfin","status":"online","notificationsEnabled":true,
         "allowSelfSignedCert":false\(extra)}
        """.utf8)
    }
    private func decode(_ data: Data) throws -> Service { try JSONDecoder().decode(Service.self, from: data) }

    func testOldServiceWithoutSecondAddress() throws {
        let service = try decode(oldJSON())
        XCTAssertNil(service.atSecondAddress)
        XCTAssertNil(service.homeNetworkOnly)
    }

    func testOldFailoverHostKeepsPortAndScheme() throws {
        let second = try XCTUnwrap(decode(oldJSON(extra: #","failoverHost":" vpn.example ""#)).atSecondAddress)
        XCTAssertEqual(second.displayURL, "http://vpn.example:8096")
        XCTAssertFalse(second.allowSelfSignedCert)
    }

    func testSecondAddressSurvivesEncoding() throws {
        var service = try decode(oldJSON())
        service.failoverHost = "jellyfin.example"
        service.failoverPort = 443
        service.failoverScheme = .https
        let copy = try decode(JSONEncoder().encode(service))
        XCTAssertEqual(copy, service)
        XCTAssertEqual(copy.atSecondAddress?.url?.absoluteString, "https://jellyfin.example")
        XCTAssertEqual(copy.displayURL, "http://192.168.1.10:8096")
        XCTAssertEqual(copy.failoverDisplayURL, "https://jellyfin.example")
    }

    func testBadNewValuesDoNotBreakTheService() throws {
        let service = try decode(oldJSON(extra:
            #","failoverHost":"b.example","failoverPort":99999,"failoverScheme":"gopher","homeNetworkOnly":"x""#))
        XCTAssertEqual(service.atSecondAddress?.displayURL, "http://b.example:8096")
        XCTAssertNil(service.homeNetworkOnly)
    }

    func testEditOnOldAppVersionKeepsNewFields() throws {
        var local = try decode(oldJSON(extra: #","failoverHost":"b.example""#))
        local.failoverPort = 443
        local.failoverScheme = .https
        local.homeNetworkOnly = true
        var remote = try decode(oldJSON(extra: #","failoverHost":"b.example""#))
        remote.name = "Renamed"
        let merged = remote.keepingNewerFields(of: local)
        XCTAssertEqual(merged.name, "Renamed")
        XCTAssertEqual(merged.atSecondAddress?.displayURL, "https://b.example")
        XCTAssertEqual(merged.atSecondAddress?.port, 443)
        XCTAssertEqual(merged.homeNetworkOnly, true)
    }

    func testChangedOrRemovedSecondAddressIsNotMixedWithTheOldOne() throws {
        var local = try decode(oldJSON(extra: #","failoverHost":"b.example""#))
        local.failoverPort = 443
        let other = try decode(oldJSON(extra: #","failoverHost":"c.example""#))
        XCTAssertNil(other.keepingNewerFields(of: local).failoverPort)
        XCTAssertNil(try decode(oldJSON()).keepingNewerFields(of: local).atSecondAddress)
    }

    func testCertificateTrustIsSeparateForEachAddress() throws {
        var service = try decode(oldJSON(extra: #","failoverHost":"B.example""#))
        service.allowSelfSignedCert = true
        XCTAssertEqual(service.trustedHosts, ["192.168.1.10"])
        service.allowSelfSignedCert = false
        service.failoverAllowSelfSignedCert = true
        XCTAssertEqual(service.trustedHosts, ["b.example"])
    }

    func testHomeNetworkOnlyMakesANameLocal() throws {
        var service = Service(name: "Jellyfin", host: "jellyfin.example.com", port: 443, scheme: .https)
        XCTAssertFalse(service.isLocalNetwork)
        service.homeNetworkOnly = true
        XCTAssertTrue(service.isLocalNetwork)
    }
}
