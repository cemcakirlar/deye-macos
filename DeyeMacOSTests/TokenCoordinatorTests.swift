import Darwin
import Security
import XCTest

private func makeSampleLatest() -> StationLatestResponse {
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

final class TokenCoordinatorTests: XCTestCase {
    // MARK: - Fakes

    private final class InMemoryKeychainClient: KeychainClient, @unchecked Sendable {
        private(set) var items: [String: String] = [:]
        var readError: Error?
        var saveError: Error?
        var deleteError: Error?

        func read(service: String, account: String) throws -> String? {
            if let readError { throw readError }
            return items[key(service: service, account: account)]
        }

        func save(service: String, account: String, value: String) throws {
            if let saveError { throw saveError }
            items[key(service: service, account: account)] = value
        }

        func delete(service: String, account: String) throws {
            if let deleteError { throw deleteError }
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

    private struct TokenCall: Sendable {
        let appId: String
        let appSecret: String
        let emailOrUsername: String
        let rawPassword: String
        let targetBaseURL: URL?
    }

    private actor MockDeyeAPI: DeyeAPIClient {
        private var tokenResponses: [Result<AccessToken, Error>] = []
        private var listResponses: [Result<[StationItem], Error>] = []
        private var latestResponses: [Result<StationLatestResponse, Error>] = []

        private(set) var fetchTokenCallCount = 0
        private(set) var fetchTokenRequests: [TokenCall] = []
        private(set) var listTokens: [String] = []
        private(set) var latestCalls: [(token: String, stationId: Int64)] = []
        private(set) var dataCenterCalls: [DeyeDataCenter] = []

        private var holdTokenRequests = false
        private var heldTokenRequests: [CheckedContinuation<Result<AccessToken, Error>, Never>] = []
        private var tokenRequestWaiters: [CheckedContinuation<Void, Never>] = []
        private var latestCallWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

        var latestTokenValues: [String] { latestCalls.map(\.token) }
        var heldTokenRequestCount: Int { heldTokenRequests.count }

        func setHoldTokenRequests(_ hold: Bool) {
            holdTokenRequests = hold
        }

        func enqueueToken(_ result: Result<AccessToken, Error>) {
            tokenResponses.append(result)
        }

        func enqueueList(_ result: Result<[StationItem], Error>) {
            listResponses.append(result)
        }

        func enqueueLatest(_ result: Result<StationLatestResponse, Error>) {
            latestResponses.append(result)
        }

        func setDataCenter(_ dataCenter: DeyeDataCenter) async throws {
            dataCenterCalls.append(dataCenter)
        }

        /// Suspends until a token request is being held by the test gate.
        func waitForTokenRequest() async {
            if !heldTokenRequests.isEmpty { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                tokenRequestWaiters.append(continuation)
            }
        }

        /// Releases the oldest held token request with the test-provided result.
        func resumeNextTokenRequest(with result: Result<AccessToken, Error>) {
            precondition(!heldTokenRequests.isEmpty, "No held token request to resume")
            let continuation = heldTokenRequests.removeFirst()
            continuation.resume(returning: result)
        }

        /// Suspends until at least `count` station/latest calls have been recorded.
        func waitForLatestCallCount(atLeast count: Int) async {
            if latestCalls.count >= count { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                latestCallWaiters.append((count, continuation))
            }
        }

        func fetchToken(
            appId: String,
            appSecret: String,
            emailOrUsername: String,
            rawPassword: String,
            targetBaseURL: URL?
        ) async throws -> AccessToken {
            fetchTokenCallCount += 1
            fetchTokenRequests.append(TokenCall(
                appId: appId,
                appSecret: appSecret,
                emailOrUsername: emailOrUsername,
                rawPassword: rawPassword,
                targetBaseURL: targetBaseURL
            ))
            let result: Result<AccessToken, Error>
            if holdTokenRequests {
                holdTokenRequests = false
                result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<AccessToken, Error>, Never>) in
                    heldTokenRequests.append(continuation)
                    let waiters = tokenRequestWaiters
                    tokenRequestWaiters.removeAll()
                    for waiter in waiters {
                        waiter.resume()
                    }
                }
            } else if tokenResponses.isEmpty {
                result = .success(AccessToken(value: "fresh-token-\(fetchTokenCallCount)", expiresIn: 3_600))
            } else {
                result = tokenResponses.removeFirst()
            }
            return try result.get()
        }

        func listStations(token: String) async throws -> [StationItem] {
            listTokens.append(token)
            guard !listResponses.isEmpty else { return [] }
            return try listResponses.removeFirst().get()
        }

        func fetchStationLatest(token: String, stationId: Int64) async throws -> StationLatestResponse {
            latestCalls.append((token: token, stationId: stationId))
            resumeLatestCallWaiters()
            guard !latestResponses.isEmpty else { return makeSampleLatest() }
            return try latestResponses.removeFirst().get()
        }

        private func resumeLatestCallWaiters() {
            var remaining: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
            for waiter in latestCallWaiters {
                if latestCalls.count >= waiter.count {
                    waiter.continuation.resume()
                } else {
                    remaining.append(waiter)
                }
            }
            latestCallWaiters = remaining
        }
    }

    private struct SUT {
        let api: MockDeyeAPI
        let keychain: InMemoryKeychainClient
        let store: CredentialStore
        let clock: TestClock
        let coordinator: TokenCoordinator
    }

    // MARK: - Fixtures

    private let suiteName = "com.deye.DeyeMacOSTests.TokenCoordinator"
    private var defaults: UserDefaults!
    private var lockFD: Int32 = -1

    private let baseURL = URL(string: "https://api.example.com/v1.0/")!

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
        defaults.removeObject(forKey: TokenCoordinator.refreshAtDefaultsKey)
    }

    override func tearDown() {
        if defaults != nil {
            defaults.removePersistentDomain(forName: suiteName)
            defaults = nil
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

    @MainActor
    private func makeSUT() -> SUT {
        let api = MockDeyeAPI()
        let keychain = InMemoryKeychainClient()
        let store = CredentialStore(keychain: keychain, defaults: defaults)
        let clock = TestClock()
        let coordinator = TokenCoordinator(
            api: api,
            credentialStore: store,
            defaults: defaults,
            now: { clock.now },
            safetyMargin: 300
        )
        return SUT(api: api, keychain: keychain, store: store, clock: clock, coordinator: coordinator)
    }

    // MARK: - Token reuse and persistence

    @MainActor
    func testValidTokenIsReusedWithoutRefresh() async throws {
        let sut = makeSUT()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        sut.clock.advance(3_000)

        let token = try await sut.coordinator.validToken(credentials: makeCredentials(), targetBaseURL: baseURL)

        XCTAssertEqual(token, "token-1")
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 0)
    }

    @MainActor
    func testTokenWithoutUsableLifetimeIsUsedWithoutProactiveRefresh() async throws {
        let sut = makeSUT()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: nil))

        let token = try await sut.coordinator.validToken(credentials: makeCredentials(), targetBaseURL: baseURL)

        XCTAssertEqual(token, "token-1")
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 0)
    }

    @MainActor
    func testLegacyTokenWithoutStoredDeadlineIsUsedUntilA401() async throws {
        let sut = makeSUT()
        try sut.store.save("legacy-token", for: .accessToken)
        try sut.coordinator.restoreFromStorage()

        let token = try await sut.coordinator.validToken(credentials: makeCredentials(), targetBaseURL: baseURL)

        XCTAssertEqual(token, "legacy-token")
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 0)
    }

    @MainActor
    func testRestoreWithoutStoredTokenClearsPersistedDeadline() async throws {
        let sut = makeSUT()
        defaults.set(sut.clock.now.addingTimeInterval(300).timeIntervalSince1970, forKey: TokenCoordinator.refreshAtDefaultsKey)

        try sut.coordinator.restoreFromStorage()

        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    @MainActor
    func testAdoptStoresTokenInKeychainAndOnlyDeadlineInDefaults() async throws {
        let sut = makeSUT()
        let issuedAt = sut.clock.now

        try sut.coordinator.adopt(AccessToken(value: "secret-token", expiresIn: 3_600))

        let stored = try sut.store.get(.accessToken)
        XCTAssertEqual(stored, "secret-token")
        let persisted = try XCTUnwrap(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey) as? NSNumber)
        XCTAssertEqual(persisted.doubleValue, issuedAt.addingTimeInterval(3_300).timeIntervalSince1970, accuracy: 0.001)
        let defaultsContainsToken = defaults.dictionaryRepresentation().values
            .compactMap { $0 as? String }
            .contains("secret-token")
        XCTAssertFalse(defaultsContainsToken)
    }

    @MainActor
    func testResetClearsTokenDeadlineAndKeychainItem() async throws {
        let sut = makeSUT()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))

        sut.coordinator.reset()

        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    @MainActor
    func testPersistedDeadlineControlsProactiveRefreshAfterRelaunch() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        sut.clock.advance(1_000)
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))

        let relaunched = TokenCoordinator(
            api: sut.api,
            credentialStore: sut.store,
            defaults: defaults,
            now: { sut.clock.now },
            safetyMargin: 300
        )
        try relaunched.restoreFromStorage()

        let beforeDeadline = try await relaunched.validToken(credentials: credentials, targetBaseURL: baseURL)
        XCTAssertEqual(beforeDeadline, "token-1")
        let countBeforeDeadline = await sut.api.fetchTokenCallCount
        XCTAssertEqual(countBeforeDeadline, 0)

        sut.clock.advance(2_400)
        let afterDeadline = try await relaunched.validToken(credentials: credentials, targetBaseURL: baseURL)
        XCTAssertEqual(afterDeadline, "token-2")
        let countAfterDeadline = await sut.api.fetchTokenCallCount
        XCTAssertEqual(countAfterDeadline, 1)
    }

    // MARK: - Proactive refresh

    @MainActor
    func testTokenWithinSafetyMarginRefreshesProactively() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))
        sut.clock.advance(3_300)

        let token = try await sut.coordinator.validToken(credentials: credentials, targetBaseURL: baseURL)

        XCTAssertEqual(token, "token-2")
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        let requests = await sut.api.fetchTokenRequests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.appId, "app-id")
        XCTAssertEqual(request.appSecret, "app-secret")
        XCTAssertEqual(request.emailOrUsername, "user@example.com")
        XCTAssertEqual(request.rawPassword, "password")
        XCTAssertEqual(request.targetBaseURL, baseURL)
        XCTAssertEqual(try sut.store.get(.accessToken), "token-2")
        let expectedRefreshAt = sut.clock.now.addingTimeInterval(3_300).timeIntervalSince1970
        let persisted = try XCTUnwrap(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey) as? NSNumber)
        XCTAssertEqual(persisted.doubleValue, expectedRefreshAt, accuracy: 0.001)
    }

    @MainActor
    func testExpiredTokenRefreshesProactively() async throws {
        let sut = makeSUT()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 60)))
        sut.clock.advance(120)

        let token = try await sut.coordinator.validToken(credentials: makeCredentials(), targetBaseURL: baseURL)

        XCTAssertEqual(token, "token-2")
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(try sut.store.get(.accessToken), "token-2")
    }

    // MARK: - 401 recovery

    @MainActor
    func testStationListUnauthorizedRefreshesOnceAndRetries() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        let station = StationItem(id: nil, stationId: 42, name: "Roof")
        await sut.api.enqueueList(.failure(DeyeAPIError.unauthorized))
        await sut.api.enqueueList(.success([station]))
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))

        let stations = try await sut.coordinator.performAuthenticated(
            credentials: credentials,
            targetBaseURL: baseURL
        ) { token in
            try await sut.api.listStations(token: token)
        }

        XCTAssertEqual(stations.map(\.resolvedId), [42])
        let tokens = await sut.api.listTokens
        XCTAssertEqual(tokens, ["token-1", "token-2"])
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(try sut.store.get(.accessToken), "token-2")
    }

    @MainActor
    func testStationLatestUnauthorizedRefreshesOnceAndRetries() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        await sut.api.enqueueLatest(.failure(DeyeAPIError.unauthorized))
        await sut.api.enqueueLatest(.success(makeSampleLatest()))
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))

        let latest = try await sut.coordinator.performAuthenticated(
            credentials: credentials,
            targetBaseURL: baseURL
        ) { token in
            try await sut.api.fetchStationLatest(token: token, stationId: 42)
        }

        XCTAssertEqual(latest.lastUpdateTime, 1_700_000_000)
        let tokens = await sut.api.latestTokenValues
        XCTAssertEqual(tokens, ["token-1", "token-2"])
        let calls = await sut.api.latestCalls
        XCTAssertEqual(calls.map(\.stationId), [42, 42])
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(try sut.store.get(.accessToken), "token-2")
    }

    @MainActor
    func testUnauthorizedRequestReusesTokenAlreadyRefreshedByAnotherRequest() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))

        var operationCallCount = 0
        let latest = try await sut.coordinator.performAuthenticated(
            credentials: credentials,
            targetBaseURL: baseURL
        ) { token in
            operationCallCount += 1
            if token == "token-1" {
                // Simulate another request refreshing the cached token while this call is in flight.
                sut.clock.advance(60)
                let refreshed = try await sut.coordinator.validToken(credentials: credentials, targetBaseURL: baseURL)
                XCTAssertEqual(refreshed, "token-2")
                throw DeyeAPIError.unauthorized
            }
            return try await sut.api.fetchStationLatest(token: token, stationId: 42)
        }

        XCTAssertEqual(latest.lastUpdateTime, 1_700_000_000)
        XCTAssertEqual(operationCallCount, 2)
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        let tokens = await sut.api.latestTokenValues
        XCTAssertEqual(tokens, ["token-2"])
    }

    @MainActor
    func testSecondUnauthorizedAfterRefreshClearsTokenWithoutAnotherRefresh() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        await sut.api.enqueueLatest(.failure(DeyeAPIError.unauthorized))
        await sut.api.enqueueLatest(.failure(DeyeAPIError.unauthorized))
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))

        do {
            _ = try await sut.coordinator.performAuthenticated(
                credentials: credentials,
                targetBaseURL: baseURL
            ) { token in
                try await sut.api.fetchStationLatest(token: token, stationId: 42)
            }
            XCTFail("Expected SessionAuthError")
        } catch let error as SessionAuthError {
            XCTAssertEqual(error, .unauthorizedAfterRetry)
            XCTAssertTrue(error.localizedDescription.contains("tekrar giriş yapın"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        let tokens = await sut.api.latestTokenValues
        XCTAssertEqual(tokens, ["token-1", "token-2"])
        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    @MainActor
    func testUnauthorizedAfterProactiveRefreshDoesNotRefreshAgain() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        sut.clock.advance(120)
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))
        await sut.api.enqueueLatest(.failure(DeyeAPIError.unauthorized))

        do {
            _ = try await sut.coordinator.performAuthenticated(
                credentials: credentials,
                targetBaseURL: baseURL
            ) { token in
                try await sut.api.fetchStationLatest(token: token, stationId: 42)
            }
            XCTFail("Expected SessionAuthError")
        } catch let error as SessionAuthError {
            XCTAssertEqual(error, .unauthorizedAfterRetry)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        let tokens = await sut.api.latestTokenValues
        XCTAssertEqual(tokens, ["token-2"])
        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    // MARK: - Refresh failure

    @MainActor
    func testFailedRefreshAfter401ClearsStaleTokenAndDoesNotRetryOperation() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        await sut.api.enqueueLatest(.failure(DeyeAPIError.unauthorized))
        await sut.api.enqueueToken(.failure(DeyeAPIError.invalidCredentials("invalid app secret")))

        do {
            _ = try await sut.coordinator.performAuthenticated(
                credentials: credentials,
                targetBaseURL: baseURL
            ) { token in
                try await sut.api.fetchStationLatest(token: token, stationId: 42)
            }
            XCTFail("Expected SessionAuthError")
        } catch let error as SessionAuthError {
            guard case .refreshFailed(let reason) = error else {
                return XCTFail("Expected refreshFailed, got \(error)")
            }
            XCTAssertEqual(reason, DeyeAPIError.invalidCredentials("invalid app secret").localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("tekrar giriş yapın"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        let tokens = await sut.api.latestTokenValues
        XCTAssertEqual(tokens, ["token-1"])
        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    @MainActor
    func testFailedProactiveRefreshClearsStaleToken() async throws {
        let sut = makeSUT()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        sut.clock.advance(120)
        await sut.api.enqueueToken(.failure(DeyeAPIError.unauthorized))

        do {
            _ = try await sut.coordinator.validToken(credentials: makeCredentials(), targetBaseURL: baseURL)
            XCTFail("Expected SessionAuthError")
        } catch let error as SessionAuthError {
            guard case .refreshFailed = error else {
                return XCTFail("Expected refreshFailed, got \(error)")
            }
            XCTAssertTrue(error.localizedDescription.contains("tekrar giriş yapın"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    // MARK: - Concurrent refresh coalescing (continuation-gated, no sleeps)

    @MainActor
    func testConcurrentTokenRequestsShareSingleRefresh() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        sut.clock.advance(120)
        await sut.api.setHoldTokenRequests(true)

        async let first = sut.coordinator.validToken(credentials: credentials, targetBaseURL: baseURL)
        async let second = sut.coordinator.validToken(credentials: credentials, targetBaseURL: baseURL)
        await sut.api.waitForTokenRequest()
        let heldCount = await sut.api.heldTokenRequestCount
        XCTAssertEqual(heldCount, 1)
        await sut.api.resumeNextTokenRequest(with: .success(AccessToken(value: "token-2", expiresIn: 3_600)))
        let (firstToken, secondToken) = try await (first, second)

        XCTAssertEqual(firstToken, "token-2")
        XCTAssertEqual(secondToken, "token-2")
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(try sut.store.get(.accessToken), "token-2")
    }

    @MainActor
    func testConcurrentUnauthorizedRequestsShareSingleRefresh() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        await sut.api.setHoldTokenRequests(true)
        await sut.api.enqueueLatest(.failure(DeyeAPIError.unauthorized))
        await sut.api.enqueueLatest(.failure(DeyeAPIError.unauthorized))
        await sut.api.enqueueLatest(.success(makeSampleLatest()))
        await sut.api.enqueueLatest(.success(makeSampleLatest()))

        async let first = sut.coordinator.performAuthenticated(
            credentials: credentials,
            targetBaseURL: baseURL
        ) { token in
            try await sut.api.fetchStationLatest(token: token, stationId: 42)
        }
        async let second = sut.coordinator.performAuthenticated(
            credentials: credentials,
            targetBaseURL: baseURL
        ) { token in
            try await sut.api.fetchStationLatest(token: token, stationId: 42)
        }

        // The first 401 enters the held refresh; wait until the second request has also
        // received its first 401 and joined that same refresh before releasing it.
        await sut.api.waitForTokenRequest()
        await sut.api.waitForLatestCallCount(atLeast: 2)
        let heldCount = await sut.api.heldTokenRequestCount
        XCTAssertEqual(heldCount, 1)
        await sut.api.resumeNextTokenRequest(with: .success(AccessToken(value: "token-2", expiresIn: 3_600)))
        let (firstLatest, secondLatest) = try await (first, second)

        XCTAssertEqual(firstLatest.lastUpdateTime, 1_700_000_000)
        XCTAssertEqual(secondLatest.lastUpdateTime, 1_700_000_000)
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        let tokens = await sut.api.latestTokenValues
        XCTAssertEqual(tokens.filter { $0 == "token-1" }.count, 2)
        XCTAssertEqual(tokens.filter { $0 == "token-2" }.count, 2)
        XCTAssertEqual(try sut.store.get(.accessToken), "token-2")
    }

    // MARK: - Reset / new login racing an in-flight refresh

    @MainActor
    func testResetDuringInFlightRefreshDiscardsOldSuccess() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        sut.clock.advance(120)
        await sut.api.setHoldTokenRequests(true)

        async let pendingToken = sut.coordinator.validToken(credentials: credentials, targetBaseURL: baseURL)
        await sut.api.waitForTokenRequest()
        sut.coordinator.reset()
        await sut.api.resumeNextTokenRequest(with: .success(AccessToken(value: "token-2", expiresIn: 3_600)))

        do {
            _ = try await pendingToken
            XCTFail("Expected SessionAuthError.sessionChanged")
        } catch let error as SessionAuthError {
            XCTAssertEqual(error, .sessionChanged)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    @MainActor
    func testResetDuringInFlightRefreshDiscardsOldFailure() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        sut.clock.advance(120)
        await sut.api.setHoldTokenRequests(true)

        async let pendingToken = sut.coordinator.validToken(credentials: credentials, targetBaseURL: baseURL)
        await sut.api.waitForTokenRequest()
        sut.coordinator.reset()
        await sut.api.resumeNextTokenRequest(with: .failure(DeyeAPIError.unauthorized))

        do {
            _ = try await pendingToken
            XCTFail("Expected SessionAuthError.sessionChanged")
        } catch let error as SessionAuthError {
            XCTAssertEqual(error, .sessionChanged)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    @MainActor
    func testNewLoginDuringInFlightRefreshIsNotOverwrittenByOldSuccess() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        sut.clock.advance(120)
        await sut.api.setHoldTokenRequests(true)

        async let pendingToken = sut.coordinator.validToken(credentials: credentials, targetBaseURL: baseURL)
        await sut.api.waitForTokenRequest()

        sut.clock.advance(10)
        try sut.coordinator.adopt(AccessToken(value: "new-login-token", expiresIn: 7_200))
        let newDeadline = sut.clock.now.addingTimeInterval(7_200 - 300).timeIntervalSince1970
        await sut.api.resumeNextTokenRequest(with: .success(AccessToken(value: "old-refresh-token", expiresIn: 3_600)))

        do {
            _ = try await pendingToken
            XCTFail("Expected SessionAuthError.sessionChanged")
        } catch let error as SessionAuthError {
            XCTAssertEqual(error, .sessionChanged)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(sut.coordinator.currentAccessToken, "new-login-token")
        XCTAssertEqual(try sut.store.get(.accessToken), "new-login-token")
        let persisted = try XCTUnwrap(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey) as? NSNumber)
        XCTAssertEqual(persisted.doubleValue, newDeadline, accuracy: 0.001)

        let nextToken = try await sut.coordinator.validToken(credentials: credentials, targetBaseURL: baseURL)
        XCTAssertEqual(nextToken, "new-login-token")
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
    }

    @MainActor
    func testNewLoginDuringInFlightRefreshKeepsNewSessionWhenOldRefreshFails() async throws {
        let sut = makeSUT()
        let credentials = makeCredentials()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        sut.clock.advance(120)
        await sut.api.setHoldTokenRequests(true)

        async let pendingToken = sut.coordinator.validToken(credentials: credentials, targetBaseURL: baseURL)
        await sut.api.waitForTokenRequest()

        sut.clock.advance(10)
        try sut.coordinator.adopt(AccessToken(value: "new-login-token", expiresIn: 7_200))
        let newDeadline = sut.clock.now.addingTimeInterval(7_200 - 300).timeIntervalSince1970
        await sut.api.resumeNextTokenRequest(with: .failure(DeyeAPIError.unauthorized))

        do {
            _ = try await pendingToken
            XCTFail("Expected SessionAuthError.sessionChanged")
        } catch let error as SessionAuthError {
            XCTAssertEqual(error, .sessionChanged)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        XCTAssertEqual(sut.coordinator.currentAccessToken, "new-login-token")
        XCTAssertEqual(try sut.store.get(.accessToken), "new-login-token")
        let persisted = try XCTUnwrap(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey) as? NSNumber)
        XCTAssertEqual(persisted.doubleValue, newDeadline, accuracy: 0.001)
        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
    }

    // MARK: - Keychain failure paths

    @MainActor
    func testRefreshFailsAndClearsStaleTokenWhenKeychainCannotStoreRefreshedToken() async throws {
        let sut = makeSUT()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 60))
        sut.clock.advance(120)
        sut.keychain.saveError = KeychainError.unexpectedStatus(errSecAuthFailed)
        await sut.api.enqueueToken(.success(AccessToken(value: "token-2", expiresIn: 3_600)))

        do {
            _ = try await sut.coordinator.validToken(credentials: makeCredentials(), targetBaseURL: baseURL)
            XCTFail("Expected SessionAuthError")
        } catch let error as SessionAuthError {
            guard case .refreshFailed(let reason) = error else {
                return XCTFail("Expected refreshFailed, got \(error)")
            }
            XCTAssertTrue(reason.contains("Keychain"))
            XCTAssertTrue(error.localizedDescription.contains("tekrar giriş yapın"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let fetchCount = await sut.api.fetchTokenCallCount
        XCTAssertEqual(fetchCount, 1)
        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(try sut.store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
    }

    @MainActor
    func testResetClearsInMemoryStateEvenWhenKeychainDeleteFails() async throws {
        let sut = makeSUT()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        sut.keychain.deleteError = KeychainError.unexpectedStatus(errSecAuthFailed)

        sut.coordinator.reset()

        XCTAssertNil(sut.coordinator.currentAccessToken)
        XCTAssertNil(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey))
        XCTAssertEqual(try sut.store.get(.accessToken), "token-1")
    }

    @MainActor
    func testAdoptKeychainSaveFailureLeavesPreviousSessionIntact() async throws {
        let sut = makeSUT()
        try sut.coordinator.adopt(AccessToken(value: "token-1", expiresIn: 3_600))
        let originalDeadline = try XCTUnwrap(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey) as? NSNumber).doubleValue
        sut.keychain.saveError = KeychainError.unexpectedStatus(errSecAuthFailed)

        XCTAssertThrowsError(try sut.coordinator.adopt(AccessToken(value: "token-2", expiresIn: 7_200)))

        XCTAssertEqual(sut.coordinator.currentAccessToken, "token-1")
        XCTAssertEqual(try sut.store.get(.accessToken), "token-1")
        let persisted = try XCTUnwrap(defaults.object(forKey: TokenCoordinator.refreshAtDefaultsKey) as? NSNumber)
        XCTAssertEqual(persisted.doubleValue, originalDeadline, accuracy: 0.001)
    }
}
