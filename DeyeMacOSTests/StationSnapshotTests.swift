import XCTest

final class StationSnapshotTests: XCTestCase {
    private func makeSnapshot(
        wirePowerW: Double? = nil,
        batteryPowerW: Double? = nil,
        chargePowerW: Double? = nil,
        dischargePowerW: Double? = nil
    ) -> StationSnapshot {
        StationSnapshot(
            stationId: 1,
            stationName: "Test Station",
            generationPowerW: nil,
            consumptionPowerW: nil,
            wirePowerW: wirePowerW,
            batteryPowerW: batteryPowerW,
            batterySocPercent: nil,
            chargePowerW: chargePowerW,
            dischargePowerW: dischargePowerW,
            lastUpdateEpochMs: nil,
            fetchedAtEpochMs: 1_700_000_000_000
        )
    }

    // MARK: - effectiveGridPower

    func testEffectiveGridPowerNilReturnsZero() {
        XCTAssertEqual(makeSnapshot().effectiveGridPower(), 0.0)
    }

    func testEffectiveGridPowerExactImportThresholdIsKept() {
        XCTAssertEqual(makeSnapshot(wirePowerW: 150.0).effectiveGridPower(), 150.0)
    }

    func testEffectiveGridPowerInsideImportBandIsZeroed() {
        XCTAssertEqual(makeSnapshot(wirePowerW: 149.99).effectiveGridPower(), 0.0)
        XCTAssertEqual(makeSnapshot(wirePowerW: 0.0).effectiveGridPower(), 0.0)
        XCTAssertEqual(makeSnapshot(wirePowerW: -149.99).effectiveGridPower(), 0.0)
    }

    func testEffectiveGridPowerAboveImportThresholdIsKept() {
        XCTAssertEqual(makeSnapshot(wirePowerW: 500.0).effectiveGridPower(), 500.0)
    }

    func testEffectiveGridPowerExactExportThresholdIsKept() {
        XCTAssertEqual(makeSnapshot(wirePowerW: -150.0).effectiveGridPower(), -150.0)
    }

    func testEffectiveGridPowerBelowExportThresholdIsKept() {
        XCTAssertEqual(makeSnapshot(wirePowerW: -400.0).effectiveGridPower(), -400.0)
    }

    func testEffectiveGridPowerRespectsAsymmetricThresholds() {
        let insideExportBand = makeSnapshot(wirePowerW: -50.0)
        XCTAssertEqual(insideExportBand.effectiveGridPower(importThreshold: 100.0, exportThreshold: 50.0), -50.0)
        XCTAssertEqual(makeSnapshot(wirePowerW: -49.99).effectiveGridPower(importThreshold: 100.0, exportThreshold: 50.0), 0.0)
        XCTAssertEqual(makeSnapshot(wirePowerW: 60.0).effectiveGridPower(importThreshold: 100.0, exportThreshold: 50.0), 0.0)
        XCTAssertEqual(makeSnapshot(wirePowerW: 100.0).effectiveGridPower(importThreshold: 100.0, exportThreshold: 50.0), 100.0)
    }

    // MARK: - effectiveBatteryPower

    func testEffectiveBatteryPowerNilReturnsZero() {
        XCTAssertEqual(makeSnapshot().effectiveBatteryPower(), 0.0)
    }

    func testEffectiveBatteryPowerExactDischargeThresholdIsKept() {
        XCTAssertEqual(makeSnapshot(batteryPowerW: 200.0).effectiveBatteryPower(), 200.0)
    }

    func testEffectiveBatteryPowerInsideDischargeBandIsZeroed() {
        XCTAssertEqual(makeSnapshot(batteryPowerW: 199.99).effectiveBatteryPower(), 0.0)
        XCTAssertEqual(makeSnapshot(batteryPowerW: 0.0).effectiveBatteryPower(), 0.0)
        XCTAssertEqual(makeSnapshot(batteryPowerW: -199.99).effectiveBatteryPower(), 0.0)
    }

    func testEffectiveBatteryPowerAboveDischargeThresholdIsKept() {
        XCTAssertEqual(makeSnapshot(batteryPowerW: 350.0).effectiveBatteryPower(), 350.0)
    }

    func testEffectiveBatteryPowerExactChargeThresholdIsKept() {
        XCTAssertEqual(makeSnapshot(batteryPowerW: -200.0).effectiveBatteryPower(), -200.0)
    }

    func testEffectiveBatteryPowerBelowChargeThresholdIsKept() {
        XCTAssertEqual(makeSnapshot(batteryPowerW: -450.0).effectiveBatteryPower(), -450.0)
    }

    func testEffectiveBatteryPowerRespectsAsymmetricThresholds() {
        let snapshotInside = makeSnapshot(batteryPowerW: 150.0)
        XCTAssertEqual(snapshotInside.effectiveBatteryPower(chargeThreshold: 100.0, dischargeThreshold: 300.0), 0.0)
        XCTAssertEqual(makeSnapshot(batteryPowerW: 299.9).effectiveBatteryPower(chargeThreshold: 100.0, dischargeThreshold: 300.0), 0.0)
        XCTAssertEqual(makeSnapshot(batteryPowerW: 300.0).effectiveBatteryPower(chargeThreshold: 100.0, dischargeThreshold: 300.0), 300.0)
        XCTAssertEqual(makeSnapshot(batteryPowerW: -99.9).effectiveBatteryPower(chargeThreshold: 100.0, dischargeThreshold: 300.0), 0.0)
        XCTAssertEqual(makeSnapshot(batteryPowerW: -100.0).effectiveBatteryPower(chargeThreshold: 100.0, dischargeThreshold: 300.0), -100.0)
    }

    // MARK: - isCharging / isDischarging

    func testIsChargingUsesChargePowerThresholdBoundary() {
        XCTAssertTrue(makeSnapshot(chargePowerW: 200.0).isCharging())
        XCTAssertTrue(makeSnapshot(chargePowerW: 200.0).isCharging)
        XCTAssertFalse(makeSnapshot(chargePowerW: 199.99).isCharging())
        XCTAssertFalse(makeSnapshot(chargePowerW: 150.0).isCharging)
    }

    func testIsChargingFallsBackToNegativeBatteryPower() {
        XCTAssertTrue(makeSnapshot(batteryPowerW: -200.0).isCharging())
        XCTAssertFalse(makeSnapshot(batteryPowerW: -199.99).isCharging())
        XCTAssertFalse(makeSnapshot(batteryPowerW: 400.0).isCharging())
    }

    func testIsChargingFalseWhenPowerValuesAreNil() {
        XCTAssertFalse(makeSnapshot().isCharging())
        XCTAssertFalse(makeSnapshot().isCharging)
    }

    func testIsChargingRespectsCustomThreshold() {
        XCTAssertTrue(makeSnapshot(chargePowerW: 100.0).isCharging(threshold: 100.0))
        XCTAssertFalse(makeSnapshot(chargePowerW: 99.99).isCharging(threshold: 100.0))
        XCTAssertTrue(makeSnapshot(batteryPowerW: -100.0).isCharging(threshold: 100.0))
        XCTAssertFalse(makeSnapshot(batteryPowerW: -99.99).isCharging(threshold: 100.0))
    }

    func testIsDischargingUsesDischargePowerThresholdBoundary() {
        XCTAssertTrue(makeSnapshot(dischargePowerW: 200.0).isDischarging())
        XCTAssertTrue(makeSnapshot(dischargePowerW: 200.0).isDischarging)
        XCTAssertFalse(makeSnapshot(dischargePowerW: 199.99).isDischarging())
        XCTAssertFalse(makeSnapshot(dischargePowerW: 150.0).isDischarging)
    }

    func testIsDischargingFallsBackToPositiveBatteryPower() {
        XCTAssertTrue(makeSnapshot(batteryPowerW: 200.0).isDischarging())
        XCTAssertFalse(makeSnapshot(batteryPowerW: 199.99).isDischarging())
        XCTAssertFalse(makeSnapshot(batteryPowerW: -400.0).isDischarging())
    }

    func testIsDischargingFalseWhenPowerValuesAreNil() {
        XCTAssertFalse(makeSnapshot().isDischarging())
        XCTAssertFalse(makeSnapshot().isDischarging)
    }

    func testIsDischargingRespectsCustomThreshold() {
        XCTAssertTrue(makeSnapshot(dischargePowerW: 100.0).isDischarging(threshold: 100.0))
        XCTAssertFalse(makeSnapshot(dischargePowerW: 99.99).isDischarging(threshold: 100.0))
        XCTAssertTrue(makeSnapshot(batteryPowerW: 100.0).isDischarging(threshold: 100.0))
        XCTAssertFalse(makeSnapshot(batteryPowerW: 99.99).isDischarging(threshold: 100.0))
    }

    // MARK: - Grid direction

    func testIsSellingToGridSignConventionAndBoundaries() {
        XCTAssertTrue(makeSnapshot(wirePowerW: -150.0).isSellingToGrid())
        XCTAssertTrue(makeSnapshot(wirePowerW: -150.0).isSellingToGrid)
        XCTAssertTrue(makeSnapshot(wirePowerW: -300.0).isSellingToGrid())
        XCTAssertFalse(makeSnapshot(wirePowerW: -149.99).isSellingToGrid())
        XCTAssertFalse(makeSnapshot(wirePowerW: 500.0).isSellingToGrid())
        XCTAssertFalse(makeSnapshot(wirePowerW: 0.0).isSellingToGrid())
        XCTAssertFalse(makeSnapshot().isSellingToGrid())
    }

    func testIsBuyingFromGridSignConventionAndBoundaries() {
        XCTAssertTrue(makeSnapshot(wirePowerW: 150.0).isBuyingFromGrid())
        XCTAssertTrue(makeSnapshot(wirePowerW: 150.0).isBuyingFromGrid)
        XCTAssertTrue(makeSnapshot(wirePowerW: 500.0).isBuyingFromGrid())
        XCTAssertFalse(makeSnapshot(wirePowerW: 149.99).isBuyingFromGrid())
        XCTAssertFalse(makeSnapshot(wirePowerW: -300.0).isBuyingFromGrid())
        XCTAssertFalse(makeSnapshot(wirePowerW: 0.0).isBuyingFromGrid())
        XCTAssertFalse(makeSnapshot().isBuyingFromGrid())
    }

    func testGridDirectionRespectsCustomThreshold() {
        XCTAssertTrue(makeSnapshot(wirePowerW: -100.0).isSellingToGrid(threshold: 100.0))
        XCTAssertFalse(makeSnapshot(wirePowerW: -99.99).isSellingToGrid(threshold: 100.0))
        XCTAssertTrue(makeSnapshot(wirePowerW: 100.0).isBuyingFromGrid(threshold: 100.0))
        XCTAssertFalse(makeSnapshot(wirePowerW: 99.99).isBuyingFromGrid(threshold: 100.0))
    }
}
