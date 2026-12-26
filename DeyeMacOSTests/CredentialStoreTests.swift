import Darwin
import XCTest

final class CredentialStoreTests: XCTestCase {
    private final class InMemoryKeychainClient: KeychainClient, @unchecked Sendable {
        private(set) var items: [String: String] = [:]
        private(set) var saveCalls: [(service: String, account: String, value: String)] = []
        private(set) var deleteCalls: [(service: String, account: String)] = []

        var readError: Error?
        var saveError: Error?
        var deleteError: Error?
        var saveErrorsByAccount: [String: Error] = [:]
        var deleteErrorsByAccount: [String: Error] = [:]

        func read(service: String, account: String) throws -> String? {
            if let readError { throw readError }
            return items[key(service: service, account: account)]
        }

        func save(service: String, account: String, value: String) throws {
            saveCalls.append((service, account, value))
            if let error = saveErrorsByAccount[account] ?? saveError { throw error }
            items[key(service: service, account: account)] = value
        }

        func delete(service: String, account: String) throws {
            deleteCalls.append((service, account))
            if let error = deleteErrorsByAccount[account] ?? deleteError { throw error }
            items.removeValue(forKey: key(service: service, account: account))
        }

        func value(service: String, account: String) -> String? {
            items[key(service: service, account: account)]
        }

        private func key(service: String, account: String) -> String {
            service + "\u{0}" + account
        }
    }

    private let suiteName = "com.deye.DeyeMacOSTests.CredentialStore"
    private var defaults: UserDefaults!
    private var keychain: InMemoryKeychainClient!
    private var store: CredentialStore!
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
        keychain = InMemoryKeychainClient()
        store = CredentialStore(keychain: keychain, defaults: defaults)
    }

    override func tearDown() {
        if defaults != nil {
            defaults.removePersistentDomain(forName: suiteName)
            defaults = nil
        }
        store = nil
        keychain = nil
        releaseLock()
        super.tearDown()
    }

    private func releaseLock() {
        guard lockFD >= 0 else { return }
        flock(lockFD, LOCK_UN)
        close(lockFD)
        lockFD = -1
    }

    // MARK: - Save / get / delete

    func testSaveAndGetRoundTripTrimsWhitespace() throws {
        try store.save("  secret-value \n", for: .appSecret)

        XCTAssertEqual(try store.get(.appSecret), "secret-value")
        XCTAssertNil(try store.get(.password))
        XCTAssertEqual(keychain.saveCalls.count, 1)
        XCTAssertEqual(keychain.saveCalls.first?.service, CredentialStore.service)
        XCTAssertEqual(keychain.saveCalls.first?.account, "app_secret")
        XCTAssertEqual(keychain.value(service: CredentialStore.service, account: "app_secret"), "secret-value")
    }

    func testStoreUsesConfiguredServiceName() throws {
        let custom = CredentialStore(keychain: keychain, defaults: defaults, service: "com.example.custom")
        try custom.save("value", for: .accessToken)

        XCTAssertEqual(try custom.get(.accessToken), "value")
        XCTAssertEqual(keychain.value(service: "com.example.custom", account: "access_token"), "value")
        XCTAssertNil(keychain.value(service: CredentialStore.service, account: "access_token"))
    }

    func testSaveEmptyValueDeletesExistingItem() throws {
        try store.save("pass", for: .password)
        XCTAssertEqual(try store.get(.password), "pass")

        try store.save("  \n", for: .password)

        XCTAssertNil(try store.get(.password))
        XCTAssertEqual(keychain.saveCalls.count, 1)
        XCTAssertEqual(keychain.deleteCalls.count, 1)
        XCTAssertEqual(keychain.deleteCalls.first?.account, "password")
    }

    func testSaveEmptyValueWhenMissingDoesNotThrow() throws {
        XCTAssertNoThrow(try store.save("", for: .password))
        XCTAssertNil(try store.get(.password))
    }

    func testDeleteRemovesItemAndDeletingMissingItemSucceeds() throws {
        try store.save("token", for: .accessToken)
        try store.delete(.accessToken)
        XCTAssertNil(try store.get(.accessToken))

        XCTAssertNoThrow(try store.delete(.accessToken))
        XCTAssertEqual(keychain.deleteCalls.count, 2)
    }

    func testGetPropagatesKeychainError() {
        keychain.readError = KeychainError.unexpectedStatus(errSecAuthFailed)

        XCTAssertThrowsError(try store.get(.password)) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecAuthFailed))
        }
    }

    func testSavePropagatesKeychainError() {
        keychain.saveError = KeychainError.unexpectedStatus(errSecMissingEntitlement)

        XCTAssertThrowsError(try store.save("secret", for: .appSecret)) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecMissingEntitlement))
        }
        XCTAssertNil(try? store.get(.appSecret))
    }

    // MARK: - Legacy migration

    func testMigrationMovesLegacyPlaintextSecretsToKeychainAndRemovesLegacyKeys() throws {
        defaults.set("  app-secret  \n", forKey: "deye_cred_app_secret")
        defaults.set("pass", forKey: "deye_cred_password")
        defaults.set("token", forKey: "deye_cred_access_token")
        defaults.set("legacy-app-id", forKey: "deye_cred_app_id")
        defaults.set("legacy@example.com", forKey: "deye_cred_email")
        defaults.set("active-app-id", forKey: "deye_app_id")
        defaults.set("active@example.com", forKey: "deye_email_or_username")

        let summary = try store.migrateLegacyValuesIfNeeded()

        XCTAssertEqual(summary.migratedKeys, [.appSecret, .password, .accessToken])
        XCTAssertEqual(
            Set(summary.removedLegacyKeys),
            Set([
                "deye_cred_app_secret",
                "deye_cred_password",
                "deye_cred_access_token",
                "deye_cred_app_id",
                "deye_cred_email",
            ])
        )
        XCTAssertEqual(try store.get(.appSecret), "app-secret")
        XCTAssertEqual(try store.get(.password), "pass")
        XCTAssertEqual(try store.get(.accessToken), "token")

        for key in [
            "deye_cred_app_secret",
            "deye_cred_password",
            "deye_cred_access_token",
            "deye_cred_app_id",
            "deye_cred_email",
        ] {
            XCTAssertNil(defaults.object(forKey: key), "\(key) should be removed")
        }
        XCTAssertEqual(defaults.string(forKey: "deye_app_id"), "active-app-id")
        XCTAssertEqual(defaults.string(forKey: "deye_email_or_username"), "active@example.com")
    }

    func testMigrationDecodesOlderBase64StoreAndRemovesKeys() throws {
        defaults.set(Data("legacy-secret".utf8).base64EncodedString(), forKey: "deye_sec_store_deye_app_secret")
        defaults.set(Data("legacy-password".utf8).base64EncodedString(), forKey: "deye_sec_store_deye_password")
        defaults.set(Data("legacy-token".utf8).base64EncodedString(), forKey: "deye_sec_store_deye_access_token")

        let summary = try store.migrateLegacyValuesIfNeeded()

        XCTAssertEqual(summary.migratedKeys, [.appSecret, .password, .accessToken])
        XCTAssertEqual(try store.get(.appSecret), "legacy-secret")
        XCTAssertEqual(try store.get(.password), "legacy-password")
        XCTAssertEqual(try store.get(.accessToken), "legacy-token")
        XCTAssertNil(defaults.object(forKey: "deye_sec_store_deye_app_secret"))
        XCTAssertNil(defaults.object(forKey: "deye_sec_store_deye_password"))
        XCTAssertNil(defaults.object(forKey: "deye_sec_store_deye_access_token"))
    }

    func testMigrationPrefersPlainKeyOverOlderBase64KeyAndRemovesBoth() throws {
        defaults.set("new-password", forKey: "deye_cred_password")
        defaults.set(Data("old-password".utf8).base64EncodedString(), forKey: "deye_sec_store_deye_password")

        let summary = try store.migrateLegacyValuesIfNeeded()

        XCTAssertEqual(summary.migratedKeys, [.password])
        XCTAssertEqual(try store.get(.password), "new-password")
        XCTAssertEqual(
            Set(summary.removedLegacyKeys),
            Set(["deye_cred_password", "deye_sec_store_deye_password"])
        )
        XCTAssertNil(defaults.object(forKey: "deye_cred_password"))
        XCTAssertNil(defaults.object(forKey: "deye_sec_store_deye_password"))
    }

    func testMigrationDeletesEmptyLegacyValuesWithoutWritingKeychain() throws {
        defaults.set("", forKey: "deye_cred_app_secret")
        defaults.set("   \n", forKey: "deye_cred_password")
        defaults.set("", forKey: "deye_cred_access_token")
        defaults.set("", forKey: "deye_cred_app_id")
        defaults.set("", forKey: "deye_cred_email")

        let summary = try store.migrateLegacyValuesIfNeeded()

        XCTAssertTrue(summary.migratedKeys.isEmpty)
        XCTAssertEqual(
            Set(summary.removedLegacyKeys),
            Set([
                "deye_cred_app_secret",
                "deye_cred_password",
                "deye_cred_access_token",
                "deye_cred_app_id",
                "deye_cred_email",
            ])
        )
        XCTAssertTrue(keychain.saveCalls.isEmpty)
        XCTAssertTrue(keychain.items.isEmpty)
        XCTAssertNil(try store.get(.appSecret))
        XCTAssertNil(try store.get(.password))
        XCTAssertNil(try store.get(.accessToken))
        XCTAssertNil(defaults.object(forKey: "deye_cred_app_secret"))
        XCTAssertNil(defaults.object(forKey: "deye_cred_password"))
        XCTAssertNil(defaults.object(forKey: "deye_cred_access_token"))
    }

    func testMigrationIsIdempotentAndDoesNotReSave() throws {
        defaults.set("secret", forKey: "deye_cred_app_secret")
        defaults.set("pass", forKey: "deye_cred_password")
        defaults.set("token", forKey: "deye_cred_access_token")

        let first = try store.migrateLegacyValuesIfNeeded()
        XCTAssertEqual(first.migratedKeys, [.appSecret, .password, .accessToken])
        XCTAssertEqual(keychain.saveCalls.count, 3)

        let second = try store.migrateLegacyValuesIfNeeded()

        XCTAssertTrue(second.migratedKeys.isEmpty)
        XCTAssertTrue(second.removedLegacyKeys.isEmpty)
        XCTAssertEqual(keychain.saveCalls.count, 3)
        XCTAssertEqual(try store.get(.appSecret), "secret")
        XCTAssertEqual(try store.get(.password), "pass")
        XCTAssertEqual(try store.get(.accessToken), "token")
    }

    func testMigrationKeepsLegacyKeyWhenKeychainSaveFailsAndRetriesNextRun() throws {
        defaults.set("secret", forKey: "deye_cred_app_secret")
        defaults.set("pass", forKey: "deye_cred_password")
        defaults.set("token", forKey: "deye_cred_access_token")
        keychain.saveErrorsByAccount["password"] = KeychainError.unexpectedStatus(errSecAuthFailed)

        XCTAssertThrowsError(try store.migrateLegacyValuesIfNeeded()) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecAuthFailed))
        }

        XCTAssertEqual(try store.get(.appSecret), "secret")
        XCTAssertNil(try store.get(.password))
        XCTAssertEqual(try store.get(.accessToken), "token")
        XCTAssertNil(defaults.object(forKey: "deye_cred_app_secret"))
        XCTAssertEqual(defaults.string(forKey: "deye_cred_password"), "pass")
        XCTAssertNil(defaults.object(forKey: "deye_cred_access_token"))

        keychain.saveErrorsByAccount.removeValue(forKey: "password")
        let retry = try store.migrateLegacyValuesIfNeeded()

        XCTAssertEqual(retry.migratedKeys, [.password])
        XCTAssertEqual(try store.get(.password), "pass")
        XCTAssertNil(defaults.object(forKey: "deye_cred_password"))
    }

    func testMigrationDoesNotOverwriteExistingKeychainValueAndRemovesLegacyKey() throws {
        try store.save("fresh-secret", for: .appSecret)
        try store.save("fresh-token", for: .accessToken)
        let savesBeforeMigration = keychain.saveCalls.count
        defaults.set("stale-secret", forKey: "deye_cred_app_secret")
        defaults.set(Data("older-stale-secret".utf8).base64EncodedString(), forKey: "deye_sec_store_deye_app_secret")
        defaults.set("stale-token", forKey: "deye_cred_access_token")

        let summary = try store.migrateLegacyValuesIfNeeded()

        XCTAssertTrue(summary.migratedKeys.isEmpty)
        XCTAssertEqual(
            Set(summary.removedLegacyKeys),
            Set([
                "deye_cred_app_secret",
                "deye_sec_store_deye_app_secret",
                "deye_cred_access_token",
            ])
        )
        XCTAssertEqual(try store.get(.appSecret), "fresh-secret")
        XCTAssertEqual(try store.get(.accessToken), "fresh-token")
        XCTAssertEqual(keychain.saveCalls.count, savesBeforeMigration)
        XCTAssertNil(defaults.object(forKey: "deye_cred_app_secret"))
        XCTAssertNil(defaults.object(forKey: "deye_sec_store_deye_app_secret"))
        XCTAssertNil(defaults.object(forKey: "deye_cred_access_token"))
    }

    func testPartialMigrationFollowedByFreshValuesDoesNotOverwriteNewerKeychainValues() throws {
        defaults.set("legacy-secret", forKey: "deye_cred_app_secret")
        defaults.set("legacy-password", forKey: "deye_cred_password")
        defaults.set("legacy-token", forKey: "deye_cred_access_token")
        keychain.saveErrorsByAccount["password"] = KeychainError.unexpectedStatus(errSecAuthFailed)

        XCTAssertThrowsError(try store.migrateLegacyValuesIfNeeded()) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecAuthFailed))
        }
        XCTAssertEqual(try store.get(.appSecret), "legacy-secret")
        XCTAssertEqual(try store.get(.accessToken), "legacy-token")
        XCTAssertEqual(defaults.string(forKey: "deye_cred_password"), "legacy-password")

        // The app keeps running: a fresh login/token refresh stores newer values
        // and clears the superseded legacy copies.
        keychain.saveErrorsByAccount.removeValue(forKey: "password")
        try store.save("new-password", for: .password)
        try store.save("fresh-token", for: .accessToken)
        XCTAssertEqual(try store.get(.password), "new-password")
        XCTAssertEqual(try store.get(.accessToken), "fresh-token")
        XCTAssertNil(defaults.object(forKey: "deye_cred_password"))
        XCTAssertNil(defaults.object(forKey: "deye_cred_access_token"))

        // A stale legacy copy reappears (e.g. another partial migration failure);
        // the next launch must keep the newer Keychain value.
        defaults.set("stale-token", forKey: "deye_cred_access_token")
        let second = try store.migrateLegacyValuesIfNeeded()

        XCTAssertTrue(second.migratedKeys.isEmpty)
        XCTAssertEqual(second.removedLegacyKeys, ["deye_cred_access_token"])
        XCTAssertEqual(try store.get(.password), "new-password")
        XCTAssertEqual(try store.get(.accessToken), "fresh-token")
        XCTAssertNil(defaults.object(forKey: "deye_cred_access_token"))
    }

    func testMigrationKeepsLegacyKeyWhenKeychainReadFails() throws {
        defaults.set("legacy-password", forKey: "deye_cred_password")
        defaults.set("legacy-token", forKey: "deye_cred_access_token")
        keychain.readError = KeychainError.unexpectedStatus(errSecAuthFailed)

        XCTAssertThrowsError(try store.migrateLegacyValuesIfNeeded()) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecAuthFailed))
        }

        XCTAssertEqual(defaults.string(forKey: "deye_cred_password"), "legacy-password")
        XCTAssertEqual(defaults.string(forKey: "deye_cred_access_token"), "legacy-token")
        XCTAssertTrue(keychain.saveCalls.isEmpty)
        XCTAssertTrue(keychain.items.isEmpty)
    }

    func testMigrationWithoutLegacyKeysDoesNothing() throws {
        let summary = try store.migrateLegacyValuesIfNeeded()

        XCTAssertTrue(summary.migratedKeys.isEmpty)
        XCTAssertTrue(summary.removedLegacyKeys.isEmpty)
        XCTAssertTrue(keychain.saveCalls.isEmpty)
        XCTAssertTrue(keychain.deleteCalls.isEmpty)
    }

    // MARK: - clearAll

    func testClearAllRemovesEveryKeychainItemAndLegacyDefaultsKey() throws {
        for key in [CredentialKey.appId, .appSecret, .email, .password, .accessToken] {
            try store.save("value-\(key.rawValue)", for: key)
        }
        let legacyKeys = [
            "deye_cred_app_id",
            "deye_cred_app_secret",
            "deye_cred_email",
            "deye_cred_password",
            "deye_cred_access_token",
            "deye_sec_store_deye_app_secret",
            "deye_sec_store_deye_password",
            "deye_sec_store_deye_access_token",
        ]
        for key in legacyKeys {
            defaults.set("legacy", forKey: key)
        }
        defaults.set("keep-me", forKey: "deye_app_id")

        try store.clearAll()

        XCTAssertTrue(keychain.items.isEmpty)
        XCTAssertEqual(keychain.deleteCalls.count, CredentialKey.allCases.count)
        for key in [CredentialKey.appId, .appSecret, .email, .password, .accessToken] {
            XCTAssertNil(try store.get(key))
        }
        for key in legacyKeys {
            XCTAssertNil(defaults.object(forKey: key), "\(key) should be removed")
        }
        XCTAssertEqual(defaults.string(forKey: "deye_app_id"), "keep-me")
    }

    func testClearAllOnEmptyStoreIsNotAnError() throws {
        XCTAssertNoThrow(try store.clearAll())
        XCTAssertTrue(keychain.items.isEmpty)
    }

    func testClearAllRemovesLegacyKeysAndThrowsWhenKeychainDeleteFails() throws {
        try store.save("secret", for: .appSecret)
        try store.save("pass", for: .password)
        defaults.set("legacy", forKey: "deye_cred_password")
        defaults.set("legacy", forKey: "deye_cred_email")
        keychain.deleteErrorsByAccount["password"] = KeychainError.unexpectedStatus(errSecAuthFailed)

        XCTAssertThrowsError(try store.clearAll()) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecAuthFailed))
        }

        XCTAssertEqual(keychain.deleteCalls.count, CredentialKey.allCases.count)
        XCTAssertNil(try store.get(.appSecret))
        XCTAssertEqual(try store.get(.password), "pass")
        XCTAssertNil(defaults.object(forKey: "deye_cred_password"))
        XCTAssertNil(defaults.object(forKey: "deye_cred_email"))
    }
}
