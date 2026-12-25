// SPDX-License-Identifier: LicenseRef-MITNC-1.0

import Foundation
import KithContracts
import Security

/// macOS Keychain-backed `SecretStore` using `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
public struct KeychainSecretStore: SecretStore, Sendable {
    public static let defaultService = "com.kith.secrets"

    public let service: String
    public let accessGroup: String?

    public init(service: String = defaultService, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func get(forKey key: String) async throws -> String? {
        try SecretKeyValidator.validate(key)
        var query = makeLookupQuery(forKey: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard try Self.classifyLookupStatus(status) else {
            return nil
        }

        guard let data = result as? Data,
              let decoded = String(data: data, encoding: .utf8)
        else {
            throw Self.keychainError(
                operation: "get",
                detail: "Keychain item payload is not valid UTF-8 data."
            )
        }
        return decoded
    }

    public func set(_ value: String, forKey key: String) async throws {
        try SecretKeyValidator.validate(key)
        let encoded = Data(value.utf8)

        let lookupQuery = makeLookupQuery(forKey: key)
        let updateAttributes: [String: Any] = [
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(
            lookupQuery as CFDictionary,
            updateAttributes as CFDictionary
        )

        if updateStatus == errSecItemNotFound {
            let addQuery = makeAddQuery(forKey: key, valueData: encoded)
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            try Self.validateWriteStatus(addStatus, operation: "set/add")
        } else {
            try Self.validateWriteStatus(updateStatus, operation: "set/update")
        }
    }

    public func remove(forKey key: String) async throws {
        try SecretKeyValidator.validate(key)
        let query = makeLookupQuery(forKey: key)
        let status = SecItemDelete(query as CFDictionary)
        try Self.validateDeleteStatus(status)
    }

    public func allKeys() async throws -> Set<String> {
        var query = makeServiceScopeQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard try Self.classifyLookupStatus(status) else {
            return []
        }

        guard let items = result as? [[String: Any]] else {
            throw Self.keychainError(
                operation: "allKeys",
                detail: "Keychain returned unexpected attribute collection format."
            )
        }

        var keys = Set<String>()
        for item in items {
            if let account = item[kSecAttrAccount as String] as? String {
                keys.insert(account)
            }
        }
        return keys
    }

    // MARK: - Pure Query Builders & Status Mappers (Testable Without Host Keychain Mutation)

    public func makeServiceScopeQuery() -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let accessGroup, !accessGroup.isEmpty {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    public func makeLookupQuery(forKey key: String) -> [String: Any] {
        var query = makeServiceScopeQuery()
        query[kSecAttrAccount as String] = key
        return query
    }

    public func makeAddQuery(forKey key: String, valueData: Data) -> [String: Any] {
        var query = makeLookupQuery(forKey: key)
        query[kSecValueData as String] = valueData
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return query
    }

    /// Maps Keychain lookup `OSStatus`: `errSecSuccess` -> true, `errSecItemNotFound` -> false, others throw.
    public static func classifyLookupStatus(_ status: OSStatus) throws -> Bool {
        switch status {
        case errSecSuccess:
            return true
        case errSecItemNotFound:
            return false
        default:
            throw keychainError(
                operation: "lookup",
                detail: "Keychain lookup failed with OSStatus \(status)."
            )
        }
    }

    public static func validateWriteStatus(_ status: OSStatus, operation: String) throws {
        guard status == errSecSuccess else {
            throw keychainError(
                operation: operation,
                detail: "Keychain \(operation) failed with OSStatus \(status)."
            )
        }
    }

    public static func validateDeleteStatus(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess, errSecItemNotFound:
            return
        default:
            throw keychainError(
                operation: "delete",
                detail: "Keychain delete failed with OSStatus \(status)."
            )
        }
    }

    private static func keychainError(operation: String, detail: String) -> KithDomainError {
        KithDomainError(
            code: .secretStoreFailure,
            userFacingSummaryKey: "error.secret.keychain_\(operation)",
            diagnosticDetail: detail
        )
    }
}
