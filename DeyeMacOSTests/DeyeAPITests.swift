import XCTest

final class DeyeAPITests: XCTestCase {
    func testNormalizeEpochRejectsNilZeroAndNegativeValues() {
        XCTAssertNil(DeyeAPI.normalizeEpoch(nil))
        XCTAssertNil(DeyeAPI.normalizeEpoch(0))
        XCTAssertNil(DeyeAPI.normalizeEpoch(-1))
        XCTAssertNil(DeyeAPI.normalizeEpoch(-1_700_000_000))
    }

    func testNormalizeEpochConvertsSecondsToMilliseconds() {
        XCTAssertEqual(DeyeAPI.normalizeEpoch(1_700_000_000), 1_700_000_000_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(1_700_000_000.75), 1_700_000_000_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(1), 1_000)
    }

    func testNormalizeEpochKeepsMillisecondValuesUnchanged() {
        XCTAssertEqual(DeyeAPI.normalizeEpoch(1_700_000_000_000), 1_700_000_000_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(13_000_000_000), 13_000_000_000)
    }

    func testNormalizeEpochBoundaryAtTenBillion() {
        XCTAssertEqual(DeyeAPI.normalizeEpoch(9_999_999_999), 9_999_999_999_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(10_000_000_000), 10_000_000_000)
        XCTAssertEqual(DeyeAPI.normalizeEpoch(10_000_000_001), 10_000_000_001)
    }
}
