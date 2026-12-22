import XCTest
import LibSignalClient
@testable import WireDogMessenger

/// A server that can't vouch for senders.
private final class NoCertificates: URLProtocol {
    nonisolated(unsafe) static var paths: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        Self.paths.append(path)
        let status = path.hasSuffix("sender-certificate") ? 503 : 200
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class MemoryStore: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

/// A server that hands out a certificate and counts how often it is asked.
private final class Certificates: URLProtocol {
    nonisolated(unsafe) static var asked = 0
    nonisolated(unsafe) static var certificate = Data()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = Data("{}".utf8)
        if request.url!.path.hasSuffix("sender-certificate") {
            Self.asked += 1
            body = Data(#"{"certificate":"\#(Self.certificate.base64EncodedString())","expiresAt":0}"#.utf8)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class SenderCertificateTests: XCTestCase {
    private let root = IdentityKeyPair.generate()
    private var account: DeviceAccount!
    private let store = MemoryStore(), key = MemoryStore()
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    override func setUpWithError() throws {
        account = try DeviceAccount.generate()
        account.accountID = UUID().uuidString.lowercased()
        store.data = try JSONEncoder().encode(account)
        Certificates.asked = 0
        Certificates.certificate = try certificate(hours: 24)
    }

    private func certificate(hours: Double) throws -> Data {
        let server = IdentityKeyPair.generate()
        let signer = try ServerCertificate(keyId: 1, publicKey: server.publicKey, trustRoot: root.privateKey)
        let identity = try IdentityKeyPair(bytes: account.identityKeyPair)
        return try SenderCertificate(sender: SealedSenderAddress(e164: nil, uuidString: account.accountID!, deviceId: 1),
                                     publicKey: identity.publicKey,
                                     expiration: UInt64((Date().timeIntervalSince1970 + hours * 3_600) * 1_000),
                                     signerCertificate: signer, signerKey: server.privateKey).serialize()
    }

    /// A fresh one each time, as when the app or an extension starts.
    private func messenger() -> ServerMessenger {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Certificates.self]
        let accounts = ServerAccounts(baseURL: URL(string: "https://example.test")!, store: store,
                                      session: URLSession(configuration: configuration))
        return ServerMessenger(accounts: accounts, stateFile: folder.appending(path: "p.json"),
                               vault: LocalVault(keyStore: key), trustRoot: root.publicKey)
    }

    /// The send itself fails (there is no one to send to); only the certificate matters here.
    private func trySending(_ messenger: ServerMessenger) async {
        try? await messenger.send(Payload(kind: .text, text: "hello", id: UUID().uuidString), to: UUID().uuidString.lowercased())
    }

    func testTheCertificateIsAskedForOnceAcrossStarts() async throws {
        await trySending(messenger())
        await trySending(messenger())
        await trySending(messenger())
        XCTAssertEqual(Certificates.asked, 1)
        let saved = try Data(contentsOf: folder.appending(path: "sender-certificate"))
        XCTAssertNil(saved.range(of: Certificates.certificate), "Not saved in the clear")
    }

    func testOneThatIsNearlyOutIsReplaced() async throws {
        Certificates.certificate = try certificate(hours: 0.5)
        await trySending(messenger())
        await trySending(messenger())
        XCTAssertEqual(Certificates.asked, 2)
    }

    func testSigningOutThrowsItAway() async throws {
        let first = messenger()
        await trySending(first)
        first.reset()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "sender-certificate").path))
    }
}

@MainActor
final class SealedOnlyTests: XCTestCase {
    func testNothingIsSentWhenTheServerCannotVouchForTheSender() async throws {
        NoCertificates.paths = []
        var account = try DeviceAccount.generate()
        account.accountID = UUID().uuidString.lowercased()
        let store = MemoryStore()
        store.data = try JSONEncoder().encode(account)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoCertificates.self]
        let accounts = ServerAccounts(baseURL: URL(string: "https://example.test")!, store: store,
                                      session: URLSession(configuration: configuration))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let messenger = ServerMessenger(accounts: accounts, stateFile: folder.appending(path: "p.json"),
                                        vault: LocalVault(keyStore: MemoryStore()))
        do {
            try await messenger.send(Payload(kind: .text, text: "hello", id: UUID().uuidString), to: UUID().uuidString.lowercased())
            XCTFail("A message must not go out unsealed")
        } catch {
            XCTAssertEqual(error as? AccountError, .cannotSendSecurely)
            XCTAssertTrue(error.localizedDescription.contains("securely"))
        }
        XCTAssertFalse(NoCertificates.paths.contains { $0.hasSuffix("/messages") }, "Nothing was posted")
        XCTAssertFalse(NoCertificates.paths.contains { $0.hasSuffix("keys/bundle") }, "No keys were even fetched")
    }
}
