import XCTest

@MainActor
final class FormattersTests: XCTestCase {
    // MARK: - power

    func testPowerNilReturnsPlaceholder() {
        XCTAssertEqual(Formatters.power(nil), "-- W")
    }

    func testPowerBelowOneKilowattUsesIntegerWatts() {
        XCTAssertEqual(Formatters.power(0), "0 W")
        XCTAssertEqual(Formatters.power(350), "350 W")
        XCTAssertEqual(Formatters.power(999), "999 W")
    }

    func testPowerAtOrAboveOneKilowattUsesKilowatts() {
        XCTAssertEqual(Formatters.power(1000), "1.00 kW")
        XCTAssertEqual(Formatters.power(2450), "2.45 kW")
    }

    func testPowerKeepsSignUnlessAbsoluteIsRequested() {
        XCTAssertEqual(Formatters.power(-500), "-500 W")
        XCTAssertEqual(Formatters.power(-500, absolute: true), "500 W")
        XCTAssertEqual(Formatters.power(-1500), "-1.50 kW")
        XCTAssertEqual(Formatters.power(-1500, absolute: true), "1.50 kW")
    }

    // MARK: - compactPower

    func testCompactPowerNilReturnsPlaceholder() {
        XCTAssertEqual(Formatters.compactPower(nil), "--")
    }

    func testCompactPowerBelowOneKilowattUsesIntegerWatts() {
        XCTAssertEqual(Formatters.compactPower(0), "0 W")
        XCTAssertEqual(Formatters.compactPower(350), "350 W")
        XCTAssertEqual(Formatters.compactPower(999), "999 W")
    }

    func testCompactPowerAtOrAboveOneKilowattUsesOneDecimalKilowatts() {
        XCTAssertEqual(Formatters.compactPower(1000), "1.0 kW")
        XCTAssertEqual(Formatters.compactPower(2500), "2.5 kW")
    }

    func testCompactPowerKeepsSignUnlessAbsoluteIsRequested() {
        XCTAssertEqual(Formatters.compactPower(-500), "-500 W")
        XCTAssertEqual(Formatters.compactPower(-500, absolute: true), "500 W")
        XCTAssertEqual(Formatters.compactPower(-2500), "-2.5 kW")
        XCTAssertEqual(Formatters.compactPower(-2500, absolute: true), "2.5 kW")
    }

    // MARK: - percentage

    func testPercentageNilReturnsPlaceholder() {
        XCTAssertEqual(Formatters.percentage(nil), "--%")
    }

    func testPercentageRoundsToNearestInteger() {
        XCTAssertEqual(Formatters.percentage(0), "%0")
        XCTAssertEqual(Formatters.percentage(42), "%42")
        XCTAssertEqual(Formatters.percentage(84.4), "%84")
        XCTAssertEqual(Formatters.percentage(84.6), "%85")
        XCTAssertEqual(Formatters.percentage(49.5), "%50")
        XCTAssertEqual(Formatters.percentage(100), "%100")
    }
}
