import XCTest
import Security

final class KeychainClientTests: XCTestCase {
    private final class FakeBackend: KeychainItemBackend, @unchecked Sendable {
        private var storage: [String: Data] = [:]

        var addStatusQueue: [OSStatus] = []
        var forcedCopyStatus: OSStatus?
        var forcedDeleteStatus: OSStatus?

        private(set) var addCalls = 0
        private(set) var copyCalls = 0
        private(set) var deleteCalls = 0
        private(set) var lastAddAttributes: [String: Any]?

        func seed(service: String, account: String, data: Data) {
            storage[storageKey(service: service, account: account)] = data
        }

        func storedData(service: String, account: String) -> Data? {
            storage[storageKey(service: service, account: account)]
        }

        func add(_ attributes: [String: Any]) -> OSStatus {
            addCalls += 1
            lastAddAttributes = attributes
            if !addStatusQueue.isEmpty {
                return addStatusQueue.removeFirst()
            }
            guard attributes[kSecClass as String] as? String == kSecClassGenericPassword as String,
                  let service = attributes[kSecAttrService as String] as? String,
                  let account = attributes[kSecAttrAccount as String] as? String,
                  let data = attributes[kSecValueData as String] as? Data else {
                return errSecParam
            }
            let key = storageKey(service: service, account: account)
            if storage[key] != nil {
                return errSecDuplicateItem
            }
            storage[key] = data
            return errSecSuccess
        }

        func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: CFTypeRef?) {
            copyCalls += 1
            if let forcedCopyStatus {
                return (forcedCopyStatus, nil)
            }
            guard let service = query[kSecAttrService as String] as? String,
                  let account = query[kSecAttrAccount as String] as? String else {
                return (errSecParam, nil)
            }
            guard let data = storage[storageKey(service: service, account: account)] else {
                return (errSecItemNotFound, nil)
            }
            return (errSecSuccess, data as NSData)
        }

        func delete(_ query: [String: Any]) -> OSStatus {
            deleteCalls += 1
            if let forcedDeleteStatus {
                return forcedDeleteStatus
            }
            guard let service = query[kSecAttrService as String] as? String,
                  let account = query[kSecAttrAccount as String] as? String else {
                return errSecParam
            }
            let key = storageKey(service: service, account: account)
            guard storage.removeValue(forKey: key) != nil else {
                return errSecItemNotFound
            }
            return errSecSuccess
        }

        private func storageKey(service: String, account: String) -> String {
            service + "\u{0}" + account
        }
    }

    private let service = "com.deye.DeyeMacOSTests.credentials"

    func testSaveStoresGenericPasswordWithServiceAndAccount() throws {
        let backend = FakeBackend()
        let client = SystemKeychainClient(backend: backend)

        try client.save(service: service, account: "app_secret", value: "top-secret")

        let attributes = try XCTUnwrap(backend.lastAddAttributes)
        XCTAssertEqual(attributes[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(attributes[kSecAttrService as String] as? String, service)
        XCTAssertEqual(attributes[kSecAttrAccount as String] as? String, "app_secret")
        XCTAssertNil(attributes[kSecAttrAccessible as String],
                     "file-based keychain ignores kSecAttrAccessible, so it must not be set")
        XCTAssertEqual(attributes[kSecValueData as String] as? Data, Data("top-secret".utf8))
        XCTAssertEqual(try client.read(service: service, account: "app_secret"), "top-secret")
    }

    func testItemsAreScopedByServiceAndAccount() throws {
        let backend = FakeBackend()
        let client = SystemKeychainClient(backend: backend)

        try client.save(service: service, account: "password", value: "account-a")
        try client.save(service: service + ".other", account: "password", value: "account-b")
        try client.save(service: service, account: "access_token", value: "token")

        XCTAssertEqual(try client.read(service: service, account: "password"), "account-a")
        XCTAssertEqual(try client.read(service: service + ".other", account: "password"), "account-b")
        XCTAssertEqual(try client.read(service: service, account: "access_token"), "token")
    }

    func testSavingExistingAccountDeletesAndReAddsItem() throws {
        let backend = FakeBackend()
        let client = SystemKeychainClient(backend: backend)

        try client.save(service: service, account: "password", value: "old")
        try client.save(service: service, account: "password", value: "new")

        XCTAssertEqual(backend.addCalls, 3)
        XCTAssertEqual(backend.deleteCalls, 1)
        XCTAssertEqual(try client.read(service: service, account: "password"), "new")
    }

    func testSavePropagatesUnexpectedAddError() {
        let backend = FakeBackend()
        backend.addStatusQueue = [errSecMissingEntitlement]
        let client = SystemKeychainClient(backend: backend)

        XCTAssertThrowsError(try client.save(service: service, account: "app_secret", value: "x")) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecMissingEntitlement))
        }
        XCTAssertNil(try? client.read(service: service, account: "app_secret"))
        XCTAssertEqual(backend.deleteCalls, 0)
    }

    func testSaveDuplicatePropagatesDeleteFailure() throws {
        let backend = FakeBackend()
        let client = SystemKeychainClient(backend: backend)
        try client.save(service: service, account: "password", value: "old")

        backend.forcedDeleteStatus = errSecAuthFailed
        XCTAssertThrowsError(try client.save(service: service, account: "password", value: "new")) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecAuthFailed))
        }
        XCTAssertEqual(backend.addCalls, 2)
    }

    func testSaveDuplicatePropagatesReAddFailureAndRestoresPreviousValue() throws {
        let backend = FakeBackend()
        let client = SystemKeychainClient(backend: backend)
        try client.save(service: service, account: "password", value: "old")

        backend.addStatusQueue = [errSecDuplicateItem, errSecParam]
        XCTAssertThrowsError(try client.save(service: service, account: "password", value: "new")) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecParam))
        }
        XCTAssertEqual(backend.deleteCalls, 1)
        // initial add, duplicate add, failed re-add, restore add
        XCTAssertEqual(backend.addCalls, 4)
        XCTAssertEqual(try client.read(service: service, account: "password"), "old")
    }

    func testSaveDuplicateReplacesStaleUnreadableItemAfterRebuild() throws {
        for copyStatus in [errSecAuthFailed, errSecInteractionNotAllowed] {
            let backend = FakeBackend()
            let client = SystemKeychainClient(backend: backend)
            try client.save(service: service, account: "password", value: "old")

            // Rebuilt ad-hoc binary: the item still exists (duplicate) but its ACL no
            // longer authorizes reads. Replacement must still proceed so the user can
            // sign in again.
            backend.forcedCopyStatus = copyStatus
            XCTAssertNoThrow(try client.save(service: service, account: "password", value: "new"))
            XCTAssertEqual(backend.deleteCalls, 1)
            // initial add, duplicate add, replacement add
            XCTAssertEqual(backend.addCalls, 3)

            backend.forcedCopyStatus = nil
            XCTAssertEqual(try client.read(service: service, account: "password"), "new",
                           "status \(copyStatus)")
        }
    }

    func testSaveDuplicateDoesNotDeleteWhenBackupReadFailsWithUnexpectedError() throws {
        let backend = FakeBackend()
        let client = SystemKeychainClient(backend: backend)
        try client.save(service: service, account: "password", value: "old")

        backend.forcedCopyStatus = errSecParam
        XCTAssertThrowsError(try client.save(service: service, account: "password", value: "new")) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecParam))
        }
        XCTAssertEqual(backend.deleteCalls, 0)
        backend.forcedCopyStatus = nil
        XCTAssertEqual(try client.read(service: service, account: "password"), "old")
    }

    func testSaveDuplicateReportsRestoreFailure() throws {
        let backend = FakeBackend()
        let client = SystemKeychainClient(backend: backend)
        try client.save(service: service, account: "password", value: "old")

        backend.addStatusQueue = [errSecDuplicateItem, errSecParam, errSecAuthFailed]
        XCTAssertThrowsError(try client.save(service: service, account: "password", value: "new")) { error in
            XCTAssertEqual(
                error as? KeychainError,
                .restoreFailed(writeStatus: errSecParam, restoreStatus: errSecAuthFailed)
            )
        }
        XCTAssertEqual(backend.deleteCalls, 1)
        // initial add, duplicate add, failed re-add, failed restore add
        XCTAssertEqual(backend.addCalls, 4)
        XCTAssertNil(try client.read(service: service, account: "password"))
    }

    func testReadMissingItemReturnsNil() throws {
        let backend = FakeBackend()
        let client = SystemKeychainClient(backend: backend)

        XCTAssertNil(try client.read(service: service, account: "missing"))
    }

    func testReadPropagatesUnexpectedError() {
        let backend = FakeBackend()
        backend.forcedCopyStatus = errSecAuthFailed
        let client = SystemKeychainClient(backend: backend)

        XCTAssertThrowsError(try client.read(service: service, account: "password")) { error in
            let keychainError = error as? KeychainError
            XCTAssertEqual(keychainError, .unexpectedStatus(errSecAuthFailed))
            XCTAssertEqual(keychainError?.isAuthorizationFailure, true)
        }
    }

    func testReadRejectsNonUTF8Data() {
        let backend = FakeBackend()
        backend.seed(service: service, account: "password", data: Data([0xFF, 0xFE]))
        let client = SystemKeychainClient(backend: backend)

        XCTAssertThrowsError(try client.read(service: service, account: "password")) { error in
            XCTAssertEqual(error as? KeychainError, .invalidData)
        }
    }

    func testDeleteMissingItemIsNotAnError() {
        let backend = FakeBackend()
        let client = SystemKeychainClient(backend: backend)

        XCTAssertNoThrow(try client.delete(service: service, account: "missing"))
        XCTAssertEqual(backend.deleteCalls, 1)
    }

    func testDeletePropagatesUnexpectedError() {
        let backend = FakeBackend()
        backend.forcedDeleteStatus = errSecAuthFailed
        let client = SystemKeychainClient(backend: backend)

        XCTAssertThrowsError(try client.delete(service: service, account: "password")) { error in
            XCTAssertEqual(error as? KeychainError, .unexpectedStatus(errSecAuthFailed))
        }
    }
}
