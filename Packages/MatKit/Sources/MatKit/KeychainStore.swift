import Foundation
import Security

/// Secrets (the token of a device) in the keychain, readable after the first unlock – a backup in the background needs them – and, with an access group (the
/// app group), shared with the extensions of the app. Where the group is not granted (a build signed to run locally) the item is kept for the app alone.
/// `accessible` says when an item can be read and whether it may leave the device (a backup, a new iPhone); the default stays as it always was.
public struct KeychainStore: Sendable {
    /// When an item can be read (`kSecAttrAccessible…`).
    public enum Accessibility: String, Sendable, CaseIterable {
        /// After the first unlock since the start, also in the background; it moves with a backup to a new device (the default).
        case afterFirstUnlock
        /// The same, but it never leaves this device (MatGate's tokens and passwords: a restored backup asks for them again).
        case afterFirstUnlockThisDeviceOnly
        /// Only while the device is unlocked.
        case whenUnlocked
        /// Only while the device is unlocked, never leaving it.
        case whenUnlockedThisDeviceOnly

        /// The value of `kSecAttrAccessible`.
        public var attribute: CFString {
            switch self {
            case .afterFirstUnlock: return kSecAttrAccessibleAfterFirstUnlock
            case .afterFirstUnlockThisDeviceOnly: return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            case .whenUnlocked: return kSecAttrAccessibleWhenUnlocked
            case .whenUnlockedThisDeviceOnly: return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
        }
    }

    public let service: String
    public let accessGroup: String?
    public let accessible: Accessibility

    public init(service: String, accessGroup: String? = nil, accessible: Accessibility = .afterFirstUnlock) {
        self.service = service
        self.accessGroup = accessGroup
        self.accessible = accessible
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
            query[kSecAttrAccessible as String] = accessible.attribute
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
