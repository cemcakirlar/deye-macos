import Foundation
import Security

/// Keys passed to `CredentialStore`. Only the secret keys are stored in Keychain;
/// `appId` and `email` live in `AppConfig` UserDefaults and are listed here for
/// logout cleanup and legacy key removal.
public enum CredentialKey: String, CaseIterable, Sendable {
    case appId = "app_id"
    case appSecret = "app_secret"
    case email = "email"
    case password = "password"
    case accessToken = "access_token"

    /// Keys whose values are secrets stored in Keychain.
    public static let secretKeys: [CredentialKey] = [.appSecret, .password, .accessToken]
}

/// What a legacy migration pass moved or deleted.
public struct CredentialMigrationSummary: Equatable, Sendable {
    public var migratedKeys: [CredentialKey] = []
    public var removedLegacyKeys: [String] = []

    public init() {}
}

/// Keychain-backed credential storage.
///
/// Secrets (`appSecret`, `password`, `access_token`) are stored as generic-password
/// items in the macOS Keychain under `service`, using the `account` equal to the
/// key's raw value. Older releases wrote plaintext keys prefixed `deye_cred_` into
/// UserDefaults (and the very first release wrote base64 values under
/// `deye_sec_store_deye_*`). `migrateLegacyValuesIfNeeded()` moves those values into
/// the Keychain once and deletes the legacy keys.
///
/// Ad-hoc signed builds have a code-signing identity derived from the binary hash,
/// so items created by an earlier build may be unreadable after a rebuild. The
/// Keychain backend disables user interaction and reports that as an authorization
/// error instead of showing a system password prompt; see `KeychainClient.swift`.
public struct CredentialStore {
    /// Service name scoping all generic-password items created by the app.
    public static let service = "com.deye.DeyeMacOS.credentials"

    private static let legacyPlainPrefix = "deye_cred_"
    private static let legacyEncodedPrefix = "deye_sec_store_"
    private static let legacyEncodedKeys: [CredentialKey: String] = [
        .appSecret: "deye_app_secret",
        .password: "deye_password",
        .accessToken: "deye_access_token",
    ]

    public let keychain: KeychainClient
    public let defaults: UserDefaults
    public let service: String

    public static let shared = CredentialStore()

    public init(
        keychain: KeychainClient = SystemKeychainClient(),
        defaults: UserDefaults = .standard,
        service: String = CredentialStore.service
    ) {
        self.keychain = keychain
        self.defaults = defaults
        self.service = service
    }

    // MARK: - Keychain access

    public func get(_ key: CredentialKey) throws -> String? {
        try keychain.read(service: service, account: key.rawValue)
    }

    public func save(_ value: String, for key: CredentialKey) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try delete(key)
            return
        }
        try keychain.save(service: service, account: key.rawValue, value: trimmed)
        removeLegacyDefaultsKeys(for: key)
    }

    public func delete(_ key: CredentialKey) throws {
        try keychain.delete(service: service, account: key.rawValue)
        removeLegacyDefaultsKeys(for: key)
    }

    /// Removes every stored credential (all Keychain accounts and any legacy
    /// UserDefaults keys). Deleting an item that does not exist is not an error.
    public func clearAll() throws {
        var firstError: Error?
        for key in CredentialKey.allCases {
            do {
                try keychain.delete(service: service, account: key.rawValue)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        for legacyKey in Self.allLegacyDefaultsKeys {
            defaults.removeObject(forKey: legacyKey)
        }
        if let firstError { throw firstError }
    }

    // MARK: - Legacy UserDefaults migration

    /// Moves any legacy plaintext `deye_cred_*` (and older base64
    /// `deye_sec_store_deye_*`) secrets into Keychain, removes the legacy keys, and
    /// removes legacy non-secret `deye_cred_app_id` / `deye_cred_email` keys.
    ///
    /// Idempotent: once legacy keys are gone, repeated calls perform no Keychain
    /// writes. A legacy key is only deleted after its secret was saved successfully,
    /// so a failed save keeps the value for the next launch and throws the error.
    /// If the Keychain already holds a value for a key (for example after a partial
    /// migration followed by a fresh login or token refresh), the stale legacy key
    /// is deleted without overwriting the newer Keychain value.
    @discardableResult
    public func migrateLegacyValuesIfNeeded() throws -> CredentialMigrationSummary {
        var summary = CredentialMigrationSummary()
        var firstError: Error?

        for key in CredentialKey.secretKeys {
            let plainKey = Self.legacyDefaultsKey(for: key)
            let encodedKey = Self.legacyEncodedDefaultsKey(for: key)
            let hasPlain = defaults.object(forKey: plainKey) != nil
            let hasEncoded = encodedKey.map { defaults.object(forKey: $0) != nil } ?? false
            guard hasPlain || hasEncoded else { continue }

            var rawValue: String?
            var keysToRemove: [String] = []
            if hasPlain {
                rawValue = defaults.string(forKey: plainKey)
                keysToRemove.append(plainKey)
                if let encodedKey, hasEncoded {
                    keysToRemove.append(encodedKey)
                }
            } else if let encodedKey, hasEncoded {
                rawValue = defaults.string(forKey: encodedKey).map(Self.decodeLegacyBase64)
                keysToRemove.append(encodedKey)
            }

            let trimmed = (rawValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                removeLegacyKeys(keysToRemove, summary: &summary)
                continue
            }

            do {
                if try keychain.read(service: service, account: key.rawValue) != nil {
                    // The Keychain already has a newer value (e.g. stored by a later
                    // login or token refresh after a partial migration); drop the
                    // stale legacy copy without overwriting it.
                    removeLegacyKeys(keysToRemove, summary: &summary)
                    continue
                }
                try keychain.save(service: service, account: key.rawValue, value: trimmed)
                removeLegacyKeys(keysToRemove, summary: &summary)
                summary.migratedKeys.append(key)
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        for key in [CredentialKey.appId, .email] {
            let legacyKey = Self.legacyDefaultsKey(for: key)
            if defaults.object(forKey: legacyKey) != nil {
                removeLegacyKeys([legacyKey], summary: &summary)
            }
        }

        if let firstError { throw firstError }
        return summary
    }

    // MARK: - Helpers

    private static var allLegacyDefaultsKeys: [String] {
        CredentialKey.allCases.map(legacyDefaultsKey(for:))
            + CredentialKey.secretKeys.compactMap(legacyEncodedDefaultsKey(for:))
    }

    private static func legacyDefaultsKey(for key: CredentialKey) -> String {
        legacyPlainPrefix + key.rawValue
    }

    private static func legacyEncodedDefaultsKey(for key: CredentialKey) -> String? {
        legacyEncodedKeys[key].map { legacyEncodedPrefix + $0 }
    }

    private static func decodeLegacyBase64(_ raw: String) -> String {
        guard let data = Data(base64Encoded: raw),
              let decoded = String(data: data, encoding: .utf8) else {
            return raw
        }
        return decoded
    }

    private func removeLegacyDefaultsKeys(for key: CredentialKey) {
        defaults.removeObject(forKey: Self.legacyDefaultsKey(for: key))
        if let encodedKey = Self.legacyEncodedDefaultsKey(for: key) {
            defaults.removeObject(forKey: encodedKey)
        }
    }

    private func removeLegacyKeys(_ keys: [String], summary: inout CredentialMigrationSummary) {
        for key in keys {
            defaults.removeObject(forKey: key)
            summary.removedLegacyKeys.append(key)
        }
    }
}
