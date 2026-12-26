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

    // MARK: - DeyeDataCenterURLValidator

    private func assertValidationFailure(
        _ input: String,
        _ expected: DeyeDataCenterValidationError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch DeyeDataCenterURLValidator.validate(input) {
        case .success(let url):
            XCTFail("Expected \(expected) for \(input.debugDescription), got \(url)", file: file, line: line)
        case .failure(let error):
            XCTAssertEqual(error, expected, "input: \(input.debugDescription)", file: file, line: line)
        }
    }

    private func validatedURL(_ input: String) -> URL? {
        try? DeyeDataCenterURLValidator.validate(input).get()
    }

    func testValidatorAcceptsValidCustomURL() {
        XCTAssertEqual(validatedURL("https://api.example.com/v1.0/"), URL(string: "https://api.example.com/v1.0/"))
    }

    func testValidatorTrimsWhitespaceAndNormalizesTrailingSlash() {
        XCTAssertEqual(validatedURL("https://api.example.com/v1.0"), URL(string: "https://api.example.com/v1.0/"))
        XCTAssertEqual(validatedURL("  https://api.example.com/v1.0 \n"), URL(string: "https://api.example.com/v1.0/"))
        XCTAssertEqual(validatedURL("\t https://api.example.com/v1.0/\t"), URL(string: "https://api.example.com/v1.0/"))
    }

    func testValidatorAcceptsUppercaseSchemeAndHostAndNormalizesThem() {
        XCTAssertEqual(validatedURL("HTTPS://API.Example.COM/v1.0"), URL(string: "https://api.example.com/v1.0/"))
    }

    func testValidatorPreservesExplicitPort() {
        XCTAssertEqual(validatedURL("https://api.example.com:8443/v1.0"), URL(string: "https://api.example.com:8443/v1.0/"))
    }

    func testOfficialDataCentersValidateAndPlaceholderCustomDoesNot() {
        XCTAssertEqual(DeyeDataCenter.europe.resolvedURL, URL(string: "https://eu1-developer.deyecloud.com/v1.0/"))
        XCTAssertEqual(DeyeDataCenter.americas.resolvedURL, URL(string: "https://us1-developer.deyecloud.com/v1.0/"))
        XCTAssertEqual(DeyeDataCenter.india.resolvedURL, URL(string: "https://india-developer.deyecloud.com/v1.0/"))
        XCTAssertNil(DeyeDataCenter.europe.validationError)
        XCTAssertNil(DeyeDataCenter.custom.resolvedURL)
        XCTAssertEqual(DeyeDataCenter.custom.validationError, .missingHost)
    }

    func testValidatorRejectsHTTPAndOtherSchemes() {
        assertValidationFailure("http://api.example.com/v1.0/", .unsupportedScheme)
        assertValidationFailure("HTTP://api.example.com/v1.0/", .unsupportedScheme)
        assertValidationFailure("ftp://api.example.com/v1.0/", .unsupportedScheme)
        assertValidationFailure("api.example.com/v1.0/", .unsupportedScheme)
        assertValidationFailure("not a url", .unsupportedScheme)
    }

    func testValidatorRejectsEmptyAndWhitespaceOnlyInput() {
        assertValidationFailure("", .empty)
        assertValidationFailure("   \n\t ", .empty)
    }

    func testValidatorRejectsMissingHost() {
        assertValidationFailure("https://", .missingHost)
        assertValidationFailure("https:///", .missingHost)
        assertValidationFailure("https:///v1.0/", .missingHost)
    }

    func testValidatorRejectsMalformedInput() {
        assertValidationFailure("https://exa mple.com/v1.0/", .malformedURL)
        assertValidationFailure("https://[invalid", .malformedURL)
        assertValidationFailure("https://api.example.com:abc/v1.0/", .malformedURL)
        assertValidationFailure("https://good.com%00.evil.com/v1.0/", .malformedURL)
    }

    func testValidatorRejectsEmbeddedCredentials() {
        assertValidationFailure("https://user:pass@api.example.com/v1.0/", .credentialsNotAllowed)
        assertValidationFailure("https://user@api.example.com/v1.0/", .credentialsNotAllowed)
        assertValidationFailure("https://@api.example.com/v1.0/", .credentialsNotAllowed)
        assertValidationFailure("https://:pass@api.example.com/v1.0/", .credentialsNotAllowed)
    }

    func testValidatorRejectsQueryAndFragment() {
        assertValidationFailure("https://api.example.com/v1.0/?foo=bar", .queryOrFragmentNotAllowed)
        assertValidationFailure("https://api.example.com/v1.0/?", .queryOrFragmentNotAllowed)
        assertValidationFailure("https://api.example.com/v1.0/#section", .queryOrFragmentNotAllowed)
        assertValidationFailure("https://api.example.com/v1.0/#", .queryOrFragmentNotAllowed)
    }

    func testValidatorAcceptsPortBoundaries() {
        XCTAssertEqual(validatedURL("https://api.example.com:1/v1.0/"), URL(string: "https://api.example.com:1/v1.0/"))
        XCTAssertEqual(validatedURL("https://api.example.com:65535/v1.0/"), URL(string: "https://api.example.com:65535/v1.0/"))
        XCTAssertEqual(validatedURL("https://api.example.com:00080/v1.0/"), URL(string: "https://api.example.com:80/v1.0/"))
        XCTAssertEqual(validatedURL("https://[::1]:65535/v1.0/"), URL(string: "https://[::1]:65535/v1.0/"))
    }

    func testValidatorRejectsOutOfRangePort() {
        assertValidationFailure("https://api.example.com:0/v1.0/", .invalidPort)
        assertValidationFailure("https://api.example.com:65536/v1.0/", .invalidPort)
        assertValidationFailure("https://api.example.com:99999/v1.0/", .invalidPort)
        assertValidationFailure("https://api.example.com:2147483648/v1.0/", .invalidPort)
        assertValidationFailure("https://api.example.com:9223372036854775808/v1.0/", .invalidPort)
        assertValidationFailure("https://api.example.com:999999999999999999999/v1.0/", .invalidPort)
        assertValidationFailure("https://api.example.com:18446744073709551616/v1.0/", .invalidPort)
        assertValidationFailure("https://api.example.com:/v1.0/", .invalidPort)
        assertValidationFailure("https://[::1]:999999999999999999999/v1.0/", .invalidPort)
    }

    func testValidatorRejectsMissingOrUnrelatedPath() {
        assertValidationFailure("https://api.example.com", .invalidPath)
        assertValidationFailure("https://api.example.com/", .invalidPath)
        assertValidationFailure("https://api.example.com/v2.0/", .invalidPath)
        assertValidationFailure("https://api.example.com/v1.0/extra", .invalidPath)
        assertValidationFailure("https://api.example.com/v1.0//", .invalidPath)
        assertValidationFailure("https://api.example.com/V1.0/", .invalidPath)
        assertValidationFailure("https://api.example.com/api/v1.0/", .invalidPath)
    }

    func testValidationErrorsHaveClearTurkishMessages() {
        let errors: [DeyeDataCenterValidationError] = [
            .empty, .unsupportedScheme, .malformedURL, .credentialsNotAllowed,
            .missingHost, .invalidPort, .queryOrFragmentNotAllowed, .invalidPath
        ]
        let messages = errors.map { $0.localizedDescription }
        XCTAssertTrue(messages.allSatisfy { !$0.isEmpty })
        XCTAssertEqual(Set(messages).count, errors.count)
        XCTAssertTrue(DeyeDataCenterValidationError.unsupportedScheme.localizedDescription.contains("HTTPS"))
        XCTAssertTrue(DeyeDataCenterValidationError.invalidPath.localizedDescription.contains("/v1.0/"))
        XCTAssertTrue(DeyeDataCenterValidationError.empty.localizedDescription.contains("boş"))
    }

    // MARK: - DeyeDataCenter validation-aware resolution

    func testResolvedURLRejectsInvalidEndpoints() {
        let http = DeyeDataCenter(id: "custom", name: "HTTP", apiURL: "http://api.example.com/v1.0/", isCustom: true)
        XCTAssertNil(http.resolvedURL)
        XCTAssertEqual(http.validationError, .unsupportedScheme)

        let missingPath = DeyeDataCenter(id: "custom", name: "Bare", apiURL: "https://api.example.com", isCustom: true)
        XCTAssertNil(missingPath.resolvedURL)
        XCTAssertEqual(missingPath.validationError, .invalidPath)

        let placeholder = DeyeDataCenter(id: "custom", name: "Placeholder", apiURL: "https://", isCustom: true)
        XCTAssertNil(placeholder.resolvedURL)
        XCTAssertNil(placeholder.normalized())
    }

    func testResolvedURLNormalizesValidEndpoint() {
        let center = DeyeDataCenter(id: "custom", name: "Normalized", apiURL: "HTTPS://API.Example.com/v1.0", isCustom: true)
        XCTAssertEqual(center.resolvedURL, URL(string: "https://api.example.com/v1.0/"))
        XCTAssertNil(center.validationError)
    }

    func testMakeCustomBuildsNormalizedCustomCenter() {
        let result = DeyeDataCenter.makeCustom(from: "  HTTPS://API.Example.com:8443/v1.0 \n")
        switch result {
        case .success(let center):
            XCTAssertEqual(center.id, "custom")
            XCTAssertTrue(center.isCustom)
            XCTAssertEqual(center.apiURL, "https://api.example.com:8443/v1.0/")
            XCTAssertEqual(center.name, "Özel (https://api.example.com:8443/v1.0/)")
            XCTAssertEqual(center.resolvedURL, URL(string: "https://api.example.com:8443/v1.0/"))
        case .failure(let error):
            XCTFail("Expected valid custom center, got \(error)")
        }
    }

    func testMakeCustomRejectsInvalidInput() {
        switch DeyeDataCenter.makeCustom(from: "http://api.example.com/v1.0/") {
        case .success:
            XCTFail("Plain HTTP must be rejected")
        case .failure(let error):
            XCTAssertEqual(error, .unsupportedScheme)
        }

        switch DeyeDataCenter.makeCustom(from: "https://api.example.com") {
        case .success:
            XCTFail("Missing /v1.0/ path must be rejected")
        case .failure(let error):
            XCTAssertEqual(error, .invalidPath)
        }

        switch DeyeDataCenter.makeCustom(from: "https://api.example.com:999999999999999999999/v1.0/") {
        case .success:
            XCTFail("Port overflowing Int must be rejected")
        case .failure(let error):
            XCTAssertEqual(error, .invalidPort)
        }
    }
}
