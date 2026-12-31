import XCTest
@testable import HSMCore

final class CheckRulesTests: XCTestCase {
    private let id = UUID()

    func testServersWithoutHeadAreAskedAgainWithGet() {
        XCTAssertTrue(CheckRule.needsGet(afterHead: 405))
        XCTAssertTrue(CheckRule.needsGet(afterHead: 501))
        for code in [200, 302, 401, 404, 500, 503, nil] { XCTAssertFalse(CheckRule.needsGet(afterHead: code)) }
    }

    func testOutageAndRecoveryAreEachReportedOnce() {
        var tracker = StatusChangeTracker()
        let results: [ServiceStatus] = [.online, .offline, .offline, .offline, .online, .online]
        let changes = results.compactMap { tracker.measured($0, for: id, known: .online) }
        XCTAssertEqual(changes, [StatusChange(from: .online, to: .offline), StatusChange(from: .offline, to: .online)])
        XCTAssertEqual(changes.map(\.message), [.offline, .recovery])
    }

    /// The list and a single check can run at the same time and both know the old status.
    func testOverlappingChecksReportOneChange() {
        var tracker = StatusChangeTracker()
        XCTAssertNotNil(tracker.measured(.offline, for: id, known: .online))
        XCTAssertNil(tracker.measured(.offline, for: id, known: .online))
    }

    func testCloudServiceReportsOneChange() {
        var tracker = StatusChangeTracker()
        let changes = [ServiceStatus.degraded, .degraded, .online].compactMap { tracker.measured($0, for: id, known: .online) }
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(changes.map(\.message), [nil, nil])
    }

    func testStatesThatWereNotMeasuredAreNoChange() {
        XCTAssertNil(StatusChange(from: .unknown, to: .offline), "a new service that does not answer")
        XCTAssertNil(StatusChange(from: .checking, to: .online))
        XCTAssertNil(StatusChange(from: .online, to: .unknown))
        XCTAssertNil(StatusChange(from: .online, to: .online))
    }

    func testTopCardDoesNotSayOnlineTooEarly() {
        XCTAssertEqual(HealthSummary([.online, .online], isChecking: true).overall, .checking)
        XCTAssertEqual(HealthSummary([.online, .unknown], isChecking: false).overall, .unknown)
        XCTAssertEqual(HealthSummary([.online, .online], isChecking: false).overall, .online)
        XCTAssertEqual(HealthSummary([.online, .degraded, .offline], isChecking: false).overall, .offline)
        XCTAssertEqual(HealthSummary([.online, .degraded], isChecking: false).overall, .degraded)
        XCTAssertEqual(HealthSummary([], isChecking: true).overall, .unknown)
        XCTAssertEqual(HealthSummary([.online, .online, .offline], isChecking: false).count(.online), 2)
    }

    func testPausedIsNeitherOnlineNorAnOutage() {
        let away = HealthSummary([.online, .online, .paused, .paused], isChecking: false)
        XCTAssertEqual(away.overall, .online)
        XCTAssertEqual(away.count(.online), 2)
        XCTAssertEqual(away.shown, [.online, .paused])
        XCTAssertEqual(HealthSummary([.paused, .paused], isChecking: true).overall, .paused)
        XCTAssertNil(StatusChange(from: .online, to: .paused))
        XCTAssertNil(StatusChange(from: .paused, to: .offline))
    }

    /// 1.1.2 cannot read a list that contains a status it does not know.
    func testPausedIsNeverWritten() throws {
        var service = Service(name: "NAS", host: "nas", port: 80)
        service.status = .paused
        let json = String(decoding: try JSONEncoder().encode(service), as: UTF8.self)
        XCTAssertTrue(json.contains(#""status":"unknown""#), json)
        service.status = .offline
        XCTAssertEqual(try JSONDecoder().decode(Service.self, from: JSONEncoder().encode(service)).status, .offline)
    }

    func testDegradedAfterAnOutageIsARecovery() {
        XCTAssertEqual(StatusChange(from: .offline, to: .degraded)?.message, .recovery)
        XCTAssertEqual(StatusChange(from: .degraded, to: .offline)?.message, .offline)
        XCTAssertNil(StatusChange(from: .online, to: .degraded)?.message)
    }

    func testRefusedLoginIsNotSentAgainForAWhile() {
        var service = Service(name: "NAS", host: "nas", port: 80, username: "me", password: "wrong")
        let other = Service(name: "Other", host: "nas", port: 81, username: "me", password: "wrong")
        let start = Date()
        var pause = LoginPause<String>()
        XCTAssertNil(pause.reason(for: service, now: start))
        pause.note("refused", for: service, now: start)
        XCTAssertEqual(pause.reason(for: service, now: start.addingTimeInterval(14 * 60)), "refused")
        XCTAssertNil(pause.reason(for: service, now: start.addingTimeInterval(16 * 60)))
        XCTAssertNil(pause.reason(for: other, now: start), "only the refused service waits")
        service.host = "second-address"
        XCTAssertNotNil(pause.reason(for: service, now: start), "the same login at its second address")
        service.password = "right"
        XCTAssertNil(pause.reason(for: service, now: start), "a changed login is tried at once")
        service.password = "wrong"
        pause.forget(service.id)
        XCTAssertNil(pause.reason(for: service, now: start))
    }

    func testTopCardCountsInsteadOfCallingEverythingOffline() {
        func card(_ s: [ServiceStatus]) -> HealthSummary { HealthSummary(s, isChecking: false) }
        XCTAssertEqual(card([.online, .online, .offline]).title, "1 of 3 offline")
        XCTAssertEqual(card([.online, .online, .offline]).tone, .degraded)
        XCTAssertEqual(card([.offline, .offline]).title, "All 2 offline")
        XCTAssertEqual(card([.offline, .offline]).tone, .offline)
        XCTAssertEqual(card([.offline, .paused]).tone, .offline)
        XCTAssertEqual(card([.offline]).title, "Offline")
        XCTAssertEqual(card([.online, .degraded]).title, "1 of 2 degraded")
        XCTAssertEqual(card([.online, .online]).title, "Online")
        XCTAssertEqual(card([.online, .online]).sentence, "2 of 2 services online.")
        XCTAssertEqual(card([.online, .offline, .paused]).sentence, "1 of 3 services online, 1 offline, 1 paused.")
    }

    func testWarnsWhenPlainHTTPIsBlocked() {
        for host in ["nas.example.com", "server.lan", "a.localhost"] { XCTAssertTrue(HostKind.blocksPlainHTTP(host), host) }
        for host in ["", "nas", "nas.local", "192.168.1", "192.168.1.5", "100.64.1.2", "[fd00::1]", "pc.tail1.ts.net"] {
            XCTAssertFalse(HostKind.blocksPlainHTTP(host), host)
        }
    }

    func testAnswersAreJudged() {
        func status(_ code: Int?, _ ms: Double = 10, slow: Double? = nil) -> ServiceStatus {
            CheckRule.status(httpStatusCode: code, latencyMs: ms, slowAbove: slow)
        }
        for code in [200, 204, 302, 401, 403] { XCTAssertEqual(status(code), .online, "\(code)") }
        for code in [404, 500, 503] { XCTAssertEqual(status(code), .degraded, "\(code)") }
        XCTAssertEqual(status(nil), .online, "TCP has no code")
        XCTAssertEqual(status(200, 300, slow: 200), .degraded)
        XCTAssertEqual(status(200, 100, slow: 200), .online)
    }

    func testFailuresOnlyCountWhenTheyAreAboutTheService() {
        func failure(_ earlier: Int, allowed: Int = 3, interrupted: Bool = false, counts: Bool = true) -> CheckRule.Failure {
            CheckRule.failure(isInterruption: interrupted, counts: counts, earlier: earlier, allowed: allowed)
        }
        XCTAssertEqual(failure(0), .notYet(1))
        XCTAssertEqual(failure(1), .notYet(2))
        XCTAssertEqual(failure(2), .down(3))
        XCTAssertEqual(failure(0, allowed: 1), .down(1))
        XCTAssertEqual(failure(5, interrupted: true), .saysNothing)
        XCTAssertEqual(failure(5, counts: false), .saysNothing)
    }

    /// A whole outage, the way ServiceChecker puts the rules together: one change each way.
    func testOneOutageGivesOneChangeEachWay() {
        let id = UUID()
        var tracker = StatusChangeTracker()
        var shown = ServiceStatus.online, failures = 0, changes: [StatusChange] = []
        for answers in [true, false, false, false, false, true, true] {
            var new: ServiceStatus?
            if answers {
                failures = 0
                new = CheckRule.status(httpStatusCode: 200, latencyMs: 5, slowAbove: nil)
            } else {
                switch CheckRule.failure(isInterruption: false, counts: true, earlier: failures, allowed: 2) {
                case .saysNothing: break
                case .notYet(let n): failures = n
                case .down(let n): failures = n; new = .offline
                }
            }
            if let new {
                if let change = tracker.measured(new, for: id, known: shown) { changes.append(change) }
                shown = new
            }
        }
        XCTAssertEqual(changes.map(\.new), [.offline, .online])
        XCTAssertEqual(changes.map(\.message), [.offline, .recovery])
    }

    // Two values with the same name stopped the app (1.1.2) once their order had been changed.
    func testNamesOfValuesAreMadeUnique() {
        XCTAssertEqual(uniqueNames(["CPU", "Composite", "Composite", "Composite"]), ["CPU", "Composite", "Composite 2", "Composite 3"])
        XCTAssertEqual(uniqueNames(["A", "A", "A 2"]), ["A", "A 3", "A 2"])
        XCTAssertEqual(uniqueNames([]), [])
    }
}
