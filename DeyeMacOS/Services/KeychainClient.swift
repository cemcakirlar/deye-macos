import Foundation
import Security

/// Errors surfaced by the Keychain wrapper.
public enum KeychainError: Error, Equatable, LocalizedError, Sendable {
    case unexpectedStatus(OSStatus)
    case invalidData
    case restoreFailed(writeStatus: OSStatus, restoreStatus: OSStatus)

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
            return "Keychain hatası (\(status)): \(detail)"
        case .invalidData:
            return "Keychain verisi okunamadı."
        case .restoreFailed(let writeStatus, let restoreStatus):
            let writeDetail = SecCopyErrorMessageString(writeStatus, nil) as String? ?? "unknown error"
            let restoreDetail = SecCopyErrorMessageString(restoreStatus, nil) as String? ?? "unknown error"
            return "Keychain kaydı güncellenemedi (\(writeStatus): \(writeDetail)); önceki değer geri yüklenemedi (\(restoreStatus): \(restoreDetail))."
        }
    }

    /// True when the legacy file-based keychain refused access (for example because an
    /// ad-hoc signed build changed its cdhash since the item was created).
    public var isAuthorizationFailure: Bool {
        guard case .unexpectedStatus(let status) = self else { return false }
        return status == errSecAuthFailed || status == errSecInteractionNotAllowed
    }
}

/// Raw Security-framework operations, injectable so the wrapper can be tested without
/// touching the real Keychain.
public protocol KeychainItemBackend: Sendable {
    func add(_ attributes: [String: Any]) -> OSStatus
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: CFTypeRef?)
    func delete(_ query: [String: Any]) -> OSStatus
}

/// Production backend backed by `SecItemAdd` / `SecItemCopyMatching` / `SecItemDelete`.
///
/// Uses the default macOS file-based keychain (the data protection keychain requires
/// restricted keychain-access-groups entitlements that ad-hoc local builds cannot get).
/// The file-based keychain ignores `kSecAttrAccessible*`, so the wrapper does not set
/// it. User interaction is disabled before every call so an ACL mismatch returns
/// `errSecAuthFailed` instead of blocking the menu-bar app on a system password prompt.
public struct SystemKeychainBackend: KeychainItemBackend {
    public init() {}

    public func add(_ attributes: [String: Any]) -> OSStatus {
        suppressUserInteraction()
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    public func copyMatching(_ query: [String: Any]) -> (status: OSStatus, result: CFTypeRef?) {
        suppressUserInteraction()
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    public func delete(_ query: [String: Any]) -> OSStatus {
        suppressUserInteraction()
        return SecItemDelete(query as CFDictionary)
    }

    private func suppressUserInteraction() {
        _ = SecKeychainSetUserInteractionAllowed(false)
    }
}

/// High-level string Keychain API used by `CredentialStore`.
public protocol KeychainClient: Sendable {
    func read(service: String, account: String) throws -> String?
    func save(service: String, account: String, value: String) throws
    func delete(service: String, account: String) throws
}

/// Maps `CredentialStore` operations onto generic-password Keychain items.
public struct SystemKeychainClient: KeychainClient {
    private let backend: KeychainItemBackend

    public init(backend: KeychainItemBackend = SystemKeychainBackend()) {
        self.backend = backend
    }

    public func read(service: String, account: String) throws -> String? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        let (status, result) = backend.copyMatching(query)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let value = String(data: data, encoding: .utf8) else {
                throw KeychainError.invalidData
            }
            return value
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public func save(service: String, account: String, value: String) throws {
        let query = baseQuery(service: service, account: account)
        var attributes = query
        attributes[kSecValueData as String] = Data(value.utf8)

        let addStatus = backend.add(attributes)
        switch addStatus {
        case errSecSuccess:
            return
        case errSecDuplicateItem:
            try replaceExistingItem(query: query, attributes: attributes)
        default:
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }

    /// Delete + re-add instead of `SecItemUpdate`: updating keeps the item's legacy
    /// ACL bound to the old binary, while re-adding binds it to the current one
    /// (so a rebuilt ad-hoc app can read what it just wrote). The previous bytes are
    /// read first so a failed re-add can restore them. If the old item is unreadable
    /// because of an authorization failure (for example after an ad-hoc rebuild), it
    /// cannot be restored anyway and replacement proceeds so the user can sign in
    /// again; other backup-read errors abort before deleting anything.
    private func replaceExistingItem(query: [String: Any], attributes: [String: Any]) throws {
        let existingData: Data?
        do {
            existingData = try readData(query: query)
        } catch let error as KeychainError where error.isAuthorizationFailure {
            existingData = nil
        } catch {
            throw error
        }
        let deleteStatus = backend.delete(query)
        guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(deleteStatus)
        }
        let readdStatus = backend.add(attributes)
        guard readdStatus == errSecSuccess else {
            let readdError = KeychainError.unexpectedStatus(readdStatus)
            guard let existingData else { throw readdError }
            var restoreAttributes = query
            restoreAttributes[kSecValueData as String] = existingData
            let restoreStatus = backend.add(restoreAttributes)
            guard restoreStatus == errSecSuccess else {
                throw KeychainError.restoreFailed(writeStatus: readdStatus, restoreStatus: restoreStatus)
            }
            throw readdError
        }
    }

    private func readData(query: [String: Any]) throws -> Data {
        var readQuery = query
        readQuery[kSecReturnData as String] = true
        readQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = backend.copyMatching(readQuery)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                throw KeychainError.invalidData
            }
            return data
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public func delete(service: String, account: String) throws {
        let status = backend.delete(baseQuery(service: service, account: account))
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    private func baseQuery(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword as String,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
