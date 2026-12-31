import XCTest
@testable import HSMCore

final class ServiceSyncTests: XCTestCase {
    private let day: TimeInterval = 86_400
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func service(_ name: String, id: UUID = UUID(), revision: Date?) -> Service {
        var service = Service(id: id, name: name, host: "10.0.0.1", port: 80)
        service.definitionRevision = revision
        return service
    }

    func testDeletedServiceStaysAwayHoweverOldTheDeletionIs() {
        let old = service("Old", revision: start), kept = service("Kept", revision: start)
        let deletions = [old.id: start + day]
        let merged = ServiceSync.merge(local: [kept], remote: [kept, old], deletions: deletions)
        XCTAssertEqual(merged.map(\.name), ["Kept"])
        // The outdated list in iCloud has to be corrected.
        XCTAssertTrue(ServiceSync.isOutdated(remote: [kept, old], comparedWith: merged))
        XCTAssertEqual(ServiceSync.combine(deletions, [:]), deletions)
    }

    func testServiceWithoutRevisionCanBeDeleted() {
        let old = service("Old", revision: nil)
        XCTAssertEqual(ServiceSync.merge(local: [old], remote: [], deletions: [old.id: start]), [])
    }

    func testAddedAgainAfterDeletionStays() {
        let again = service("Again", revision: start + day)
        XCTAssertEqual(ServiceSync.merge(local: [], remote: [again], deletions: [again.id: start]).map(\.id), [again.id])
    }

    func testNewerEditWinsAndKeepsOwnStatus() {
        let id = UUID()
        var own = service("Before", id: id, revision: start)
        own.status = .online
        var remote = service("After", id: id, revision: start + 1)
        remote.status = .offline
        let merged = ServiceSync.merge(local: [own], remote: [remote], deletions: [:])
        XCTAssertEqual(merged.map(\.name), ["After"])
        XCTAssertEqual(merged.first?.status, .online)
        XCTAssertFalse(ServiceSync.isOutdated(remote: [remote], comparedWith: merged))
        // The other way round this device's edit wins, and iCloud needs it.
        let kept = ServiceSync.merge(local: [remote], remote: [own], deletions: [:])
        XCTAssertEqual(kept.map(\.name), ["After"])
        XCTAssertTrue(ServiceSync.isOutdated(remote: [own], comparedWith: kept))
    }

    func testNewServiceStartsWithUnknownStatus() {
        var remote = service("New", revision: start)
        remote.status = .online
        XCTAssertEqual(ServiceSync.merge(local: [], remote: [remote], deletions: [:]).first?.status, .unknown)
    }

    func testDifferentOrderIsNotOutdated() {
        let a = service("A", revision: start), b = service("B", revision: nil)
        XCTAssertFalse(ServiceSync.isOutdated(remote: [a, b], comparedWith: [b, a]))
        XCTAssertTrue(ServiceSync.isOutdated(remote: [a], comparedWith: [a, b]))
    }

    func testOnlyTheNewestDeletionsAreKept() {
        let many = Dictionary(uniqueKeysWithValues: (0..<1_100).map { (UUID(), start + Double($0)) })
        let combined = ServiceSync.combine(many, [:])
        XCTAssertEqual(combined.count, ServiceSync.maxDeletions)
        XCTAssertEqual(combined.values.min(), start + 100)
    }
}
