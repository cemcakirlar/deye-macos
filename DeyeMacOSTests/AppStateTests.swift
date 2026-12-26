import Darwin
import XCTest

private func makeAppStateSampleLatest() -> StationLatestResponse {
    StationLatestResponse(
        success: true,
        code: "1000000",
        msg: "success",
        generationPower: 1_200,
        consumptionPower: 800,
        wirePower: 100,
        gridPower: nil,
        batteryPower: 300,
        batterySOC: 76,
        chargePower: nil,
        dischargePower: 300,
        lastUpdateTime: 1_700_000_000
    )
}

final class AppStateTests: XCTestCase {
    // MARK: - Fakes

    private final class InMemoryKeychainClient: KeychainClient, @unchecked Sendable {
        private(set) var items: [String: String] = [:]

        func read(service: String, account: String) throws -> String? {
            items[key(service: service, account: account)]
        }

        func save(service: String, account: String, value: String) throws {
            items[key(service: service, account: account)] = value
        }

        func delete(service: String, account: String) throws {
            items.removeValue(forKey: key(service: service, account: account))
        }

        func value(service: String, account: String) -> String? {
            items[key(service: service, account: account)]
        }

        private func key(service: String, account: String) -> String {
            service + "\u{0}" + account
        }
    }

    private final class TestClock {
        var now: Date

        init(_ now: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
            self.now = now
        }

        func advance(_ seconds: TimeInterval) {
            now = now.addingTimeInterval(seconds)
        }
    }

    private actor MockDeyeAPI: DeyeAPIClient {
        private var tokenResponses: [Result<AccessToken, Error>] = []
        private var listResponses: [Result<[StationItem], Error>] = []
        private var latestResponses: [Result<StationLatestResponse, Error>] = []

        private(set) var fetchTokenCallCount = 0
        private(set) var fetchTokenTargets: [URL?] = []
        private(set) var dataCenterCalls: [DeyeDataCenter] = []
        private(set) var listTokens: [String] = []
        private(set) var latestTokens: [String] = []

        private var holdNextList = false
        private var holdNextLatest = false
        private var heldList: [CheckedContinuation<Result<[StationItem], Error>, Never>] = []
        private var heldLatest: [CheckedContinuation<Result<StationLatestResponse, Error>, Never>] = []
        private var listWaiters: [CheckedContinuation<Void, Never>] = []
        private var latestWaiters: [CheckedContinuation<Void, Never>] = []

        func enqueueToken(_ result: Result<AccessToken, Error>) {
            tokenResponses.append(result)
        }

        func enqueueList(_ result: Result<[StationItem], Error>) {
            listResponses.append(result)
        }

        func enqueueLatest(_ result: Result<StationLatestResponse, Error>) {
            latestResponses.append(result)
        }

        func setHoldNextList(_ hold: Bool) {
            holdNextList = hold
        }

        func setHoldNextLatest(_ hold: Bool) {
            holdNextLatest = hold
        }

        func waitForHeldListRequest() async {
            if !heldList.isEmpty { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                listWaiters.append(continuation)
            }
        }

        func resumeHeldList(with result: Result<[StationItem], Error>) {
            precondition(!heldList.isEmpty, "No held list request to resume")
            let continuation = heldList.removeFirst()
            continuation.resume(returning: result)
        }

        func waitForHeldLatestRequest() async {
            if !heldLatest.isEmpty { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                latestWaiters.append(continuation)
            }
        }

        func resumeHeldLatest(with result: Result<StationLatestResponse, Error>) {
            precondition(!heldLatest.isEmpty, "No held latest request to resume")
            let continuation = heldLatest.removeFirst()
            continuation.resume(returning: result)
        }

        func setDataCenter(_ dataCenter: DeyeDataCenter) async throws {
            dataCenterCalls.append(dataCenter)
        }

        func fetchToken(
            appId: String,
            appSecret: String,
            emailOrUsername: String,
            rawPassword: String,
            targetBaseURL: URL?
        ) async throws -> AccessToken {
            fetchTokenCallCount += 1
            fetchTokenTargets.append(targetBaseURL)
            if tokenResponses.isEmpty {
                return AccessToken(value: "fresh-token-\(fetchTokenCallCount)", expiresIn: 3_600)
            }
            return try tokenResponses.removeFirst().get()
        }

        func listStations(token: String) async throws -> [StationItem] {
            listTokens.append(token)
            if holdNextList {
                holdNextList = false
                let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<[StationItem], Error>, Never>) in
                    heldList.append(continuation)
                    let waiters = listWaiters
                    listWaiters.removeAll()
                    for waiter in waiters {
                        waiter.resume()
                    }
                }
                return try result.get()
            }
            guard !listResponses.isEmpty else { return [] }
            return try listResponses.removeFirst().get()
        }

        func fetchStationLatest(token: String, stationId: Int64) async throws -> StationLatestResponse {
            latestTokens.append(token)
            if holdNextLatest {
                holdNextLatest = false
                let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<StationLatestResponse, Error>, Never>) in
                    heldLatest.append(continuation)
                    let waiters = latestWaiters
                    latestWaiters.removeAll()
                    for waiter in waiters {
                        waiter.resume()
                    }
                }
                return try result.get()
            }
            guard !latestResponses.isEmpty else { return makeAppStateSampleLatest() }
            return try latestResponses.removeFirst().get()
        }
    }

    private struct SUT {
        let api: MockDeyeAPI
        let keychain: InMemoryKeychainClient
        let store: CredentialStore
        let clock: TestClock
        let appState: AppState
    }

    // MARK: - Fixtures

    private let userDefaultsSuite = "com.deye.DeyeMacOSTests.AppState.session"
    private let configDefaultsSuite = "com.deye.DeyeMacOSTests.AppState.config"
    private let lockSuite = "com.deye.DeyeMacOSTests.AppState"
    private var defaults: UserDefaults!
    private var configDefaults: UserDefaults!
    private var lockFD: Int32 = -1

    override func setUpWithError() throws {
        try super.setUpWithError()

        let lockPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/\(lockSuite).lock")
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

        defaults = UserDefaults(suiteName: userDefaultsSuite)
        defaults.removePersistentDomain(forName: userDefaultsSuite)
        configDefaults = UserDefaults(suiteName: configDefaultsSuite)
        configDefaults.removePersistentDomain(forName: configDefaultsSuite)
    }

    override func tearDown() {
        if defaults != nil {
            defaults.removePersistentDomain(forName: userDefaultsSuite)
            defaults = nil
        }
        if configDefaults != nil {
            configDefaults.removePersistentDomain(forName: configDefaultsSuite)
            configDefaults = nil
        }
        if lockFD >= 0 {
            flock(lockFD, LOCK_UN)
            close(lockFD)
            lockFD = -1
        }
        super.tearDown()
    }

    private func makeCredentials() -> Credentials {
        Credentials(
            appId: "app-id",
            appSecret: "app-secret",
            emailOrUsername: "user@example.com",
            password: "password"
        )
    }

    private func makeStation(id: Int64, name: String) -> StationItem {
        StationItem(id: nil, stationId: id, name: name)
    }

    @MainActor
    private func makeSUT() -> SUT {
        let api = MockDeyeAPI()
        let keychain = InMemoryKeychainClient()
        let store = CredentialStore(keychain: keychain, defaults: defaults)
        let clock = TestClock()
        let appState = AppState(
            api: api,
            credentialStore: store,
            userDefaults: defaults,
            configDefaults: configDefaults,
            loginItemEnabled: { false },
            now: { clock.now }
        )
        return SUT(api: api, keychain: keychain, store: store, clock: clock, appState: appState)
    }

    @MainActor
    private func loginSession(
        _ sut: SUT,
        token: String = "token-1",
        stations: [StationItem]
    ) async {
        sut.appState.credentials = makeCredentials()
        await sut.api.enqueueToken(.success(AccessToken(value: token, expiresIn: 3_600)))
        await sut.api.enqueueList(.success(stations))
        await sut.api.enqueueLatest(.success(makeAppStateSampleLatest()))
        await sut.appState.login(dataCenter: .europe)
    }

    // MARK: - Logout while a refresh is in flight

    @MainActor
    func testLogoutDuringInFlightListRefreshDiscardsStaleStations() async throws {
        let sut = makeSUT()
        await loginSession(sut, stations: [makeStation(id: 42, name: "Roof")])
        await sut.api.setHoldNextList(true)

        let refreshTask = Task { await sut.appState.refresh() }
        await sut.api.waitForHeldListRequest()
        sut.appState.logout()
        await sut.api.resumeHeldList(with: .success([makeStation(id: 99, name: "Stale")]))
        await refreshTask.value

        XCTAssertFalse(sut.appState.isLoggedIn)
        XCTAssertTrue(sut.appState.stations.isEmpty)
        XCTAssertNil(sut.appState.snapshot)
        XCTAssertFalse(sut.appState.isLoading)
        XCTAssertNil(sut.appState.errorMessage)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: "deye_cached_stations"))
        XCTAssertNil(defaults.object(forKey: "deye_cached_snapshot"))
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
    }

    @MainActor
    func testLogoutDuringInFlightUnauthorizedDoesNotRefreshTokenOrRestoreKeychain() async throws {
        let sut = makeSUT()
        await loginSession(sut, stations: [makeStation(id: 42, name: "Roof")])
        await sut.api.setHoldNextList(true)

        let refreshTask = Task { await sut.appState.refresh() }
        await sut.api.waitForHeldListRequest()
        sut.appState.logout()
        await sut.api.resumeHeldList(with: .failure(DeyeAPIError.unauthorized))
        await refreshTask.value

        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        let listTokens = await sut.api.listTokens
        XCTAssertEqual(listTokens.count, 2)
        XCTAssertFalse(sut.appState.isLoggedIn)
        XCTAssertTrue(sut.appState.stations.isEmpty)
        XCTAssertNil(sut.appState.snapshot)
        XCTAssertFalse(sut.appState.isLoading)
        XCTAssertNil(sut.appState.errorMessage)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    @MainActor
    func testLogoutDuringInFlightLatestDoesNotRefillSnapshot() async throws {
        let sut = makeSUT()
        let station = makeStation(id: 42, name: "Roof")
        await loginSession(sut, stations: [station])
        await sut.api.enqueueList(.success([station]))
        await sut.api.setHoldNextLatest(true)

        let refreshTask = Task { await sut.appState.refresh() }
        await sut.api.waitForHeldLatestRequest()
        sut.appState.logout()
        await sut.api.resumeHeldLatest(with: .success(makeAppStateSampleLatest()))
        await refreshTask.value

        XCTAssertFalse(sut.appState.isLoggedIn)
        XCTAssertTrue(sut.appState.stations.isEmpty)
        XCTAssertNil(sut.appState.snapshot)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: "deye_cached_snapshot"))
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
    }

    @MainActor
    func testNewLoginWhileOldRefreshInFlightKeepsNewSession() async throws {
        let sut = makeSUT()
        await loginSession(sut, token: "token-1", stations: [makeStation(id: 42, name: "Old")])
        await sut.api.setHoldNextList(true)

        let oldRefreshTask = Task { await sut.appState.refresh() }
        await sut.api.waitForHeldListRequest()
        sut.appState.logout()

        sut.appState.credentials = makeCredentials()
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))
        await sut.api.enqueueList(.success([makeStation(id: 77, name: "New")]))
        await sut.api.enqueueLatest(.success(makeAppStateSampleLatest()))
        await sut.appState.login(dataCenter: .europe)

        XCTAssertTrue(sut.appState.isLoggedIn)
        XCTAssertEqual(sut.appState.stations.map(\.resolvedId), [77])
        XCTAssertEqual(try sut.store.get(.accessToken), "token-2")
        let fetchCountAfterLogin = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCountAfterLogin, 2)

        await sut.api.resumeHeldList(with: .failure(DeyeAPIError.unauthorized))
        await oldRefreshTask.value

        XCTAssertTrue(sut.appState.isLoggedIn)
        XCTAssertEqual(sut.appState.stations.map(\.resolvedId), [77])
        XCTAssertNotNil(sut.appState.snapshot)
        XCTAssertNil(sut.appState.errorMessage)
        XCTAssertEqual(try sut.store.get(.accessToken), "token-2")
        let fetchCountAfterOldRefresh = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCountAfterOldRefresh, 2)
    }

    // MARK: - Data center validation and stored-invalid fallback

    @MainActor
    func testInvalidStoredCustomDataCenterFallsBackToEuropeWithNoticeAndPersistsRepair() {
        let invalidJSON = "{\"id\":\"custom\",\"name\":\"Eski Sunucu\",\"apiURL\":\"http://old.example.com/v1.0/\",\"isCustom\":true}"
        configDefaults.set(Data(invalidJSON.utf8), forKey: "deye_selected_datacenter")

        let sut = makeSUT()

        XCTAssertEqual(sut.appState.selectedDataCenter, .europe)
        XCTAssertEqual(sut.appState.dataCenterFallbackNotice, AppConfig.invalidDataCenterNotice)
        XCTAssertTrue(sut.appState.dataCenterFallbackNotice?.contains(DeyeDataCenter.europe.name) == true)
        XCTAssertNil(sut.appState.errorMessage)

        // The repaired fallback is persisted so the notice does not repeat on the next launch.
        let persisted = AppConfig.loadDetailed(defaults: configDefaults)
        XCTAssertEqual(persisted.config.selectedDataCenter, .europe)
        XCTAssertNil(persisted.dataCenterFallbackNotice)
        XCTAssertFalse(persisted.didRepairStoredDataCenter)

        let relaunched = makeSUT()
        XCTAssertNil(relaunched.appState.dataCenterFallbackNotice)
        XCTAssertEqual(relaunched.appState.selectedDataCenter, .europe)
    }

    @MainActor
    func testLoginWithCustomDataCenterNormalizesPersistsAndSurvivesLogout() async throws {
        let sut = makeSUT()
        sut.appState.credentials = makeCredentials()
        await sut.api.enqueueToken(.success(AccessToken(value: "token-1", expiresIn: 3_600)))
        await sut.api.enqueueList(.success([makeStation(id: 42, name: "Roof")]))
        await sut.api.enqueueLatest(.success(makeAppStateSampleLatest()))

        let expectedURL = URL(string: "https://api.example.com/v1.0/")!
        let custom = DeyeDataCenter(
            id: "custom",
            name: "Özel",
            apiURL: "HTTPS://API.Example.com/v1.0",
            isCustom: true
        )

        await sut.appState.login(dataCenter: custom)

        XCTAssertTrue(sut.appState.isLoggedIn)
        XCTAssertEqual(sut.appState.selectedDataCenter.apiURL, "https://api.example.com/v1.0/")
        XCTAssertEqual(sut.appState.selectedDataCenter.resolvedURL, expectedURL)
        XCTAssertEqual(AppConfig.load(defaults: configDefaults).selectedDataCenter.apiURL, "https://api.example.com/v1.0/")
        let targetsAfterFirstLogin = await sut.api.fetchTokenTargets
        XCTAssertEqual(targetsAfterFirstLogin, [expectedURL] as [URL?])

        sut.appState.logout()

        XCTAssertFalse(sut.appState.isLoggedIn)
        XCTAssertEqual(sut.appState.selectedDataCenter.apiURL, "https://api.example.com/v1.0/")
        XCTAssertEqual(sut.appState.selectedDataCenter.resolvedURL, expectedURL)
        XCTAssertEqual(AppConfig.load(defaults: configDefaults).selectedDataCenter.apiURL, "https://api.example.com/v1.0/")

        // Logging in again without an explicit center uses the stored custom center and its resolved URL.
        sut.appState.credentials = makeCredentials()
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))
        await sut.api.enqueueList(.success([makeStation(id: 42, name: "Roof")]))
        await sut.api.enqueueLatest(.success(makeAppStateSampleLatest()))
        await sut.appState.login()

        XCTAssertTrue(sut.appState.isLoggedIn)
        XCTAssertEqual(sut.appState.selectedDataCenter.apiURL, "https://api.example.com/v1.0/")
        let targetsAfterSecondLogin = await sut.api.fetchTokenTargets
        XCTAssertEqual(targetsAfterSecondLogin, [expectedURL, expectedURL] as [URL?])
    }

    @MainActor
    func testLoginWithInvalidDataCenterFailsBeforeNetworkAndKeepsSelectedCenter() async {
        let sut = makeSUT()
        sut.appState.credentials = makeCredentials()
        let invalid = DeyeDataCenter(
            id: "custom",
            name: "HTTP",
            apiURL: "http://insecure.example.com/v1.0/",
            isCustom: true
        )

        await sut.appState.login(dataCenter: invalid)

        let callCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(callCount, 0)
        XCTAssertFalse(sut.appState.isLoggedIn)
        XCTAssertEqual(sut.appState.errorMessage, DeyeDataCenterValidationError.unsupportedScheme.localizedDescription)
        XCTAssertEqual(sut.appState.selectedDataCenter, .europe)
        XCTAssertEqual(AppConfig.load(defaults: configDefaults).selectedDataCenter, .europe)
    }

    @MainActor
    func testSettingInvalidDataCenterRejectsWithoutPersisting() {
        let sut = makeSUT()
        let invalid = DeyeDataCenter(
            id: "custom",
            name: "Bad path",
            apiURL: "https://api.example.com/wrong",
            isCustom: true
        )

        XCTAssertThrowsError(try sut.appState.setDataCenter(invalid)) { error in
            XCTAssertEqual(error as? DeyeDataCenterValidationError, .invalidPath)
        }

        XCTAssertEqual(sut.appState.selectedDataCenter, .europe)
        XCTAssertEqual(sut.appState.errorMessage, DeyeDataCenterValidationError.invalidPath.localizedDescription)
        XCTAssertEqual(AppConfig.load(defaults: configDefaults).selectedDataCenter, .europe)
    }

    @MainActor
    func testSettingValidCustomDataCenterClearsFallbackNoticeAndNormalizes() throws {
        configDefaults.set(Data("not-json".utf8), forKey: "deye_selected_datacenter")
        let sut = makeSUT()
        XCTAssertNotNil(sut.appState.dataCenterFallbackNotice)

        let custom = DeyeDataCenter(
            id: "custom",
            name: "Özel",
            apiURL: "HTTPS://API.Example.com/v1.0",
            isCustom: true
        )
        try sut.appState.setDataCenter(custom)

        XCTAssertNil(sut.appState.dataCenterFallbackNotice)
        XCTAssertEqual(sut.appState.selectedDataCenter.apiURL, "https://api.example.com/v1.0/")
        XCTAssertEqual(AppConfig.load(defaults: configDefaults).selectedDataCenter.apiURL, "https://api.example.com/v1.0/")
    }
}
