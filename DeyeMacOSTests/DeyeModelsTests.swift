import XCTest

final class DeyeModelsTests: XCTestCase {
    // MARK: - StationItem

    func testStationItemResolvedIdPrefersStationIdThenFallsBackToId() {
        XCTAssertEqual(StationItem(id: 10, stationId: 20, name: "Plant").resolvedId, 20)
        XCTAssertEqual(StationItem(id: 10, stationId: nil, name: "Plant").resolvedId, 10)
        XCTAssertNil(StationItem(id: nil, stationId: nil, name: "Plant").resolvedId)
    }

    func testStationItemDisplayNameUsesNonEmptyName() {
        XCTAssertEqual(StationItem(id: 1, stationId: 2, name: "Roof Solar").displayName, "Roof Solar")
    }

    func testStationItemDisplayNameFallsBackForEmptyWhitespaceOrNilName() {
        XCTAssertEqual(StationItem(id: 1, stationId: 42, name: "").displayName, "Santral #42")
        XCTAssertEqual(StationItem(id: 1, stationId: 42, name: "   ").displayName, "Santral #42")
        XCTAssertEqual(StationItem(id: 1, stationId: 42, name: "\n\t ").displayName, "Santral #42")
        XCTAssertEqual(StationItem(id: 1, stationId: 42, name: nil).displayName, "Santral #42")
    }

    func testStationItemDisplayNameFallbackUsesIdAndZeroWhenAllIdentifiersMissing() {
        XCTAssertEqual(StationItem(id: 7, stationId: nil, name: " ").displayName, "Santral #7")
        XCTAssertEqual(StationItem(id: nil, stationId: nil, name: nil).displayName, "Santral #0")
    }

    // MARK: - DeyeDataCenter

    func testDataCenterNormalizesMissingTrailingSlash() {
        let center = DeyeDataCenter(id: "custom-eu", name: "Custom EU", apiURL: "https://api.example.com/v1.0")

        XCTAssertEqual(center.apiURL, "https://api.example.com/v1.0/")
        XCTAssertEqual(center.resolvedURL, URL(string: "https://api.example.com/v1.0/"))
        XCTAssertFalse(center.isCustom)
    }

    func testDataCenterKeepsExistingTrailingSlashWithoutDuplicatingIt() {
        let center = DeyeDataCenter(id: "custom-us", name: "Custom US", apiURL: "https://api.example.com/v1.0/", isCustom: true)

        XCTAssertEqual(center.apiURL, "https://api.example.com/v1.0/")
        XCTAssertEqual(center.resolvedURL, URL(string: "https://api.example.com/v1.0/"))
        XCTAssertTrue(center.isCustom)
    }

    func testDataCenterResolvedURLIsNilForInvalidURL() {
        let center = DeyeDataCenter(id: "invalid", name: "Invalid", apiURL: "https://[invalid")

        XCTAssertEqual(center.apiURL, "https://[invalid/")
        XCTAssertNil(center.resolvedURL)
    }

    func testPresetDataCenterHasTrailingSlashAndResolvedURL() {
        XCTAssertTrue(DeyeDataCenter.europe.apiURL.hasSuffix("/"))
        XCTAssertEqual(
            DeyeDataCenter.europe.resolvedURL,
            URL(string: "https://eu1-developer.deyecloud.com/v1.0/")
        )
        XCTAssertTrue(DeyeDataCenter.custom.isCustom)
    }
}
