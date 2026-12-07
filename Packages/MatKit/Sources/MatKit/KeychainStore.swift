import Foundation
import Security

/// Secrets (the token of a device) in the keychain, readable after the first unlock – a backup in the background needs them – and, with an access group (the
/// app group), shared with the extensions of the app. Where the group is not granted (a build signed to run locally) the item is kept for the app alone.
public struct KeychainStore: Sendable {
    public let service: String
    public let accessGroup: String?

    public init(service: String, accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    public func read(_ account: String) -> String? {
        for group in groups {
            var query = base(account, group: group)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data, let text = String(data: data, encoding: .utf8) {
                return text
            }
        }

        return nil
    }

    @discardableResult
    public func write(_ value: String, account: String) -> Bool {
        delete(account)
        for group in groups {
            var query = base(account, group: group)
            query[kSecValueData as String] = Data(value.utf8)
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let status = SecItemAdd(query as CFDictionary, nil)
            if status == errSecSuccess {
                return true
            }

            if status != errSecMissingEntitlement {
                return false
            }
        }

        return false
    }

    public func delete(_ account: String) {
        for group in groups {
            SecItemDelete(base(account, group: group) as CFDictionary)
        }
    }

    private var groups: [String?] {
        accessGroup == nil ? [nil] : [accessGroup, nil]
    }

    private func base(_ account: String, group: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group {
            query[kSecAttrAccessGroup as String] = group
        }

        return query
    }
}
