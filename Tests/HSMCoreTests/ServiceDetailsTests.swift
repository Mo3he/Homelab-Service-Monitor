import XCTest
@testable import HSMCore

/// The values of build 10.
final class ServiceDetailsTests: XCTestCase {
    func testNextCertificate() {
        let now = CertificateExpiry.date("2026-12-31T12:00:00.000Z")!
        let next = NextCertificate([["expires_on": "2027-03-01T12:00:00.000Z", "nice_name": "late"],
                                    ["expires_on": "2027-01-23 13:00:00", "nice_name": "", "domain_names": ["a.example", "b"]],
                                    ["expires_on": "?"]], now: now)
        XCTAssertEqual(next?.text, "23 days: a.example")
        XCTAssertEqual(NextCertificate([["expires_on": "2027-01-01T13:00:00Z", "nice_name": "x"]], now: now)?.text, "1 day: x")
        XCTAssertEqual(NextCertificate([["expires_on": "2026-12-01T12:00:00Z", "nice_name": "x"]], now: now)?.text, "0 days: x (expired)")
        XCTAssertNil(NextCertificate([["expires_on": "?"]], now: now))
        XCTAssertNil(NextCertificate([], now: now))
    }

    func testGlancesNetwork() {
        func interface(_ name: String, _ received: Double, _ sent: Double, total: Int) -> [String: Any] {
            ["interface_name": name, "bytes_recv_rate_per_sec": received, "bytes_sent_rate_per_sec": sent,
             "bytes_recv_gauge": total, "bytes_sent_gauge": 0]
        }
        // As on the real server: the bridge is the way out, and a virtual machine had more traffic.
        let real = GlancesNetwork([interface("lo", 145, 145, total: 163), interface("br0", 3586, 405, total: 1030),
                                   interface("fake0", 0, 0, total: 0), interface("vnet0", 5553, 9800, total: 3574)])
        XCTAssertEqual(real?.received, 3586)
        XCTAssertEqual(real?.sent, 405)
        let version3 = GlancesNetwork([["interface_name": "eth0", "rx": 3000, "tx": 600, "time_since_update": 3.0, "cumulative_cx": 9]])
        XCTAssertEqual(version3?.received, 1000)
        XCTAssertEqual(version3?.sent, 200)
        XCTAssertEqual(GlancesNetwork([interface("lo", 1, 1, total: 9), interface("tailscale0", 7, 8, total: 1)])?.received, 7)
        XCTAssertNil(GlancesNetwork([interface("lo", 1, 1, total: 9)]))
        XCTAssertNil(GlancesNetwork([]))
        XCTAssertNil(GlancesNetwork([["interface_name": "eth0"]]))
    }

    func testGlancesTemperatures() {
        func sensor(_ label: String, _ value: Double, _ warning: Any = 0, _ critical: Any = NSNull(), unit: String = "C") -> [String: Any] {
            ["label": label, "value": value, "warning": warning, "critical": critical, "unit": unit, "type": unit == "C" ? "temperature_core" : "fan_speed"]
        }
        let all = GlancesTemperatures([sensor("Core 0", 48, 85, 105), sensor("Core 10", 46, 85, 105), sensor("Package id 0", 51, 85, 105),
                                       sensor("Ambient", 59), sensor("Sensor 1", 43, 65261, 65261), sensor("fan1", 900, unit: "R")])
        XCTAssertEqual(all.cpu, .init(name: "Package id 0", value: 51, warning: 70, critical: 85))
        XCTAssertEqual(all.other, .init(name: "Ambient", value: 59, warning: 70, critical: 85))
        XCTAssertEqual(GlancesTemperatures([sensor("Composite", 80, 82, 84)]).other, .init(name: "Composite", value: 80, warning: 82, critical: 84))
        XCTAssertNil(GlancesTemperatures([]).cpu)
    }

    func testRulesOfOneCoreMoveToTheProcessor() {
        XCTAssertEqual(GlancesTemperatures.currentRuleKey("1234-AB:Core 10"), "1234-AB:CPU temp")
        XCTAssertEqual(GlancesTemperatures.currentRuleKey("1234-AB:Package id 0"), "1234-AB:CPU temp")
        for key in ["1234-AB:CPU", "1234-AB:Core temperature", "1234-AB:CPU temp", "1234-AB:Switchs"] {
            XCTAssertEqual(GlancesTemperatures.currentRuleKey(key), key)
        }
    }

    func testGlancesWarnings() {
        XCTAssertEqual(glancesWarnings([["type": "MEMSWAP", "end": -1], ["type": "CPU_TOTAL", "end": 1798732510.0], ["type": "Other", "end": -1]]), ["Swap", "Other"])
        XCTAssertEqual(glancesWarnings([[1798732480, -1, "WARNING", "MEM"], [1798732480, 1798732490, "WARNING", "LOAD"]]), ["Memory"])
        XCTAssertEqual(glancesWarnings([]), [])
    }

    func testHomeAssistantNames() {
        func entity(_ id: String, _ state: String, _ name: String?, battery: Bool = false) -> [String: Any] {
            var attributes: [String: Any] = [:]
            if let name { attributes["friendly_name"] = name }
            if battery { attributes["device_class"] = "battery" }
            return ["entity_id": id, "state": state, "attributes": attributes]
        }
        XCTAssertEqual(HomeAssistantNames.updates([entity("update.core", "on", "Home Assistant Core Update"), entity("update.x", "off", "X"),
                                                   entity("update.y", "on", nil), entity("light.z", "on", "Z")]), ["Home Assistant Core", "update.y"])
        let states = [entity("sensor.a", "12", "Door Battery", battery: true), entity("sensor.b", "5.0", "Remote Battery level", battery: true),
                      entity("sensor.c", "80", "Phone Battery", battery: true), entity("sensor.d", "unavailable", "Gone Battery", battery: true),
                      entity("binary_sensor.e", "on", "Smoke Battery", battery: true), entity("binary_sensor.a", "on", "Door Battery", battery: true),
                      entity("sensor.f", "3", "Temperature")]
        XCTAssertEqual(HomeAssistantNames.lowBatteries(states), ["Smoke", "Remote 5%", "Door 12%"])
        XCTAssertEqual(HomeAssistantNames.lowBatteries([entity("sensor.c", "80", "Phone Battery", battery: true)]), [])
        XCTAssertNil(HomeAssistantNames.lowBatteries([entity("light.z", "on", "Z")]))
    }

    func testContainerNames() {
        XCTAssertEqual(containerName(["Names": ["/web"]]), "web")
        XCTAssertEqual(containerName(["Id": "0123456789abcdef"]), "0123456789ab")
    }

    func testUGreenUse() {
        let use = UGreenUse(["code": 200, "data": ["overview": ["cpu": [["used_percent": 7.4]], "mem": [["used_percent": 41]]]]])
        XCTAssertEqual(use.cpu, 7.4)
        XCTAssertEqual(use.memory, 41)
        XCTAssertNil(UGreenUse(["code": 1010, "data": [String: Any]()]).memory)
        XCTAssertNil(UGreenUse(nil).cpu)
        // `get_all`, as the NAS's own page reads it.
        let all = UGreenUse(["code": 200, "data": ["overview": ["cpu": [["used_percent": 7]], "mem": [["used_percent": 41]]],
                                                   "mem": ["structure": ["used": 6, "total": 16, "cache": 5], "series": [["used_percent": 41.2]]]]])
        XCTAssertEqual([all.cpu, all.memory, all.memoryUsed, all.memoryTotal], [7, 41, 6, 16])
        XCTAssertEqual(UGreenUse(["data": ["mem": ["series": [["used_percent": 41.2]]]]]).memory, 41.2)
        XCTAssertEqual(UGreenUse(["data": ["mem": ["structure": ["used": 4, "total": 16]]]]).memory, 25)
        XCTAssertNil(UGreenUse(["data": ["mem": ["structure": ["used": 4, "total": 0]]]]).memory)
    }

    func testAllNames() {
        func long(_ names: [String], _ value: String? = nil) -> String {
            ServiceMetric(label: "Low batteries", value: value ?? UnifiDevices.text(names), icon: "", names: names).longValue
        }
        XCTAssertEqual(long(["A", "B"]), "2: A, B")
        XCTAssertEqual(long(["A", "B +3", "C", "D"]), "4: A, B +3, C, D")
        XCTAssertEqual(long(["A", "B", "C"], "3: A, B +1 (UniFi unknown)"), "3: A, B, C (UniFi unknown)")
        XCTAssertEqual(long(["A", "B", "C", "D", "E", "F", "G"]), "7: A, B +5")
        XCTAssertEqual(long([]), "0")
    }

    func testShownNamesAndRow() {
        XCTAssertEqual(metricTitle("Switchs"), "Switches")
        XCTAssertEqual(metricTitle("Binary_Sensors"), "Binary sensors")
        XCTAssertEqual(metricTitle("RAM"), "RAM")
        let metrics: [ServiceMetric] = [.init(label: "Version", value: "", icon: ""), .init(label: "A", value: "", icon: ""),
                                        .init(label: "B", value: "", icon: "", color: .orange), .init(label: "C", value: "", icon: ""),
                                        .init(label: "D", value: "", icon: "", color: .red, isAlert: true)]
        XCTAssertEqual(ServiceMetric.forRow(metrics, problemsFirst: true).map(\.label), ["D", "B", "A", "C", "Version"])
        XCTAssertEqual(ServiceMetric.forRow(metrics, problemsFirst: false).map(\.label), ["Version", "A", "B", "C", "D"])
    }

    func testResponseTime() {
        XCTAssertEqual(CheckRule.speed(latencyMs: 106, slowAbove: nil), .normal)
        XCTAssertEqual(CheckRule.speed(latencyMs: 600, slowAbove: nil), .slow)
        XCTAssertEqual(CheckRule.speed(latencyMs: 2000, slowAbove: nil), .verySlow)
        XCTAssertEqual(CheckRule.speed(latencyMs: 200, slowAbove: 150), .slow)
        XCTAssertEqual(CheckRule.speed(latencyMs: 2000, slowAbove: 3000), .normal)
    }
}
