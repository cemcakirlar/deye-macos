import Foundation

/// Network surface of `DeyeAPI` used by `TokenCoordinator`, injectable for hermetic tests.
public protocol DeyeAPIClient: Sendable {
    func setDataCenter(_ dataCenter: DeyeDataCenter) async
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

/// Auth failures that require the user to sign in again.
public enum SessionAuthError: LocalizedError, Equatable, Sendable {
    case refreshFailed(reason: String)
    case unauthorizedAfterRetry

    public var errorDescription: String? {
        switch self {
        case .refreshFailed(let reason):
            return "Oturum süresi doldu ve yenilenemedi (\(reason)). Lütfen tekrar giriş yapın."
        case .unauthorizedAfterRetry:
            return "Oturum süresi doldu ve yenilenen oturum da reddedildi. Lütfen tekrar giriş yapın."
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
@MainActor
public final class TokenCoordinator {
    nonisolated static let refreshAtDefaultsKey = "deye_access_token_refresh_at"

    private let api: DeyeAPIClient
    private let credentialStore: CredentialStore
    private let defaults: UserDefaults
    private let now: () -> Date
    private let safetyMargin: TimeInterval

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
    public func adopt(_ token: AccessToken, issuedAt: Date? = nil) throws {
        try credentialStore.save(token.value, for: .accessToken)
        cachedToken = token.value
        applyExpiry(issuedAt: issuedAt ?? now(), expiresIn: token.expiresIn)
    }

    /// Clears the session token from memory, the persisted deadline, and Keychain.
    public func reset() {
        invalidateToken()
    }

    // MARK: - Token access

    /// Returns a usable token, refreshing proactively when it is expired or within
    /// the safety margin. Clears the stale token and throws `SessionAuthError` when
    /// refreshing fails.
    public func validToken(credentials: Credentials, targetBaseURL: URL?) async throws -> String {
        if let token = cachedToken, !token.isEmpty, !needsRefresh(at: now()) {
            return token
        }
        let fresh = try await obtainFreshToken(credentials: credentials, targetBaseURL: targetBaseURL)
        return fresh.value
    }

    /// Runs an authenticated request with a valid token. A 401 triggers at most one
    /// refresh and one retry; a second 401 or a failed refresh clears the token and
    /// throws `SessionAuthError`.
    public func performAuthenticated<T>(
        credentials: Credentials,
        targetBaseURL: URL?,
        _ operation: (String) async throws -> T
    ) async throws -> T {
        var refreshedForRequest = false
        let token: String
        if let existing = cachedToken, !existing.isEmpty, !needsRefresh(at: now()) {
            token = existing
        } else {
            token = try await obtainFreshToken(credentials: credentials, targetBaseURL: targetBaseURL).value
            refreshedForRequest = true
        }

        do {
            return try await operation(token)
        } catch DeyeAPIError.unauthorized {
            if refreshedForRequest {
                // This request already refreshed; another refresh would loop.
                invalidateToken()
                throw SessionAuthError.unauthorizedAfterRetry
            }
        }

        let freshToken = try await tokenAfterUnauthorized(
            usedToken: token,
            credentials: credentials,
            targetBaseURL: targetBaseURL
        )

        do {
            return try await operation(freshToken)
        } catch DeyeAPIError.unauthorized {
            invalidateToken()
            throw SessionAuthError.unauthorizedAfterRetry
        }
    }

    // MARK: - Refresh

    private func needsRefresh(at date: Date) -> Bool {
        guard let refreshAt else { return false }
        return date >= refreshAt
    }

    /// Coalesces concurrent refreshes: if one is already in flight, await it instead
    /// of sending the credentials to `/account/token` again.
    private func obtainFreshToken(credentials: Credentials, targetBaseURL: URL?) async throws -> AccessToken {
        if let existingTask = refreshTask {
            return try await existingTask.value
        }

        let api = self.api
        let task = Task { @MainActor in
            do {
                let token = try await api.fetchToken(
                    appId: credentials.appId,
                    appSecret: credentials.appSecret,
                    emailOrUsername: credentials.emailOrUsername,
                    rawPassword: credentials.password,
                    targetBaseURL: targetBaseURL
                )
                do {
                    try self.adopt(token)
                } catch {
                    throw SessionAuthError.refreshFailed(reason: error.localizedDescription)
                }
                self.refreshTask = nil
                return token
            } catch {
                self.refreshTask = nil
                self.invalidateToken()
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
    private func tokenAfterUnauthorized(usedToken: String, credentials: Credentials, targetBaseURL: URL?) async throws -> String {
        if let current = cachedToken, !current.isEmpty, current != usedToken, !needsRefresh(at: now()) {
            return current
        }
        return try await obtainFreshToken(credentials: credentials, targetBaseURL: targetBaseURL).value
    }

    // MARK: - Helpers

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

    private func invalidateToken() {
        cachedToken = nil
        clearExpiry()
        do {
            try credentialStore.delete(.accessToken)
        } catch {
            // Best-effort: the in-memory session is already cleared, and the next
            // successful login overwrites or replaces an unusable Keychain item.
        }
    }
}
