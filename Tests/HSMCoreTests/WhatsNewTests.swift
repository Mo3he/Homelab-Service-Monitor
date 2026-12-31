import XCTest
@testable import HSMCore

final class WhatsNewTests: XCTestCase {
    func testOnlyWhatIsNew() {
        let releases = ["1.10.0", "1.3.0", "1.2.0"].map { WhatsNew(version: $0, features: []) }
        func versions(_ seen: String?) -> [String] { WhatsNew.unseen(since: seen, in: releases).map(\.version) }
        XCTAssertEqual(versions(nil), ["1.10.0", "1.3.0", "1.2.0"], "no version was stored before 1.3.0")
        XCTAssertEqual(versions("1.2.0"), ["1.10.0", "1.3.0"])
        XCTAssertEqual(versions("1.3.0"), ["1.10.0"], "10 is more than 3")
        XCTAssertEqual(versions("1.10.0"), [])
    }

    func testShownOnce() {
        let defaults = UserDefaults(suiteName: "hsm.test.news")!
        defaults.removePersistentDomain(forName: "hsm.test.news")
        XCTAssertEqual(WhatsNew.unseen(since: defaults.string(forKey: WhatsNew.seenKey)).map(\.version), ["1.3.0", "1.2.0"])
        WhatsNew.markSeen(defaults)
        XCTAssertTrue(WhatsNew.unseen(since: defaults.string(forKey: WhatsNew.seenKey)).isEmpty)
    }
}
