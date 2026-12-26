import Foundation
import SwiftUI
import Combine

@MainActor
public final class AppState: ObservableObject {
    // MARK: - Published Properties

    @Published public var isLoggedIn: Bool = false
    @Published public var credentials: Credentials = Credentials(appId: "", appSecret: "", emailOrUsername: "", password: "")
    @Published public var stations: [StationItem] = []
    @Published public var snapshot: StationSnapshot? = nil
    @Published public var stationSnapshots: [Int64: StationSnapshot] = [:]
    @Published public var isLoading: Bool = false
    @Published public var errorMessage: String? = nil
    @Published public var loginItemErrorMessage: String? = nil
    @Published public var needsStationSelection: Bool = false
    @Published public var config: AppConfig

    public var selectedStationId: Int64? {
        get { config.selectedStationId }
        set {
            config.selectedStationId = newValue
            config.save()
        }
    }

    public var selectedStationName: String {
        get { config.selectedStationName }
        set {
            config.selectedStationName = newValue
            config.save()
        }
    }

    public var refreshInterval: TimeInterval {
        get { config.refreshInterval }
        set { setRefreshInterval(newValue) }
    }

    public var menuBarDisplayMode: MenuBarDisplayMode {
        get { config.menuBarDisplayMode }
        set { setMenuBarDisplayMode(newValue) }
    }

    public var gridImportThresholdW: Double {
        get { config.gridImportThresholdW }
        set { setGridImportThreshold(newValue) }
    }

    public var gridExportThresholdW: Double {
        get { config.gridExportThresholdW }
        set { setGridExportThreshold(newValue) }
    }

    public var batteryChargeThresholdW: Double {
        get { config.batteryChargeThresholdW }
        set { setBatteryChargeThreshold(newValue) }
    }

    public var batteryDischargeThresholdW: Double {
        get { config.batteryDischargeThresholdW }
        set { setBatteryDischargeThreshold(newValue) }
    }

    public var selectedDataCenter: DeyeDataCenter {
        get { config.selectedDataCenter }
        set { setDataCenter(newValue) }
    }

    public var showMainWindowOnLaunch: Bool {
        get { config.showMainWindowOnLaunch }
        set { setShowMainWindowOnLaunch(newValue) }
    }

    public var showInDock: Bool {
        get { config.showInDock }
        set { setShowInDock(newValue) }
    }

    public var openAtLogin: Bool {
        get { config.openAtLogin }
        set { setOpenAtLogin(newValue) }
    }

    // MARK: - Private State

    private var refreshTimer: AnyCancellable?
    private let api: DeyeAPIClient
    private let userDefaults: UserDefaults
    private let credentialStore: CredentialStore
    private let tokenCoordinator: TokenCoordinator

    // Keys for UserDefaults
    private enum Keys {
        static let cachedSnapshot = "deye_cached_snapshot"
        static let cachedStations = "deye_cached_stations"
    }

    // MARK: - Initializer

    public init(
        api: DeyeAPIClient = DeyeAPI.shared,
        credentialStore: CredentialStore = .shared,
        userDefaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.api = api
        self.credentialStore = credentialStore
        self.userDefaults = userDefaults
        self.tokenCoordinator = TokenCoordinator(
            api: api,
            credentialStore: credentialStore,
            defaults: userDefaults,
            now: now
        )
        config = AppConfig.load()
        syncOpenAtLoginFromSystem()
        loadStoredConfiguration()
        setupTimer()

        if isLoggedIn {
            Task {
                await refresh()
            }
        }
    }

    // MARK: - Persistence & Setup

    private func loadStoredConfiguration() {
        do {
            try credentialStore.migrateLegacyValuesIfNeeded()
        } catch {
            self.errorMessage = "Kayıtlı kimlik bilgileri Keychain'e taşınamadı: \(error.localizedDescription)"
        }

        do {
            let savedSecret = try credentialStore.get(.appSecret) ?? ""
            let savedPassword = try credentialStore.get(.password) ?? ""
            try tokenCoordinator.restoreFromStorage()
            self.credentials = Credentials(
                appId: config.appId,
                appSecret: savedSecret,
                emailOrUsername: config.emailOrUsername,
                password: savedPassword
            )
        } catch {
            tokenCoordinator.reset()
            self.credentials = Credentials(
                appId: config.appId,
                appSecret: "",
                emailOrUsername: config.emailOrUsername,
                password: ""
            )
            if let keychainError = error as? KeychainError, keychainError.isAuthorizationFailure {
                self.errorMessage = "Kayıtlı kimlik bilgileri bu uygulama sürümünde okunamadı; lütfen tekrar giriş yapın."
            } else {
                self.errorMessage = "Kayıtlı kimlik bilgileri okunamadı: \(error.localizedDescription)"
            }
        }

        if let data = userDefaults.data(forKey: Keys.cachedStations),
           let cachedStations = try? JSONDecoder().decode([StationItem].self, from: data) {
            self.stations = cachedStations
        }

        if let data = userDefaults.data(forKey: Keys.cachedSnapshot),
           let cached = try? JSONDecoder().decode(StationSnapshot.self, from: data) {
            self.snapshot = cached
            if let id = selectedStationId {
                self.stationSnapshots[id] = cached
            }
        }

        let center = config.selectedDataCenter
        let api = self.api
        Task {
            await api.setDataCenter(center)
        }

        self.isLoggedIn = credentials.isValid
    }

    public func saveCredentials(_ newCredentials: Credentials) throws {
        self.credentials = newCredentials
        config.appId = newCredentials.appId
        config.emailOrUsername = newCredentials.emailOrUsername
        config.save()
        try credentialStore.save(newCredentials.appSecret, for: .appSecret)
        try credentialStore.save(newCredentials.password, for: .password)
        self.isLoggedIn = newCredentials.isValid
    }

    public func setRefreshInterval(_ interval: TimeInterval) {
        config.refreshInterval = interval
        config.save()
        setupTimer()
    }

    public func setMenuBarDisplayMode(_ mode: MenuBarDisplayMode) {
        config.menuBarDisplayMode = mode
        config.save()
    }

    public func setGridImportThreshold(_ value: Double) {
        config.gridImportThresholdW = max(0, value)
        config.save()
    }

    public func setGridExportThreshold(_ value: Double) {
        config.gridExportThresholdW = max(0, value)
        config.save()
    }

    public func setBatteryChargeThreshold(_ value: Double) {
        config.batteryChargeThresholdW = max(0, value)
        config.save()
    }

    public func setBatteryDischargeThreshold(_ value: Double) {
        config.batteryDischargeThresholdW = max(0, value)
        config.save()
    }

    public func setDataCenter(_ dataCenter: DeyeDataCenter) {
        config.selectedDataCenter = dataCenter
        config.save()
        let api = self.api
        Task {
            await api.setDataCenter(dataCenter)
        }
    }

    public func setShowMainWindowOnLaunch(_ value: Bool) {
        config.showMainWindowOnLaunch = value
        config.save()
    }

    public func setShowInDock(_ value: Bool) {
        config.showInDock = value
        config.save()
        LaunchIntegration.applyDockVisibility(showInDock: value)
    }

    public func setOpenAtLogin(_ value: Bool) {
        do {
            try LaunchIntegration.setOpenAtLogin(value)
            config.openAtLogin = LaunchIntegration.isOpenAtLoginEnabled
            config.save()
            loginItemErrorMessage = nil
        } catch {
            loginItemErrorMessage = error.localizedDescription
            config.openAtLogin = LaunchIntegration.isOpenAtLoginEnabled
            objectWillChange.send()
        }
    }

    /// Prefer live `SMAppService` status when it differs from the stored preference
    /// (e.g. user changed Login Items in System Settings).
    private func syncOpenAtLoginFromSystem() {
        let systemEnabled = LaunchIntegration.isOpenAtLoginEnabled
        if config.openAtLogin != systemEnabled {
            config.openAtLogin = systemEnabled
            config.save()
        }
    }

    private func setupTimer() {
        refreshTimer?.cancel()
        refreshTimer = Timer.publish(every: refreshInterval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self = self, self.isLoggedIn, !self.isLoading else { return }
                Task {
                    await self.refresh()
                }
            }
    }

    // MARK: - Actions

    public func login(dataCenter: DeyeDataCenter? = nil) async {
        guard credentials.isValid else {
            self.errorMessage = "Lütfen tüm kimlik bilgilerini eksiksiz doldurun."
            return
        }

        let targetCenter = dataCenter ?? self.selectedDataCenter

        self.isLoading = true
        self.errorMessage = nil

        do {
            let token = try await api.fetchToken(
                appId: credentials.appId,
                appSecret: credentials.appSecret,
                emailOrUsername: credentials.emailOrUsername,
                rawPassword: credentials.password,
                targetBaseURL: targetCenter.resolvedURL
            )
            self.setDataCenter(targetCenter)
            do {
                try tokenCoordinator.adopt(token)
                try saveCredentials(credentials)
            } catch {
                tokenCoordinator.reset()
                self.errorMessage = "Kimlik bilgileri Keychain'e kaydedilemedi: \(error.localizedDescription)"
                self.isLoading = false
                return
            }
            self.isLoggedIn = true

            await refresh()
        } catch {
            self.errorMessage = error.localizedDescription
        }

        self.isLoading = false
    }

    public func logout() {
        self.isLoggedIn = false
        tokenCoordinator.reset()
        self.snapshot = nil
        self.stations = []
        self.stationSnapshots = [:]
        self.errorMessage = nil

        do {
            try credentialStore.clearAll()
        } catch {
            self.errorMessage = "Kimlik bilgileri temizlenemedi: \(error.localizedDescription)"
        }
        config.clearAccount()
        userDefaults.removeObject(forKey: Keys.cachedSnapshot)
        userDefaults.removeObject(forKey: Keys.cachedStations)

        self.credentials = Credentials(appId: "", appSecret: "", emailOrUsername: "", password: "")
    }

    public func selectStation(_ station: StationItem) async {
        guard let id = station.resolvedId else { return }
        config.selectedStationId = id
        config.selectedStationName = station.displayName
        config.save()
        self.needsStationSelection = false

        if let cached = stationSnapshots[id] {
            self.snapshot = cached
        }

        await refresh()
    }

    public func refresh() async {
        guard isLoggedIn else { return }
        self.isLoading = true
        self.errorMessage = nil

        let credentials = self.credentials
        let targetBaseURL = selectedDataCenter.resolvedURL
        let api = self.api

        do {
            // Always fetch stations list so we know all available stations in account
            let fetchedStations = try await tokenCoordinator.performAuthenticated(
                credentials: credentials,
                targetBaseURL: targetBaseURL
            ) { token in
                try await api.listStations(token: token)
            }
            self.stations = fetchedStations
            if let encoded = try? JSONEncoder().encode(fetchedStations) {
                userDefaults.set(encoded, forKey: Keys.cachedStations)
            }

            if fetchedStations.isEmpty {
                throw DeyeAPIError.serverError("Hesaba bağlı istasyon bulunamadı")
            }

            if selectedStationId == nil || !fetchedStations.contains(where: { $0.resolvedId == selectedStationId }) {
                if let first = fetchedStations.first, let firstId = first.resolvedId {
                    config.selectedStationId = firstId
                    config.selectedStationName = first.displayName
                    config.save()
                }
            }

            guard let stationId = selectedStationId else {
                self.needsStationSelection = true
                self.isLoading = false
                return
            }

            // Fetching telemetry refreshes the token once and retries on 401
            let latest = try await tokenCoordinator.performAuthenticated(
                credentials: credentials,
                targetBaseURL: targetBaseURL
            ) { token in
                try await api.fetchStationLatest(token: token, stationId: stationId)
            }

            let normalizedLastUpdate = DeyeAPI.normalizeEpoch(latest.lastUpdateTime)
            let newSnapshot = StationSnapshot(
                stationId: stationId,
                stationName: selectedStationName.isEmpty ? "Deye" : selectedStationName,
                generationPowerW: latest.generationPower,
                consumptionPowerW: latest.consumptionPower,
                wirePowerW: latest.wirePower ?? latest.gridPower,
                batteryPowerW: latest.batteryPower,
                batterySocPercent: latest.batterySOC,
                chargePowerW: latest.chargePower,
                dischargePowerW: latest.dischargePower,
                lastUpdateEpochMs: normalizedLastUpdate,
                fetchedAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000),
                errorMessage: nil
            )

            self.snapshot = newSnapshot
            self.stationSnapshots[stationId] = newSnapshot

            // Cache snapshot for offline or fast startup
            if let encoded = try? JSONEncoder().encode(newSnapshot) {
                userDefaults.set(encoded, forKey: Keys.cachedSnapshot)
            }
        } catch let error as SessionAuthError {
            self.errorMessage = error.localizedDescription
            self.isLoggedIn = false
            self.needsStationSelection = false
        } catch {
            self.errorMessage = error.localizedDescription
        }

        self.isLoading = false
    }
}
