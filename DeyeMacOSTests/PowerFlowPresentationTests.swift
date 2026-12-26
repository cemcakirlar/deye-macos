import XCTest

final class PowerFlowPresentationTests: XCTestCase {
    private func makeSnapshot(
        generationPowerW: Double? = 2_000,
        consumptionPowerW: Double? = 800,
        wirePowerW: Double? = nil,
        batteryPowerW: Double? = nil,
        batterySocPercent: Double? = 80,
        chargePowerW: Double? = nil,
        dischargePowerW: Double? = nil
    ) -> StationSnapshot {
        StationSnapshot(
            stationId: 1,
            stationName: "Test Station",
            generationPowerW: generationPowerW,
            consumptionPowerW: consumptionPowerW,
            wirePowerW: wirePowerW,
            batteryPowerW: batteryPowerW,
            batterySocPercent: batterySocPercent,
            chargePowerW: chargePowerW,
            dischargePowerW: dischargePowerW,
            lastUpdateEpochMs: nil,
            fetchedAtEpochMs: 1_700_000_000_000
        )
    }

    // MARK: - Grid direction (default thresholds)

    func testGridBalancedInsideDefaultDeadband() {
        for wirePowerW in [149.99, 0.0, -149.99] {
            let presentation = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: wirePowerW))
            XCTAssertEqual(presentation.effectiveGridPowerW, 0.0)
            XCTAssertEqual(presentation.gridDirection, .balanced)
            XCTAssertFalse(presentation.isBuyingFromGrid)
            XCTAssertFalse(presentation.isSellingToGrid)
            XCTAssertFalse(presentation.isGridFlowActive)
        }
    }

    func testGridBuyingAtAndAboveDefaultImportThreshold() {
        let atThreshold = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 150.0))
        XCTAssertEqual(atThreshold.effectiveGridPowerW, 150.0)
        XCTAssertEqual(atThreshold.gridDirection, .buying)
        XCTAssertTrue(atThreshold.isBuyingFromGrid)
        XCTAssertFalse(atThreshold.isSellingToGrid)
        XCTAssertTrue(atThreshold.isGridFlowActive)

        let justAbove = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 150.01))
        XCTAssertEqual(justAbove.effectiveGridPowerW, 150.01)
        XCTAssertEqual(justAbove.gridDirection, .buying)
    }

    func testGridSellingAtAndBelowDefaultExportThreshold() {
        let atThreshold = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: -150.0))
        XCTAssertEqual(atThreshold.effectiveGridPowerW, -150.0)
        XCTAssertEqual(atThreshold.gridDirection, .selling)
        XCTAssertTrue(atThreshold.isSellingToGrid)
        XCTAssertFalse(atThreshold.isBuyingFromGrid)
        XCTAssertTrue(atThreshold.isGridFlowActive)

        let justBelow = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: -150.01))
        XCTAssertEqual(justBelow.effectiveGridPowerW, -150.01)
        XCTAssertEqual(justBelow.gridDirection, .selling)
    }

    func testGridPreservesLargePowersOutsideDeadband() {
        let buying = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 900.0))
        XCTAssertEqual(buying.effectiveGridPowerW, 900.0)
        XCTAssertEqual(buying.gridDirection, .buying)

        let selling = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: -2_400.0))
        XCTAssertEqual(selling.effectiveGridPowerW, -2_400.0)
        XCTAssertEqual(selling.gridDirection, .selling)
    }

    // MARK: - Battery state (default thresholds)

    func testBatteryIdleInsideDefaultDeadband() {
        for batteryPowerW in [199.99, 0.0, -199.99] {
            let presentation = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: batteryPowerW))
            XCTAssertEqual(presentation.effectiveBatteryPowerW, 0.0)
            XCTAssertEqual(presentation.batteryState, .idle)
            XCTAssertFalse(presentation.isCharging)
            XCTAssertFalse(presentation.isDischarging)
            XCTAssertFalse(presentation.isBatteryFlowActive)
        }
    }

    func testBatteryDischargingAtAndAboveDefaultDischargeThreshold() {
        let atThreshold = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: 200.0))
        XCTAssertEqual(atThreshold.effectiveBatteryPowerW, 200.0)
        XCTAssertEqual(atThreshold.batteryState, .discharging)
        XCTAssertTrue(atThreshold.isDischarging)
        XCTAssertFalse(atThreshold.isCharging)
        XCTAssertTrue(atThreshold.isBatteryFlowActive)

        let justAbove = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: 200.01))
        XCTAssertEqual(justAbove.effectiveBatteryPowerW, 200.01)
        XCTAssertEqual(justAbove.batteryState, .discharging)
    }

    func testBatteryChargingAtAndBelowNegativeDefaultChargeThreshold() {
        let atThreshold = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: -200.0))
        XCTAssertEqual(atThreshold.effectiveBatteryPowerW, -200.0)
        XCTAssertEqual(atThreshold.batteryState, .charging)
        XCTAssertTrue(atThreshold.isCharging)
        XCTAssertFalse(atThreshold.isDischarging)
        XCTAssertTrue(atThreshold.isBatteryFlowActive)

        let justBelow = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: -200.01))
        XCTAssertEqual(justBelow.effectiveBatteryPowerW, -200.01)
        XCTAssertEqual(justBelow.batteryState, .charging)
    }

    func testChargePowerDrivesChargingAtExactBoundary() {
        let below = PowerFlowPresentation(snapshot: makeSnapshot(chargePowerW: 199.99))
        XCTAssertEqual(below.effectiveBatteryPowerW, 0.0)
        XCTAssertEqual(below.batteryState, .idle)

        let atThreshold = PowerFlowPresentation(snapshot: makeSnapshot(chargePowerW: 200.0))
        XCTAssertEqual(atThreshold.effectiveBatteryPowerW, 0.0)
        XCTAssertEqual(atThreshold.batteryState, .charging)
        XCTAssertTrue(atThreshold.isCharging)

        let justAbove = PowerFlowPresentation(snapshot: makeSnapshot(chargePowerW: 200.01))
        XCTAssertEqual(justAbove.batteryState, .charging)
    }

    func testDischargePowerDrivesDischargingAtExactBoundary() {
        let below = PowerFlowPresentation(snapshot: makeSnapshot(dischargePowerW: 199.99))
        XCTAssertEqual(below.effectiveBatteryPowerW, 0.0)
        XCTAssertEqual(below.batteryState, .idle)

        let atThreshold = PowerFlowPresentation(snapshot: makeSnapshot(dischargePowerW: 200.0))
        XCTAssertEqual(atThreshold.effectiveBatteryPowerW, 0.0)
        XCTAssertEqual(atThreshold.batteryState, .discharging)
        XCTAssertTrue(atThreshold.isDischarging)

        let justAbove = PowerFlowPresentation(snapshot: makeSnapshot(dischargePowerW: 200.01))
        XCTAssertEqual(justAbove.batteryState, .discharging)
    }

    func testSignedBatteryPowerFallbackDrivesStateWithoutMagnitudeSensors() {
        let charging = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: -250.0))
        XCTAssertEqual(charging.effectiveBatteryPowerW, -250.0)
        XCTAssertEqual(charging.batteryState, .charging)

        let discharging = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: 250.0))
        XCTAssertEqual(discharging.effectiveBatteryPowerW, 250.0)
        XCTAssertEqual(discharging.batteryState, .discharging)
    }

    func testChargingTakesPrecedenceWhenBothStatesMatch() {
        let presentation = PowerFlowPresentation(
            snapshot: makeSnapshot(chargePowerW: 300.0, dischargePowerW: 300.0)
        )
        XCTAssertEqual(presentation.batteryState, .charging)
        XCTAssertTrue(presentation.isCharging)
        XCTAssertFalse(presentation.isDischarging)
    }

    // MARK: - Custom thresholds

    func testDefaultThresholdsMatchCurrentDefaults() {
        let thresholds = PowerFlowThresholds(config: AppConfig())
        XCTAssertEqual(
            thresholds,
            PowerFlowThresholds(
                gridImportW: 150.0,
                gridExportW: 150.0,
                batteryChargeW: 200.0,
                batteryDischargeW: 200.0
            )
        )
        XCTAssertEqual(PowerFlowThresholds.standard, thresholds)
    }

    func testCustomThresholdsFromConfigAreAppliedAtBoundaries() {
        var config = AppConfig()
        config.gridImportThresholdW = 300.0
        config.gridExportThresholdW = 40.0
        config.batteryChargeThresholdW = 75.0
        config.batteryDischargeThresholdW = 500.0

        let thresholds = PowerFlowThresholds(config: config)
        XCTAssertEqual(thresholds.gridImportW, 300.0)
        XCTAssertEqual(thresholds.gridExportW, 40.0)
        XCTAssertEqual(thresholds.batteryChargeW, 75.0)
        XCTAssertEqual(thresholds.batteryDischargeW, 500.0)

        let importBelow = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 299.99), config: config)
        XCTAssertEqual(importBelow.effectiveGridPowerW, 0.0)
        XCTAssertEqual(importBelow.gridDirection, .balanced)

        let importAt = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 300.0), config: config)
        XCTAssertEqual(importAt.effectiveGridPowerW, 300.0)
        XCTAssertEqual(importAt.gridDirection, .buying)

        let exportBelow = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: -39.99), config: config)
        XCTAssertEqual(exportBelow.effectiveGridPowerW, 0.0)
        XCTAssertEqual(exportBelow.gridDirection, .balanced)

        let exportAt = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: -40.0), config: config)
        XCTAssertEqual(exportAt.effectiveGridPowerW, -40.0)
        XCTAssertEqual(exportAt.gridDirection, .selling)

        let dischargeBelow = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: 499.99), config: config)
        XCTAssertEqual(dischargeBelow.effectiveBatteryPowerW, 0.0)
        XCTAssertEqual(dischargeBelow.batteryState, .idle)

        let dischargeAt = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: 500.0), config: config)
        XCTAssertEqual(dischargeAt.effectiveBatteryPowerW, 500.0)
        XCTAssertEqual(dischargeAt.batteryState, .discharging)

        let chargeBelow = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: -74.99), config: config)
        XCTAssertEqual(chargeBelow.effectiveBatteryPowerW, 0.0)
        XCTAssertEqual(chargeBelow.batteryState, .idle)

        let chargeAt = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: -75.0), config: config)
        XCTAssertEqual(chargeAt.effectiveBatteryPowerW, -75.0)
        XCTAssertEqual(chargeAt.batteryState, .charging)
    }

    func testZeroThresholdsPreserveLegacyDirectionDerivationFromEffectivePower() {
        let thresholds = PowerFlowThresholds(gridImportW: 0.0, gridExportW: 0.0)
        let atZero = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 0.0), thresholds: thresholds)
        XCTAssertEqual(atZero.effectiveGridPowerW, 0.0)
        XCTAssertEqual(atZero.gridDirection, .selling)

        let nilWithZeroThresholds = PowerFlowPresentation(snapshot: nil, thresholds: thresholds)
        XCTAssertEqual(nilWithZeroThresholds.effectiveGridPowerW, 0.0)
        XCTAssertEqual(nilWithZeroThresholds.gridDirection, .selling)

        let zeroExport = PowerFlowThresholds(gridImportW: 150.0, gridExportW: 0.0)
        let insideBand = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 10.0), thresholds: zeroExport)
        XCTAssertEqual(insideBand.effectiveGridPowerW, 0.0)
        XCTAssertEqual(insideBand.gridDirection, .selling)
    }

    // MARK: - Nil data

    func testNilSnapshotProducesBalancedIdleDefaults() {
        let presentation = PowerFlowPresentation(snapshot: nil)
        XCTAssertNil(presentation.snapshot)
        XCTAssertEqual(presentation.effectiveGridPowerW, 0.0)
        XCTAssertEqual(presentation.effectiveBatteryPowerW, 0.0)
        XCTAssertEqual(presentation.gridDirection, .balanced)
        XCTAssertEqual(presentation.batteryState, .idle)
        XCTAssertFalse(presentation.isGridFlowActive)
        XCTAssertFalse(presentation.isBatteryFlowActive)

        XCTAssertEqual(presentation.gridStatusLabel, "Dengeli (0 W)")
        XCTAssertEqual(presentation.gridDiagramStatusLabel, "Dengeli (0 W)")
        XCTAssertEqual(presentation.gridEmoji, "⚡️")
        XCTAssertEqual(presentation.gridTint, .secondary)

        XCTAssertEqual(presentation.batteryStatusLabel, "Durağan (0 W)")
        XCTAssertEqual(presentation.batteryDiagramStatusLabel, "Beklemede")
        XCTAssertEqual(presentation.batteryEmoji, "🔋")
        XCTAssertEqual(presentation.batteryTint, .secondary)
        XCTAssertEqual(presentation.batteryStatusIconName, "pause.fill")
        XCTAssertEqual(presentation.batteryDiagramIconName, "battery.75percent")
    }

    func testSnapshotWithNilPowerValuesProducesBalancedIdleDefaults() {
        let snapshot = makeSnapshot(
            wirePowerW: nil,
            batteryPowerW: nil,
            chargePowerW: nil,
            dischargePowerW: nil
        )
        let presentation = PowerFlowPresentation(snapshot: snapshot)
        XCTAssertEqual(presentation.effectiveGridPowerW, 0.0)
        XCTAssertEqual(presentation.effectiveBatteryPowerW, 0.0)
        XCTAssertEqual(presentation.gridDirection, .balanced)
        XCTAssertEqual(presentation.batteryState, .idle)
    }

    // MARK: - Status semantics

    func testGridStatusSemanticsForSellingBuyingAndBalanced() {
        let selling = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: -350.0))
        XCTAssertEqual(selling.gridStatusLabel, "Şebekeye Satış")
        XCTAssertEqual(selling.gridDiagramStatusLabel, "Satış")
        XCTAssertEqual(selling.gridEmoji, "⚡️↗")
        XCTAssertEqual(selling.gridTint, .green)
        XCTAssertTrue(selling.isGridFlowActive)

        let buying = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 250.0))
        XCTAssertEqual(buying.gridStatusLabel, "Şebekeden Alış")
        XCTAssertEqual(buying.gridDiagramStatusLabel, "Alış")
        XCTAssertEqual(buying.gridEmoji, "⚡️↘")
        XCTAssertEqual(buying.gridTint, .blue)
        XCTAssertTrue(buying.isGridFlowActive)

        let balanced = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 0.0))
        XCTAssertEqual(balanced.gridStatusLabel, "Dengeli (0 W)")
        XCTAssertEqual(balanced.gridDiagramStatusLabel, "Dengeli (0 W)")
        XCTAssertEqual(balanced.gridEmoji, "⚡️")
        XCTAssertEqual(balanced.gridTint, .secondary)
        XCTAssertFalse(balanced.isGridFlowActive)
    }

    func testBatteryStatusSemanticsForChargingDischargingAndIdle() {
        let charging = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: -250.0))
        XCTAssertEqual(charging.batteryStatusLabel, "Şarj Ediliyor")
        XCTAssertEqual(charging.batteryDiagramStatusLabel, "Şarj")
        XCTAssertEqual(charging.batteryEmoji, "⚡️🔋")
        XCTAssertEqual(charging.batteryTint, .green)
        XCTAssertEqual(charging.batteryStatusIconName, "arrow.down.forward")
        XCTAssertEqual(charging.batteryDiagramIconName, "battery.100percent.bolt")
        XCTAssertTrue(charging.isBatteryFlowActive)

        let discharging = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: 250.0))
        XCTAssertEqual(discharging.batteryStatusLabel, "Deşarj Oluyor")
        XCTAssertEqual(discharging.batteryDiagramStatusLabel, "Deşarj")
        XCTAssertEqual(discharging.batteryEmoji, "🔋")
        XCTAssertEqual(discharging.batteryTint, .orange)
        XCTAssertEqual(discharging.batteryStatusIconName, "arrow.up.forward")
        XCTAssertEqual(discharging.batteryDiagramIconName, "battery.75percent")
        XCTAssertTrue(discharging.isBatteryFlowActive)

        let idle = PowerFlowPresentation(snapshot: makeSnapshot(batteryPowerW: 0.0))
        XCTAssertEqual(idle.batteryStatusLabel, "Durağan (0 W)")
        XCTAssertEqual(idle.batteryDiagramStatusLabel, "Beklemede")
        XCTAssertEqual(idle.batteryEmoji, "🔋")
        XCTAssertEqual(idle.batteryTint, .secondary)
        XCTAssertEqual(idle.batteryStatusIconName, "pause.fill")
        XCTAssertEqual(idle.batteryDiagramIconName, "battery.75percent")
        XCTAssertFalse(idle.isBatteryFlowActive)
    }

    // MARK: - Menu bar label text

    func testMenuBarLabelTextMatchesLegacyTemplatesForAllModes() {
        let sellingCharging = PowerFlowPresentation(
            snapshot: makeSnapshot(wirePowerW: -2_700.0, batteryPowerW: -300.0)
        )
        XCTAssertEqual(
            sellingCharging.menuBarLabelText(
                mode: .solarAndBattery,
                solar: "2.4 kW",
                soc: "%85",
                home: "650 W",
                grid: "2.7 kW"
            ),
            "☀️ 2.4 kW  ⚡️🔋 %85"
        )
        XCTAssertEqual(
            sellingCharging.menuBarLabelText(
                mode: .solarOnly,
                solar: "2.4 kW",
                soc: "%85",
                home: "650 W",
                grid: "2.7 kW"
            ),
            "☀️ 2.4 kW"
        )
        XCTAssertEqual(
            sellingCharging.menuBarLabelText(
                mode: .fullSummary,
                solar: "2.4 kW",
                soc: "%85",
                home: "650 W",
                grid: "2.7 kW"
            ),
            "☀️ 2.4 kW  ⚡️🔋 %85  🏠 650 W  ⚡️↗ 2.7 kW"
        )
        XCTAssertEqual(
            sellingCharging.menuBarLabelText(
                mode: .iconOnly,
                solar: "2.4 kW",
                soc: "%85",
                home: "650 W",
                grid: "2.7 kW"
            ),
            "☀️"
        )

        let buyingIdle = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 500.0, batteryPowerW: 0.0))
        XCTAssertEqual(
            buyingIdle.menuBarLabelText(
                mode: .fullSummary,
                solar: "--",
                soc: "--%",
                home: "--",
                grid: "500 W"
            ),
            "☀️ --  🔋 --%  🏠 --  ⚡️↘ 500 W"
        )

        let balancedIdle = PowerFlowPresentation(snapshot: makeSnapshot(wirePowerW: 0.0))
        XCTAssertEqual(
            balancedIdle.menuBarLabelText(
                mode: .fullSummary,
                solar: "--",
                soc: "--%",
                home: "--",
                grid: "0 W"
            ),
            "☀️ --  🔋 --%  🏠 --  ⚡️ 0 W"
        )

        let nilSnapshot = PowerFlowPresentation(snapshot: nil)
        XCTAssertEqual(
            nilSnapshot.menuBarLabelText(
                mode: .fullSummary,
                solar: "2.5 kW",
                soc: "%85",
                home: "650 W",
                grid: "0 W"
            ),
            "☀️ 2.5 kW  🔋 %85  🏠 650 W  ⚡️ 0 W"
        )
    }

    // MARK: - Consistency with StationSnapshot helpers

    func testPresentationMatchesDelegatingStationSnapshotHelpers() {
        for wirePowerW in [-500.0, -150.0, -149.99, 0.0, 149.99, 150.0, 500.0] {
            let snapshot = makeSnapshot(wirePowerW: wirePowerW)
            let presentation = PowerFlowPresentation(snapshot: snapshot)
            XCTAssertEqual(presentation.effectiveGridPowerW, snapshot.effectiveGridPower())
            XCTAssertEqual(presentation.isSellingToGrid, snapshot.isSellingToGrid)
            XCTAssertEqual(presentation.isBuyingFromGrid, snapshot.isBuyingFromGrid)
        }

        for batteryPowerW in [-500.0, -200.0, -199.99, 0.0, 199.99, 200.0, 500.0] {
            let snapshot = makeSnapshot(batteryPowerW: batteryPowerW)
            let presentation = PowerFlowPresentation(snapshot: snapshot)
            XCTAssertEqual(presentation.effectiveBatteryPowerW, snapshot.effectiveBatteryPower())
            XCTAssertEqual(presentation.isCharging, snapshot.isCharging)
            XCTAssertEqual(presentation.isDischarging, snapshot.isDischarging)
        }

        let charging = makeSnapshot(chargePowerW: 250.0)
        XCTAssertEqual(PowerFlowPresentation(snapshot: charging).isCharging, charging.isCharging)
        let discharging = makeSnapshot(dischargePowerW: 250.0)
        XCTAssertEqual(PowerFlowPresentation(snapshot: discharging).isDischarging, discharging.isDischarging)
    }
}
