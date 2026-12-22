import XCTest
@testable import WireDogMessenger

/// The pins live in Info.plist, where a slip is silent: the app would connect to anything the phone trusts.
final class ServerPinningTests: XCTestCase {
    private func pins(_ bundle: Bundle) -> [String: [[String: String]]] {
        let security = bundle.object(forInfoDictionaryKey: "NSAppTransportSecurity") as? [String: Any]
        let domains = security?["NSPinnedDomains"] as? [String: [String: Any]] ?? [:]
        return domains.compactMapValues { $0["NSPinnedCAIdentities"] as? [[String: String]] }
    }

    func testTheServerIsPinned() {
        let app = pins(.main)
        for host in ["wpmconnect.wiredogvpn.com", TransparencyTrust.intHost] {
            let hashes = (app[host] ?? []).compactMap { $0["SPKI-SHA256-BASE64"] }
            XCTAssertEqual(hashes.count, 8, host)
            XCTAssertTrue(hashes.allSatisfy { Data(base64Encoded: $0)?.count == 32 }, host)
        }
        // A build that points at another server over HTTPS would be unpinned without anyone noticing.
        if let server = ServerConfig.apiBaseURL, server.scheme == "https" {
            XCTAssertNotNil(app[server.host ?? ""], "No pins for the server this build uses")
        }
    }

    @MainActor
    func testTheNameAndHandleAreNotSavedInTheClear() throws {
        let suite = "profile-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Recognisable", forKey: "displayName")
        defaults.set("recognisable.bcdf1234", forKey: "handle")

        // What an earlier test build saved is read, sealed and removed, and reads back the next time.
        for _ in 0..<2 {
            let model = AppModel(backend: UnconnectedBackend(), defaults: defaults)
            XCTAssertEqual(model.profile, Profile(displayName: "Recognisable", handle: "recognisable.bcdf1234"))
        }
        let saved = try XCTUnwrap(defaults.persistentDomain(forName: suite))
        XCTAssertNil(saved["displayName"])
        XCTAssertNil(saved["handle"])
        for case let data as Data in saved.values {
            XCTAssertNil(data.range(of: Data("recognisable".utf8)))
        }
    }

    func testTheExtensionsPinTheSame() throws {
        let folder = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
        for name in ["NotificationService.appex", "ShareExtension.appex"] {
            let bundle = try XCTUnwrap(Bundle(url: folder.appending(path: name)))
            XCTAssertEqual(pins(bundle), pins(.main), name)
        }
    }
}
