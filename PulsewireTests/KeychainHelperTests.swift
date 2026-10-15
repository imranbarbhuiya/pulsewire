import Testing
import Foundation
@testable import Pulsewire

struct KeychainHelperTests {
    @Test func storeOverwriteAndDelete() throws {
        let key = "test.\(UUID())"
        let keychain = KeychainHelper.shared
        defer { try? keychain.delete(key: key) }
        #expect(try keychain.retrieve(key: key) == nil)
        try keychain.store(key: key, value: "synthetic-first")
        #expect(try keychain.retrieve(key: key) == "synthetic-first")
        try keychain.store(key: key, value: "synthetic-second")
        #expect(try keychain.retrieve(key: key) == "synthetic-second")
        try keychain.delete(key: key)
        #expect(try keychain.retrieve(key: key) == nil)
        try keychain.delete(key: key)
    }
}
