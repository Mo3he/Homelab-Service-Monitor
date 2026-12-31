import XCTest
@testable import HSMCore

final class MetricColorRuleTests: XCTestCase {
    func testReadings() {
        func read(_ text: String) -> String? { MetricReading(text).map { "\(($0.number * 10).rounded() / 10)|\($0.unit)" } }
        XCTAssertEqual(read("42% of 32 GB"), "42.0|%")
        XCTAssertEqual(read("10.4 GB / 15.1 GB"), "68.9|%")
        XCTAssertEqual(read("512 MB / 2.0 GB"), "25.0|%")
        XCTAssertEqual(read("400.0 GB free, 60% used"), "400.0|GB")
        XCTAssertEqual(read("↓3 KB/s  ↑1 KB/s"), "3.0|KB/s")
        XCTAssertEqual(read("12 on / 60 total"), "12.0|")
        XCTAssertEqual(read("2: Core, Zigbee"), "2.0|")
        XCTAssertEqual(read("1,485"), "1485.0|")
        XCTAssertEqual(read("59°C Ambient"), "59.0|°C")
        XCTAssertEqual(read("23 days: a.example"), "23.0|days")
        XCTAssertNil(read("Up to date"))
        XCTAssertNil(read(""))
    }

    func testIssuesFromOne() {
        let rule = MetricColorRule(yellow: 1, red: 5)
        XCTAssertEqual(rule.result(for: "0"), .normal)
        XCTAssertEqual(rule.result(for: "1"), .reached(.yellow))
        XCTAssertEqual(rule.result(for: "4"), .reached(.yellow))
        XCTAssertEqual(rule.result(for: "5"), .reached(.red))
        XCTAssertEqual(rule.result(for: "1.2k"), .reached(.red))
        XCTAssertEqual(rule.result(for: "Unknown"), .unknown)
        XCTAssertEqual(MetricColorRule(red: 1).result(for: "1"), .reached(.red))
    }

    func testUnits() {
        let free = MetricColorRule(higherIsWorse: false, orange: 50, red: 10, unit: "GB")
        XCTAssertEqual(free.result(for: "4.8 TB free"), .normal)
        XCTAssertEqual(free.result(for: "50.0 GB free"), .reached(.orange))
        XCTAssertEqual(free.result(for: "900 MB free"), .reached(.red))
        XCTAssertEqual(free.result(for: "0 KB"), .reached(.red))
        XCTAssertEqual(free.result(for: "80%"), .unknown)
        XCTAssertEqual(MetricColorRule(orange: 75, unit: "%").result(for: "12.0 GB / 15.1 GB"), .reached(.orange))
    }

    func testColorAndFlag() {
        let issues = ServiceMetric(label: "Open issues", value: "1", icon: "", color: .primary)
        let yellow = issues.applying(MetricColorRule(yellow: 1))
        XCTAssertEqual(yellow.color, .yellow)
        XCTAssertTrue(yellow.isAlert)
        XCTAssertNil(yellow.alertTextColor)
        XCTAssertEqual(issues.applying(MetricColorRule(red: 1)).color, .red)
        XCTAssertEqual(issues.applying(nil).color, .primary)
        // A rule can also switch off a warning of the app.
        let updates = ServiceMetric(label: "Updates", value: "2: a, b", icon: "", color: .orange, isAlert: true)
        XCTAssertFalse(updates.applying(MetricColorRule(orange: 5)).isAlert)
        let unknown = ServiceMetric(label: "Updates", value: "Unknown", icon: "", color: .orange, isAlert: true)
        XCTAssertEqual(unknown.applying(MetricColorRule(red: 5)).color, .orange)
    }

    func testNoColorAtAll() throws {
        let updates = ServiceMetric(label: "Updates", value: "2: a, b", icon: "", color: .orange, isAlert: true, names: ["a", "b"])
        let plain = updates.applying(.off)
        XCTAssertEqual(plain.color, .secondary)
        XCTAssertFalse(plain.isProblem)
        XCTAssertEqual(plain.names, ["a", "b"])
        XCTAssertFalse(ServiceMetric(label: "State", value: "Unknown", icon: "", color: .red, isAlert: true).applying(.off).isProblem, "needs no number")
        // It is stored, although it has no limits, and a rule of build 11 can still be read.
        let defaults = UserDefaults(suiteName: "hsm.test.off")!
        defaults.removePersistentDomain(forName: "hsm.test.off")
        let id = UUID()
        MetricColorRules.set(.off, id, "Updates", defaults)
        XCTAssertEqual(MetricColorRules.rule(id, "Updates", defaults), .off)
        let old = try JSONDecoder().decode(MetricColorRule.self, from: Data(#"{"higherIsWorse":true,"yellow":1,"unit":""}"#.utf8))
        XCTAssertEqual(old.result(for: "1"), .reached(.yellow))
        // Shown as "41%, 6.6 of 16 GB": limits are in percent.
        XCTAssertEqual(MetricReading("41%, 6.6 of 16 GB")?.unit, "%")
    }

    func testStoredPerServiceAndLabel() {
        let defaults = UserDefaults(suiteName: "hsm.test.colors")!
        defaults.removePersistentDomain(forName: "hsm.test.colors")
        let a = UUID(), b = UUID(), rule = MetricColorRule(yellow: 1)
        MetricColorRules.set(rule, a, "Open issues", defaults)
        MetricColorRules.set(rule, b, "CPU", defaults)
        XCTAssertEqual(MetricColorRules.rule(a, "Open issues", defaults), rule)
        XCTAssertNil(MetricColorRules.rule(b, "Open issues", defaults))
        MetricColorRules.set(MetricColorRule(), a, "Open issues", defaults)
        MetricColorRules.removeAll(for: b, defaults)
        XCTAssertTrue(MetricColorRules.load(defaults).isEmpty)
    }
}
