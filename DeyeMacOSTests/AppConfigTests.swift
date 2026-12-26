import Darwin
import XCTest

final class AppConfigTests: XCTestCase {
    private let suiteName = "com.deye.DeyeMacOSTests.AppConfig"
    private var defaults: UserDefaults!
    private var lockFD: Int32 = -1

    override func setUpWithError() throws {
        try super.setUpWithError()

        let lockPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/\(suiteName).lock")
            .path
        let fd = open(lockPath, O_CREAT | O_RDWR, mode_t(S_IRUSR | S_IWUSR))
        guard fd >= 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errno),
                userInfo: [NSFilePathErrorKey: lockPath]
            )
        }
        guard flock(fd, LOCK_EX) == 0 else {
            let code = errno
            close(fd)
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(code),
                userInfo: [NSFilePathErrorKey: lockPath]
            )
        }
        lockFD = fd

        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        if defaults != nil {
            defaults.removePersistentDomain(forName: suiteName)
            defaults = nil
        }
        releaseLock()
        super.tearDown()
    }

    private func releaseLock() {
        guard lockFD >= 0 else { return }
        flock(lockFD, LOCK_UN)
        close(lockFD)
        lockFD = -1
    }

    private func customDataCenter() -> DeyeDataCenter {
        DeyeDataCenter(
            id: "custom",
            name: "Custom DC",
            apiURL: "https://api.example.com/v1.0",
            isCustom: true
        )
    }

    // MARK: - Defaults

    func testDefaultValues() {
        let config = AppConfig()

        XCTAssertEqual(config.appId, "")
        XCTAssertEqual(config.emailOrUsername, "")
        XCTAssertNil(config.selectedStationId)
        XCTAssertEqual(config.selectedStationName, "")
        XCTAssertEqual(config.selectedDataCenter, .europe)
        XCTAssertEqual(config.refreshInterval, 300)
        XCTAssertEqual(config.menuBarDisplayMode, .solarAndBattery)
        XCTAssertFalse(config.showMainWindowOnLaunch)
        XCTAssertFalse(config.showInDock)
        XCTAssertFalse(config.openAtLogin)
        XCTAssertEqual(config.gridImportThresholdW, 150.0)
        XCTAssertEqual(config.gridExportThresholdW, 150.0)
        XCTAssertEqual(config.batteryChargeThresholdW, 200.0)
        XCTAssertEqual(config.batteryDischargeThresholdW, 200.0)
    }

    func testLoadFromEmptyDefaultsReturnsDefaults() {
        XCTAssertEqual(AppConfig.load(defaults: defaults), AppConfig())
    }

    // MARK: - Save / load roundtrip

    func testSaveAndLoadRoundtrip() {
        var config = AppConfig()
        config.appId = "app-123"
        config.emailOrUsername = "user@example.com"
        config.selectedStationId = 9_876_543_210
        config.selectedStationName = "Çatı GES"
        config.selectedDataCenter = customDataCenter()
        config.refreshInterval = 120
        config.menuBarDisplayMode = .fullSummary
        config.showMainWindowOnLaunch = true
        config.showInDock = true
        config.openAtLogin = true
        config.gridImportThresholdW = 180
        config.gridExportThresholdW = 140
        config.batteryChargeThresholdW = 250
        config.batteryDischargeThresholdW = 220

        config.save(defaults: defaults)

        XCTAssertEqual(AppConfig.load(defaults: defaults), config)
    }

    func testSavingNilStationIdRemovesStoredStationId() {
        var config = AppConfig()
        config.selectedStationId = 42
        config.save(defaults: defaults)
        XCTAssertEqual(AppConfig.load(defaults: defaults).selectedStationId, 42)

        config.selectedStationId = nil
        config.save(defaults: defaults)

        XCTAssertNil(AppConfig.load(defaults: defaults).selectedStationId)
        XCTAssertNil(defaults.object(forKey: "deye_station_id"))
    }

    // MARK: - Legacy threshold migration

    func testLegacyPowerThresholdMigratesGridAndBatteryThresholds() {
        defaults.set(75.0, forKey: "deye_power_threshold_w")
        defaults.set(125.0, forKey: "deye_battery_power_threshold_w")

        let config = AppConfig.load(defaults: defaults)

        XCTAssertEqual(config.gridImportThresholdW, 75.0)
        XCTAssertEqual(config.gridExportThresholdW, 75.0)
        XCTAssertEqual(config.batteryChargeThresholdW, 125.0)
        XCTAssertEqual(config.batteryDischargeThresholdW, 125.0)
    }

    func testGridLegacyPowerThresholdTakesPrecedenceOverOlderLegacyKey() {
        defaults.set(60.0, forKey: "deye_power_threshold_w")
        defaults.set(80.0, forKey: "deye_grid_power_threshold_w")

        let config = AppConfig.load(defaults: defaults)

        XCTAssertEqual(config.gridImportThresholdW, 80.0)
        XCTAssertEqual(config.gridExportThresholdW, 80.0)
    }

    func testNewGridThresholdsOverrideLegacyValuesIndependently() {
        defaults.set(60.0, forKey: "deye_power_threshold_w")
        defaults.set(90.0, forKey: "deye_grid_import_threshold_w")
        defaults.set(110.0, forKey: "deye_grid_export_threshold_w")

        let config = AppConfig.load(defaults: defaults)

        XCTAssertEqual(config.gridImportThresholdW, 90.0)
        XCTAssertEqual(config.gridExportThresholdW, 110.0)
    }

    func testNewBatteryThresholdsOverrideLegacyValuesIndependently() {
        defaults.set(125.0, forKey: "deye_battery_power_threshold_w")
        defaults.set(333.0, forKey: "deye_battery_charge_threshold_w")

        let config = AppConfig.load(defaults: defaults)

        XCTAssertEqual(config.batteryChargeThresholdW, 333.0)
        XCTAssertEqual(config.batteryDischargeThresholdW, 125.0)
    }

    func testExplicitThresholdKeysLoadWithoutLegacyKeys() {
        defaults.set(111.0, forKey: "deye_grid_import_threshold_w")
        defaults.set(222.0, forKey: "deye_grid_export_threshold_w")
        defaults.set(333.0, forKey: "deye_battery_charge_threshold_w")
        defaults.set(444.0, forKey: "deye_battery_discharge_threshold_w")

        let config = AppConfig.load(defaults: defaults)

        XCTAssertEqual(config.gridImportThresholdW, 111.0)
        XCTAssertEqual(config.gridExportThresholdW, 222.0)
        XCTAssertEqual(config.batteryChargeThresholdW, 333.0)
        XCTAssertEqual(config.batteryDischargeThresholdW, 444.0)
    }

    // MARK: - Refresh interval validation

    func testRefreshIntervalBelowMinimumFallsBackToDefault() {
        for invalid in [0.0, -60.0, 10.0, 29.99] {
            defaults.set(invalid, forKey: "deye_refresh_interval")

            XCTAssertEqual(AppConfig.load(defaults: defaults).refreshInterval, 300, "interval \(invalid)")
        }
    }

    func testRefreshIntervalAtOrAboveMinimumIsLoaded() {
        defaults.set(30.0, forKey: "deye_refresh_interval")
        XCTAssertEqual(AppConfig.load(defaults: defaults).refreshInterval, 30.0)

        defaults.set(45.5, forKey: "deye_refresh_interval")
        XCTAssertEqual(AppConfig.load(defaults: defaults).refreshInterval, 45.5)

        defaults.set(900.0, forKey: "deye_refresh_interval")
        XCTAssertEqual(AppConfig.load(defaults: defaults).refreshInterval, 900.0)
    }

    func testInvalidSavedRefreshIntervalFallsBackToDefaultOnLoad() {
        var config = AppConfig()
        config.refreshInterval = 10
        config.save(defaults: defaults)

        XCTAssertEqual(AppConfig.load(defaults: defaults).refreshInterval, 300)
    }

    func testInvalidMenuBarDisplayModeFallsBackToDefault() {
        defaults.set("unknown_mode", forKey: "deye_menubar_display_mode")

        XCTAssertEqual(AppConfig.load(defaults: defaults).menuBarDisplayMode, .solarAndBattery)
    }

    // MARK: - Data center fallback

    func testMissingDataCenterFallsBackToEurope() {
        XCTAssertEqual(AppConfig.load(defaults: defaults).selectedDataCenter, .europe)
    }

    func testCorruptDataCenterDataFallsBackToEurope() {
        defaults.set(Data("not-json".utf8), forKey: "deye_selected_datacenter")

        XCTAssertEqual(AppConfig.load(defaults: defaults).selectedDataCenter, .europe)
    }

    func testSavedCustomDataCenterRoundtrips() {
        var config = AppConfig()
        let custom = customDataCenter()
        config.selectedDataCenter = custom
        config.save(defaults: defaults)

        let loaded = AppConfig.load(defaults: defaults)

        XCTAssertEqual(loaded.selectedDataCenter, custom)
        XCTAssertEqual(loaded.selectedDataCenter.apiURL, "https://api.example.com/v1.0/")
        XCTAssertTrue(loaded.selectedDataCenter.isCustom)
    }

    // MARK: - Stored data center validation

    private func storedDataCenterJSON(apiURL: String, isCustom: Bool = true) -> Data {
        let json = "{\"id\":\"custom\",\"name\":\"Eski Sunucu\",\"apiURL\":\"\(apiURL)\",\"isCustom\":\(isCustom ? "true" : "false")}"
        return Data(json.utf8)
    }

    func testMissingDataCenterReportsNoNoticeOrRepair() {
        let result = AppConfig.loadDetailed(defaults: defaults)

        XCTAssertEqual(result.config.selectedDataCenter, .europe)
        XCTAssertNil(result.dataCenterFallbackNotice)
        XCTAssertFalse(result.didRepairStoredDataCenter)
    }

    func testInvalidStoredCustomDataCenterFallsBackToEuropeWithNotice() {
        let invalidURLs = [
            "http://insecure.example.com/v1.0/",
            "https://",
            "https://api.example.com",
            "https://user:pass@api.example.com/v1.0/",
            "https://api.example.com/v1.0/?token=abc"
        ]

        for invalidURL in invalidURLs {
            defaults.set(storedDataCenterJSON(apiURL: invalidURL), forKey: "deye_selected_datacenter")

            let result = AppConfig.loadDetailed(defaults: defaults)

            XCTAssertEqual(result.config.selectedDataCenter, .europe, "input: \(invalidURL)")
            XCTAssertEqual(result.dataCenterFallbackNotice, AppConfig.invalidDataCenterNotice, "input: \(invalidURL)")
            XCTAssertTrue(result.dataCenterFallbackNotice?.contains(DeyeDataCenter.europe.name) == true)
            XCTAssertTrue(result.didRepairStoredDataCenter, "input: \(invalidURL)")
            XCTAssertEqual(AppConfig.load(defaults: defaults).selectedDataCenter, .europe)
        }
    }

    func testCorruptStoredDataCenterReportsFallbackNotice() {
        defaults.set(Data("not-json".utf8), forKey: "deye_selected_datacenter")

        let result = AppConfig.loadDetailed(defaults: defaults)

        XCTAssertEqual(result.config.selectedDataCenter, .europe)
        XCTAssertEqual(result.dataCenterFallbackNotice, AppConfig.invalidDataCenterNotice)
        XCTAssertTrue(result.didRepairStoredDataCenter)
    }

    func testValidStoredCustomDataCenterReportsNoNoticeOrRepair() {
        var config = AppConfig()
        config.selectedDataCenter = customDataCenter()
        config.save(defaults: defaults)

        let result = AppConfig.loadDetailed(defaults: defaults)

        XCTAssertEqual(result.config.selectedDataCenter, customDataCenter())
        XCTAssertNil(result.dataCenterFallbackNotice)
        XCTAssertFalse(result.didRepairStoredDataCenter)
    }

    func testStoredCustomDataCenterWithUnnormalizedURLIsNormalizedOnLoad() {
        defaults.set(
            storedDataCenterJSON(apiURL: "HTTPS://API.Example.com/v1.0"),
            forKey: "deye_selected_datacenter"
        )

        let result = AppConfig.loadDetailed(defaults: defaults)

        XCTAssertEqual(result.config.selectedDataCenter.apiURL, "https://api.example.com/v1.0/")
        XCTAssertEqual(result.config.selectedDataCenter.id, "custom")
        XCTAssertTrue(result.config.selectedDataCenter.isCustom)
        XCTAssertNil(result.dataCenterFallbackNotice)
        XCTAssertTrue(result.didRepairStoredDataCenter)
    }

    // MARK: - clearAccount

    func testClearAccountClearsAccountFieldsAndKeepsOtherSettings() {
        var config = AppConfig()
        config.appId = "app-123"
        config.emailOrUsername = "user@example.com"
        config.selectedStationId = 42
        config.selectedStationName = "Roof"
        config.selectedDataCenter = customDataCenter()
        config.refreshInterval = 120
        config.menuBarDisplayMode = .fullSummary
        config.gridImportThresholdW = 180
        config.save(defaults: defaults)

        var loaded = AppConfig.load(defaults: defaults)
        loaded.clearAccount(defaults: defaults)

        XCTAssertEqual(loaded.appId, "")
        XCTAssertEqual(loaded.emailOrUsername, "")
        XCTAssertNil(loaded.selectedStationId)
        XCTAssertEqual(loaded.selectedStationName, "")
        XCTAssertEqual(loaded.selectedDataCenter, customDataCenter())
        XCTAssertEqual(loaded.refreshInterval, 120)
        XCTAssertEqual(loaded.menuBarDisplayMode, .fullSummary)
        XCTAssertEqual(loaded.gridImportThresholdW, 180)
        XCTAssertNil(defaults.object(forKey: "deye_app_id"))
        XCTAssertNil(defaults.object(forKey: "deye_email_or_username"))
        XCTAssertNil(defaults.object(forKey: "deye_station_id"))
        XCTAssertNil(defaults.object(forKey: "deye_station_name"))

        let reloaded = AppConfig.load(defaults: defaults)
        XCTAssertEqual(reloaded.appId, "")
        XCTAssertEqual(reloaded.emailOrUsername, "")
        XCTAssertNil(reloaded.selectedStationId)
        XCTAssertEqual(reloaded.selectedStationName, "")
        XCTAssertEqual(reloaded.selectedDataCenter, customDataCenter())
        XCTAssertEqual(reloaded.refreshInterval, 120)
        XCTAssertEqual(reloaded.gridImportThresholdW, 180)
    }
}
