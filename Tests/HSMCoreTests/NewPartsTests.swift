import XCTest
@testable import HSMCore

final class NewPartsTests: XCTestCase {
    // MARK: Uptime Kuma

    private let page2 = #"""
    # HELP monitor_status Monitor Status (1 = UP, 0= DOWN, 2= PENDING, 3= MAINTENANCE)
    # TYPE monitor_status gauge
    monitor_status{monitor_id="1",monitor_name="NAS",monitor_type="ping",monitor_url="https://",monitor_hostname="nas.example",monitor_port="null"} 1
    monitor_status{monitor_id="2",monitor_name="Say \"hi\", {ok}",monitor_type="http",monitor_url="http://a.example/?q=1,2",monitor_hostname="null",monitor_port="null"} 0
    monitor_status{monitor_id="3",monitor_name="NAS",monitor_type="port",monitor_url="",monitor_hostname="nas.example",monitor_port="22"} 3
    monitor_status{monitor_id="4",monitor_name="All",monitor_type="group",monitor_url="",monitor_hostname="",monitor_port=""} 0
    monitor_uptime_ratio{monitor_id="1",monitor_name="NAS",monitor_type="ping",window="1d"} 0.99
    monitor_cert_days_remaining{monitor_id="2",monitor_name="Say \"hi\", {ok}",monitor_type="http",monitor_url="http://a.example/?q=1,2",monitor_hostname="null",monitor_port="null"} 12
    process_cpu_user_seconds_total 0.5
    """#

    func testKumaPageIsRead() throws {
        let monitors = try XCTUnwrap(KumaMetrics.monitors(in: page2))
        XCTAssertEqual(monitors.count, 3, "the group is left out, the two with one name are kept apart")
        XCTAssertEqual(Set(monitors.prefix(2).map(\.status)), [.down, .maintenance], "problems first")
        XCTAssertEqual(monitors.first { $0.status == .down }, KumaMonitor(name: #"Say "hi", {ok}"#, status: .down, certificateDays: 12))
        XCTAssertEqual(monitors.last, KumaMonitor(name: "NAS", status: .up))
        let swapped = page2.replacingOccurrences(of: "\"null\"} 1\n", with: "\"null\"} 0\n")
            .replacingOccurrences(of: "\"22\"} 3", with: "\"22\"} 1")
        XCTAssertEqual(KumaMetrics.monitors(in: swapped)?.last, KumaMonitor(name: "NAS (2)", status: .up), "names stay")
    }

    func testKumaVersion1HasNoIds() throws {
        let page = """
        monitor_status{monitor_name="A",monitor_type="http",monitor_url="http://1.example",monitor_hostname="null",monitor_port="null"} 1
        monitor_status{monitor_name="A",monitor_type="http",monitor_url="http://2.example",monitor_hostname="null",monitor_port="null"} 2
        monitor_response_time{monitor_name="A",monitor_type="http",monitor_url="http://1.example",monitor_hostname="null",monitor_port="null"} -1
        """
        XCTAssertEqual(KumaMetrics.monitors(in: page.replacingOccurrences(of: "\n", with: "\r\n"))?.map(\.status), [.pending, .up])
    }

    func testOtherPagesAreNotKuma() {
        XCTAssertNil(KumaMetrics.monitors(in: "<html>Login</html>"))
        XCTAssertEqual(KumaMetrics.monitors(in: "# HELP monitor_status Monitor Status"), [], "Kuma without monitors")
        XCTAssertEqual(KumaMetrics.monitors(in: "monitor_status{monitor_name=\"A\nmonitor_status{ 1\nmonitor_status{monitor_name=\"B\"} NaN"), [])
    }

    // MARK: Older versions

    /// 1.1.2 reads the whole list strictly: one type it does not know, and it reads nothing.
    func testOlderVersionsCanReadANewType() throws {
        var service = Service(name: "Watcher", host: "192.0.2.1", port: 3001)
        service.serviceType = .uptimeKuma
        let data = try JSONEncoder().encode(service)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["serviceType"] as? String, "generic")
        XCTAssertEqual(try JSONDecoder().decode(Service.self, from: data).serviceType, .uptimeKuma)
        XCTAssertEqual(Service(name: "Uptime Kuma", host: "a", port: 1).typeName, "uptime_kuma")
    }

    func testKnownTypesAreStoredAsBefore() throws {
        for type in ServiceType.allCases where type != .uptimeKuma {
            var service = Service(name: "x", host: "192.0.2.1", port: 80)
            service.serviceType = type
            let data = try JSONEncoder().encode(service)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["serviceType"] as? String, type.rawValue)
            XCTAssertNil(json["typeName"])
            XCTAssertEqual(try JSONDecoder().decode(Service.self, from: data).serviceType, type)
        }
    }

    func testTypesFromTheFutureAreKept() throws {
        let data = try JSONEncoder().encode(Service(name: "x", host: "192.0.2.1", port: 80))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["typeName"] = "something_new"
        let service = try JSONDecoder().decode(Service.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(service.serviceType, .generic)
        let again = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(service)) as? [String: Any])
        XCTAssertEqual(again["typeName"] as? String, "something_new")
        json["typeName"] = nil; json["serviceType"] = "something_new"
        XCTAssertEqual(try JSONDecoder().decode(Service.self, from: JSONSerialization.data(withJSONObject: json)).serviceType, .generic)
    }

    func testAnEditInAnOlderVersionKeepsTheType() {
        var local = Service(name: "Watcher", host: "192.0.2.1", port: 3001)
        local.serviceType = .uptimeKuma
        var remote = local
        remote.serviceType = .generic   // 1.1.2 dropped the name
        remote.name = "New name"
        let merged = remote.keepingNewerFields(of: local)
        XCTAssertEqual(merged.serviceType, .uptimeKuma)
        XCTAssertEqual(merged.typeName, "uptime_kuma")
        XCTAssertEqual(merged.name, "New name")
    }

    // MARK: Uptime

    func testUptimeCoversAWholeMonth() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var log = UptimeLog()
        // Every 30 seconds for 40 days, offline during the first 10 of the last 30 days.
        for step in stride(from: 40 * 2880, through: 0, by: -1) {
            let age = Double(step) * 30
            log.add(online: !(age > 20 * 86400 && age <= 30 * 86400), at: now.addingTimeInterval(-age))
        }
        XCTAssertEqual(log.percent(days: 30, now: now)!, 66.7, accuracy: 0.3)
        XCTAssertEqual(log.percent(days: 7, now: now), 100)
        XCTAssertEqual(now.timeIntervalSince(log.first!) / 86400, 31, accuracy: 0.1)
        XCTAssertLessThan(try! JSONEncoder().encode(log).count, 20_000)
        XCTAssertEqual(try! JSONDecoder().decode(UptimeLog.self, from: JSONEncoder().encode(log)), log)
    }

    func testUptimeNeedsTwoChecks() {
        let now = Date()
        var log = UptimeLog()
        XCTAssertNil(log.first)
        log.add(online: true, at: now)
        XCTAssertNil(log.percent(days: 1, now: now))
        log.add(online: false, at: now)
        XCTAssertEqual(log.percent(days: 1, now: now), 50)
        XCTAssertEqual(log.first, now)
    }

    // MARK: Rating

    func testRatingIsAskedOnceAfterAWeekOfUse() {
        var rule = RatingRule()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for day in 0..<6 { for _ in 0..<5 { rule.appOpened(on: start.addingTimeInterval(Double(day) * 86400)) } }
        XCTAssertFalse(rule.mayAsk(version: "1.2", services: 3, allFine: true))
        rule.appOpened(on: start.addingTimeInterval(6 * 86400))
        XCTAssertFalse(rule.mayAsk(version: "1.2", services: 0, allFine: true))
        XCTAssertFalse(rule.mayAsk(version: "1.2", services: 3, allFine: false))
        XCTAssertTrue(rule.mayAsk(version: "1.2", services: 3, allFine: true))
        XCTAssertFalse(rule.mayAsk(version: "1.2", services: 3, allFine: true))
        XCTAssertTrue(rule.mayAsk(version: "1.3", services: 3, allFine: true))
    }

    // MARK: Summaries

    func testSummaryTimesAreFixed() {
        typealias T = MetricSummarySchedule.ScheduleType
        XCTAssertEqual(T.hoursOfDay(every: 6), [2, 8, 14, 20])
        XCTAssertEqual(T.hoursOfDay(every: 24), [8])
        XCTAssertEqual(T.hoursOfDay(every: 5), [4, 8, 13, 18, 23])
        XCTAssertEqual(T.hoursOfDay(every: 1).count, 24)
        XCTAssertEqual(T.hoursOfDay(every: 0).count, 24)
    }
}
