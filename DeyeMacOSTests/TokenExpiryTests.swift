import XCTest

final class TokenExpiryTests: XCTestCase {
    private let issuedAt = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - parseExpiresIn

    func testParseExpiresInReadsSecondsStringFromDeyeResponse() {
        XCTAssertEqual(TokenExpiry.parseExpiresIn("5183999"), 5_183_999)
        XCTAssertEqual(TokenExpiry.parseExpiresIn("3600"), 3_600)
    }

    func testParseExpiresInTrimsWhitespace() {
        XCTAssertEqual(TokenExpiry.parseExpiresIn(" 120 "), 120)
    }

    func testParseExpiresInRejectsMissingEmptyAndInvalidValues() {
        XCTAssertNil(TokenExpiry.parseExpiresIn(nil))
        XCTAssertNil(TokenExpiry.parseExpiresIn(""))
        XCTAssertNil(TokenExpiry.parseExpiresIn("   "))
        XCTAssertNil(TokenExpiry.parseExpiresIn("soon"))
        XCTAssertNil(TokenExpiry.parseExpiresIn("0"))
        XCTAssertNil(TokenExpiry.parseExpiresIn("-60"))
        XCTAssertNil(TokenExpiry.parseExpiresIn("nan"))
        XCTAssertNil(TokenExpiry.parseExpiresIn("inf"))
    }

    // MARK: - Refresh deadline

    func testRefreshDeadlineIsSafetyMarginBeforeExpiry() throws {
        let expiry = try XCTUnwrap(TokenExpiry(issuedAt: issuedAt, expiresIn: 3_600, safetyMargin: 300))

        XCTAssertEqual(expiry.expiresAt, issuedAt.addingTimeInterval(3_600))
        XCTAssertEqual(expiry.refreshAt, issuedAt.addingTimeInterval(3_300))
        XCTAssertFalse(expiry.requiresRefresh(at: issuedAt.addingTimeInterval(3_299)))
        XCTAssertTrue(expiry.requiresRefresh(at: issuedAt.addingTimeInterval(3_300)))
        XCTAssertTrue(expiry.requiresRefresh(at: issuedAt.addingTimeInterval(3_600)))
    }

    func testShortLivedTokenRefreshesAfterHalfItsLifetimeInsteadOfImmediately() throws {
        let expiry = try XCTUnwrap(TokenExpiry(issuedAt: issuedAt, expiresIn: 100, safetyMargin: 300))

        XCTAssertEqual(expiry.refreshAt, issuedAt.addingTimeInterval(50))
        XCTAssertFalse(expiry.requiresRefresh(at: issuedAt))
        XCTAssertTrue(expiry.requiresRefresh(at: issuedAt.addingTimeInterval(50)))
    }

    func testZeroMarginRefreshesOnlyAtExpiry() throws {
        let expiry = try XCTUnwrap(TokenExpiry(issuedAt: issuedAt, expiresIn: 60, safetyMargin: 0))

        XCTAssertEqual(expiry.refreshAt, issuedAt.addingTimeInterval(60))
        XCTAssertFalse(expiry.requiresRefresh(at: issuedAt.addingTimeInterval(59.9)))
        XCTAssertTrue(expiry.requiresRefresh(at: issuedAt.addingTimeInterval(60)))
    }

    func testNegativeMarginIsTreatedAsZero() throws {
        let expiry = try XCTUnwrap(TokenExpiry(issuedAt: issuedAt, expiresIn: 60, safetyMargin: -30))

        XCTAssertEqual(expiry.refreshAt, issuedAt.addingTimeInterval(60))
    }

    func testInvalidLifetimeReturnsNil() {
        XCTAssertNil(TokenExpiry(issuedAt: issuedAt, expiresIn: 0))
        XCTAssertNil(TokenExpiry(issuedAt: issuedAt, expiresIn: -1))
        XCTAssertNil(TokenExpiry(issuedAt: issuedAt, expiresIn: .nan))
        XCTAssertNil(TokenExpiry(issuedAt: issuedAt, expiresIn: .infinity))
    }
}
