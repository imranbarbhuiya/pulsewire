import XCTest
@testable import Pulsewire

final class KeychainHelperTests: XCTestCase {
    let keychain = KeychainHelper.shared
    let testKey = "test.token.\(UUID().uuidString)"
    
    override func tearDown() {
        keychain.delete(key: testKey)
        super.tearDown()
    }
    
    func testStoreAndRetrieve() {
        let testValue = "fake-token-abc123"
        
        keychain.store(key: testKey, value: testValue)
        let retrieved = keychain.retrieve(key: testKey)
        
        XCTAssertEqual(retrieved, testValue)
    }
    
    func testRetrieveNonexistent() {
        let retrieved = keychain.retrieve(key: "nonexistent.key.\(UUID().uuidString)")
        XCTAssertNil(retrieved)
    }
    
    func testOverwrite() {
        let firstValue = "first-token"
        let secondValue = "second-token"
        
        keychain.store(key: testKey, value: firstValue)
        keychain.store(key: testKey, value: secondValue)
        let retrieved = keychain.retrieve(key: testKey)
        
        XCTAssertEqual(retrieved, secondValue)
    }
    
    func testDelete() {
        let testValue = "token-to-delete"
        
        keychain.store(key: testKey, value: testValue)
        XCTAssertNotNil(keychain.retrieve(key: testKey))
        
        keychain.delete(key: testKey)
        XCTAssertNil(keychain.retrieve(key: testKey))
    }
}
