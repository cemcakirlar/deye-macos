import Foundation

/// Network surface of `DeyeAPI` used by `TokenCoordinator`, injectable for hermetic tests.
public protocol DeyeAPIClient: Sendable {
    func setDataCenter(_ dataCenter: DeyeDataCenter) async throws
    func fetchToken(
        appId: String,
        appSecret: String,
        emailOrUsername: String,
        rawPassword: String,
        targetBaseURL: URL?
    ) async throws -> AccessToken
    func listStations(token: String) async throws -> [StationItem]
    func fetchStationLatest(token: String, stationId: Int64) async throws -> StationLatestResponse
}

/// Auth failures that require the user to sign in again, or stale work whose
/// session was replaced while it was in flight.
public enum SessionAuthError: LocalizedError, Equatable, Sendable {
    case refreshFailed(reason: String)
    case unauthorizedAfterRetry
    case sessionChanged

    public var errorDescription: String? {
        switch self {
        case .refreshFailed(let reason):
            return "Oturum süresi doldu ve yenilenemedi (\(reason)). Lütfen tekrar giriş yapın."
        case .unauthorizedAfterRetry:
            return "Oturum süresi doldu ve yenilenen oturum da reddedildi. Lütfen tekrar giriş yapın."
        case .sessionChanged:
            return "Oturum değişti; lütfen tekrar giriş yapın."
        }
    }
}

/// Owns the in-memory access token and its expiry metadata, renews it through
/// `/account/token` when needed, and retries authenticated calls once after a 401.
///
/// The token value itself lives in Keychain via `CredentialStore`. Only the
/// non-secret refresh deadline is persisted in `UserDefaults`, so proactive refresh
/// survives relaunches. `@MainActor` serializes token state, and concurrent refresh
/// attempts share a single in-flight `refreshTask` so the password is not sent twice.
///
/// A session generation guards against stale work: `reset()`, `adopt(_:)`, and session
/// invalidation cancel any in-flight refresh and bump the generation. A refresh task
/// captured an older generation and therefore cannot write a token back, or delete a
/// newer session's token on failure, after logout or a new login.
@MainActor
public final class TokenCoordinator {
    nonisolated static let refreshAtDefaultsKey = "deye_access_token_refresh_at"

    private let api: DeyeAPIClient
    private let credentialStore: CredentialStore
    private let defaults: UserDefaults
    private let now: () -> Date
    private let safetyMargin: TimeInterval

    private var generation: UInt64 = 0
    private var cachedToken: String?
    private var refreshAt: Date?
    private var refreshTask: Task<AccessToken, Error>?

    public init(
        api: DeyeAPIClient,
        credentialStore: CredentialStore,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        safetyMargin: TimeInterval = TokenExpiry.defaultSafetyMargin
    ) {
        self.api = api
        self.credentialStore = credentialStore
        self.defaults = defaults
        self.now = now
        self.safetyMargin = safetyMargin
    }

    public var currentAccessToken: String? { cachedToken }

    // MARK: - Persistence

    /// Loads the cached token from Keychain and its refresh deadline from UserDefaults.
    /// A token without stored deadline (for example after upgrading from a version
    /// that did not track expiry) is treated as usable until a 401 arrives.
    public func restoreFromStorage() throws {
        let stored = try credentialStore.get(.accessToken)
        let token = stored?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            cachedToken = nil
            clearExpiry()
            return
        }
        cachedToken = token
        if let timestamp = defaults.object(forKey: Self.refreshAtDefaultsKey) as? NSNumber {
            refreshAt = Date(timeIntervalSince1970: timestamp.doubleValue)
        } else {
            refreshAt = nil
        }
    }

    /// Stores a newly issued token (login) in Keychain and persists its refresh deadline.
    /// Any refresh still running for the previous session is cancelled and becomes stale.
    public func adopt(_ token: AccessToken, issuedAt: Date? = nil) throws {
        try credentialStore.save(token.value, for: .accessToken)
        advanceGeneration()
        cachedToken = token.value
        applyExpiry(issuedAt: issuedAt ?? now(), expiresIn: token.expiresIn)
    }

    /// Clears the session token from memory, the persisted deadline, and Keychain, and
    /// cancels any in-flight refresh so it cannot write the old token back.
    public func reset() {
        advanceGeneration()
        clearStoredToken()
    }

    // MARK: - Token access

    /// Returns a usable token, refreshing proactively when it is expired or within
    /// the safety margin. Clears the stale token and throws `SessionAuthError` when
    /// refreshing fails.
    public func validToken(credentials: Credentials, targetBaseURL: URL?) async throws -> String {
        let entryGeneration = generation
        if let token = cachedToken, !token.isEmpty, !needsRefresh(at: now()) {
            return token
        }
        let fresh = try await obtainFreshToken(credentials: credentials, targetBaseURL: targetBaseURL)
        try requireCurrentSession(entryGeneration)
        return fresh.value
    }

    /// Runs an authenticated request with a valid token. A 401 triggers at most one
    /// refresh and one retry; a second 401 or a failed refresh clears the token and
    /// throws `SessionAuthError`. Results and failure cleanup from an old session are
    /// discarded with `SessionAuthError.sessionChanged`.
    public func performAuthenticated<T>(
        credentials: Credentials,
        targetBaseURL: URL?,
        _ operation: (String) async throws -> T
    ) async throws -> T {
        let entryGeneration = generation
        var refreshedForRequest = false
        let token: String
        if let existing = cachedToken, !existing.isEmpty, !needsRefresh(at: now()) {
            token = existing
        } else {
            token = try await obtainFreshToken(credentials: credentials, targetBaseURL: targetBaseURL).value
            refreshedForRequest = true
            try requireCurrentSession(entryGeneration)
        }

        do {
            let result = try await operation(token)
            try requireCurrentSession(entryGeneration)
            return result
        } catch DeyeAPIError.unauthorized {
            try requireCurrentSession(entryGeneration)
            if refreshedForRequest {
                // This request already refreshed; another refresh would loop.
                invalidateSession(expectedGeneration: entryGeneration)
                throw SessionAuthError.unauthorizedAfterRetry
            }
        } catch {
            try requireCurrentSession(entryGeneration)
            throw error
        }

        let freshToken = try await tokenAfterUnauthorized(
            usedToken: token,
            expectedGeneration: entryGeneration,
            credentials: credentials,
            targetBaseURL: targetBaseURL
        )
        try requireCurrentSession(entryGeneration)

        do {
            let result = try await operation(freshToken)
            try requireCurrentSession(entryGeneration)
            return result
        } catch DeyeAPIError.unauthorized {
            try requireCurrentSession(entryGeneration)
            invalidateSession(expectedGeneration: entryGeneration)
            throw SessionAuthError.unauthorizedAfterRetry
        } catch {
            try requireCurrentSession(entryGeneration)
            throw error
        }
    }

    // MARK: - Refresh

    private func needsRefresh(at date: Date) -> Bool {
        guard let refreshAt else { return false }
        return date >= refreshAt
    }

    private func requireCurrentSession(_ expectedGeneration: UInt64) throws {
        guard !Task.isCancelled, generation == expectedGeneration else {
            throw SessionAuthError.sessionChanged
        }
    }

    /// Coalesces concurrent refreshes: if one is already in flight, await it instead
    /// of sending the credentials to `/account/token` again.
    private func obtainFreshToken(credentials: Credentials, targetBaseURL: URL?) async throws -> AccessToken {
        if let existingTask = refreshTask {
            return try await existingTask.value
        }

        let api = self.api
        let taskGeneration = generation
        let task = Task { @MainActor in
            do {
                let token = try await api.fetchToken(
                    appId: credentials.appId,
                    appSecret: credentials.appSecret,
                    emailOrUsername: credentials.emailOrUsername,
                    rawPassword: credentials.password,
                    targetBaseURL: targetBaseURL
                )
                guard !Task.isCancelled, self.generation == taskGeneration else {
                    throw SessionAuthError.sessionChanged
                }
                do {
                    try self.storeRefreshedToken(token, expectedGeneration: taskGeneration)
                } catch {
                    if let sessionError = error as? SessionAuthError {
                        throw sessionError
                    }
                    throw SessionAuthError.refreshFailed(reason: error.localizedDescription)
                }
                if self.generation == taskGeneration {
                    self.refreshTask = nil
                }
                return token
            } catch {
                guard !Task.isCancelled, self.generation == taskGeneration else {
                    // A logout or new login happened while this refresh was in flight.
                    // Leave the current session's token, Keychain item, and deadline untouched.
                    throw SessionAuthError.sessionChanged
                }
                self.refreshTask = nil
                self.invalidateSession(expectedGeneration: taskGeneration)
                if let sessionError = error as? SessionAuthError {
                    throw sessionError
                }
                throw SessionAuthError.refreshFailed(reason: error.localizedDescription)
            }
        }
        refreshTask = task
        return try await task.value
    }

    /// Reuses a token that another concurrent request already refreshed instead of
    /// calling `/account/token` again for this request's 401.
    private func tokenAfterUnauthorized(
        usedToken: String,
        expectedGeneration: UInt64,
        credentials: Credentials,
        targetBaseURL: URL?
    ) async throws -> String {
        try requireCurrentSession(expectedGeneration)
        if let current = cachedToken, !current.isEmpty, current != usedToken, !needsRefresh(at: now()) {
            return current
        }
        let fresh = try await obtainFreshToken(credentials: credentials, targetBaseURL: targetBaseURL)
        try requireCurrentSession(expectedGeneration)
        return fresh.value
    }

    // MARK: - Generation & storage helpers

    private func advanceGeneration() {
        generation &+= 1
        refreshTask?.cancel()
        refreshTask = nil
    }

    /// Writes a token produced by an in-flight refresh only if its session is still current.
    private func storeRefreshedToken(_ token: AccessToken, expectedGeneration: UInt64) throws {
        guard generation == expectedGeneration else {
            throw SessionAuthError.sessionChanged
        }
        try credentialStore.save(token.value, for: .accessToken)
        guard generation == expectedGeneration else {
            throw SessionAuthError.sessionChanged
        }
        cachedToken = token.value
        applyExpiry(issuedAt: now(), expiresIn: token.expiresIn)
    }

    /// Clears the session identified by `expectedGeneration`. If logout or a new login
    /// already replaced that session, the newer session is left untouched.
    @discardableResult
    private func invalidateSession(expectedGeneration: UInt64) -> Bool {
        guard generation == expectedGeneration else { return false }
        advanceGeneration()
        clearStoredToken()
        return true
    }

    private func clearStoredToken() {
        cachedToken = nil
        clearExpiry()
        do {
            try credentialStore.delete(.accessToken)
        } catch {
            // Best-effort: the in-memory session is already cleared, and the next
            // successful login overwrites or replaces an unusable Keychain item.
        }
    }

    private func applyExpiry(issuedAt: Date, expiresIn: TimeInterval?) {
        guard let expiresIn,
              let expiry = TokenExpiry(issuedAt: issuedAt, expiresIn: expiresIn, safetyMargin: safetyMargin) else {
            refreshAt = nil
            defaults.removeObject(forKey: Self.refreshAtDefaultsKey)
            return
        }
        refreshAt = expiry.refreshAt
        defaults.set(expiry.refreshAt.timeIntervalSince1970, forKey: Self.refreshAtDefaultsKey)
    }

    private func clearExpiry() {
        refreshAt = nil
        defaults.removeObject(forKey: Self.refreshAtDefaultsKey)
    }
}
