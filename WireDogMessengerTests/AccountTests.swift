import XCTest
@testable import WireDogMessenger

final class DeviceAccountTests: XCTestCase {
    /// The sizes the server accepts.
    func testRegistrationMatchesWhatTheServerAccepts() throws {
        let registration = try DeviceAccount.generate().registration
        XCTAssertEqual(registration.identityKey.count, 33)
        XCTAssertEqual(registration.deliveryKey.count, 16)
        XCTAssertEqual(registration.deviceSecret.count, 32)
        XCTAssertTrue((1...16383).contains(registration.registrationId))
        XCTAssertEqual(registration.signedKey.publicKey.count, 33)
        XCTAssertEqual(registration.signedKey.signature?.count, 64)
        for key in [registration.lastResortKey] + registration.postQuantumKeys {
            XCTAssertEqual(key.publicKey.count, 1569)
            XCTAssertEqual(key.signature?.count, 64)
        }
        XCTAssertTrue(registration.oneTimeKeys.allSatisfy { $0.publicKey.count == 33 && $0.signature == nil })

        // Throwaway keys, saved with the test results to try against a real server.
        let attachment = XCTAttachment(data: try JSONEncoder().encode(registration),
                                       uniformTypeIdentifier: "public.json")
        attachment.name = "registration.json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testKeychainKeepsAndForgets() throws {
        let store = KeychainStore(service: "com.wiredog.messenger.tests")
        addTeardownBlock { try? store.delete() }
        let account = try JSONEncoder().encode(DeviceAccount.generate())
        try store.save(account)
        try store.save(account)
        XCTAssertEqual(try store.load(), account)
        try store.delete()
        XCTAssertNil(try store.load())
    }
}
