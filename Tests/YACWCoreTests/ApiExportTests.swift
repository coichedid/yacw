import XCTest
import YACWCore

/// Direct XCTest cases for the balance export (the same behavior is also covered by `yacw-cli selftest`).
final class ApiExportTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func doc(_ snaps: [ApiSnapshot], failure: ProviderError? = nil, now: Date? = nil) -> ApiExportDocument {
        let n = now ?? t0
        return ApiExportDocument.make(state: ApiServiceState(snapshots: snaps, failure: failure),
                                      report: ApiAnalysis.report(snaps, now: n), staleAfter: 900, now: n)
    }
    private func snap(_ ago: TimeInterval, _ minor: Int) -> ApiSnapshot {
        ApiSnapshot(ts: t0.addingTimeInterval(-ago), amountMinor: minor, exponent: 2, currency: "USD")
    }

    func testExportedKeysAreExact() throws {
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: doc([snap(600, 1337)]).jsonData()) as? [String: Any])
        XCTAssertEqual(Set(o.keys), ApiExportDocument.keys)
    }

    func testNoReadingGivesNullsNotZero() throws {
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: doc([], failure: .offline).jsonData()) as? [String: Any])
        XCTAssertTrue(o["balance"] is NSNull); XCTAssertTrue(o["balance_read_at"] is NSNull); XCTAssertTrue(o["currency"] is NSNull)
    }

    func testFailedReadKeepsBalanceAndTimestamp() {
        let d = doc([snap(600, 1337)], failure: .offline, now: t0.addingTimeInterval(120))
        XCTAssertEqual(d.balance, 13.37); XCTAssertEqual(d.balanceReadAt, t0.addingTimeInterval(-600)); XCTAssertEqual(d.state, .offline)
    }

    func testFileNameValidation() {
        func v(_ n: String) -> ApiExportNameIssue? { ApiExport.validate(fileName: n, exportDir: "/a", consumptionDir: "/b", consumptionPattern: "consumption_*.md") }
        XCTAssertNil(v("yacw_balance.md"))
        for bad in ["", ".", "..", "a/b.md", "*.md", "x.txt", ".md"] { XCTAssertNotNil(v(bad), bad) }
        XCTAssertEqual(ApiExport.validate(fileName: "consumption_x.md", exportDir: "/a", consumptionDir: "/a", consumptionPattern: "consumption_*.md"), .collidesWithConsumption)
    }

    func testThrottle() {
        let d = doc([snap(600, 1337)])
        var t = ApiExportTracker()
        XCTAssertTrue(t.shouldWrite(d, settingsChanged: false, now: t0))
        t.recordWrite(d, at: t0)
        XCTAssertFalse(t.shouldWrite(d, settingsChanged: false, now: t0.addingTimeInterval(899)))
        XCTAssertTrue(t.shouldWrite(d, settingsChanged: false, now: t0.addingTimeInterval(900)))
        XCTAssertTrue(t.shouldWrite(d, settingsChanged: true, now: t0.addingTimeInterval(1)))
        XCTAssertTrue(t.shouldWrite(doc([snap(600, 1337), snap(0, 1300)]), settingsChanged: false, now: t0.addingTimeInterval(1)))
    }
}
