import Security
import XCTest
@testable import MatKit

final class KeychainStoreTests: XCTestCase {
    func testTheDefaultStaysReadableAfterTheFirstUnlock() {
        let store = KeychainStore(service: "info.schmoldt.test", accessGroup: "group.info.schmoldt.test")
        XCTAssertEqual(store.accessible, .afterFirstUnlock)
        XCTAssertEqual(store.accessible.attribute as String, kSecAttrAccessibleAfterFirstUnlock as String)
    }

    func testAnItemCanBeKeptOnThisDeviceOnly() {
        let store = KeychainStore(service: "info.schmoldt.matgate.vault", accessGroup: "group.info.schmoldt.matgate", accessible: .afterFirstUnlockThisDeviceOnly)
        XCTAssertEqual(store.accessible.attribute as String, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(KeychainStore.Accessibility.whenUnlockedThisDeviceOnly.attribute as String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    }
}
