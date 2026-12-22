import CryptoKit
import XCTest
@testable import WireDogMessenger

/// Stands in for the server, and keeps what the app sent it.
private final class AttestServer: URLProtocol {
    nonisolated(unsafe) static var challengeStatus = 200
    nonisolated(unsafe) static var challengeBody = #"{"required":false}"#
    nonisolated(unsafe) static var accountStatus = 201
    nonisolated(unsafe) static var seen: [(path: String, body: Data?)] = []

    static func reset() {
        challengeStatus = 200
        challengeBody = #"{"required":false}"#
        accountStatus = 201
        seen = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url!.path
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            body = data
        }
        Self.seen.append((path, body))
        let (status, reply): (Int, String) = path.hasSuffix("attest/challenge")
            ? (Self.challengeStatus, Self.challengeBody)
            : (Self.accountStatus, #"{"accountId":"00000000-0000-4000-8000-000000000001"}"#)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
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

private final class FakeAttester: DeviceAttester {
    var challenges: [Data] = []
    var failure: Error?
    func prove(challenge: Data) async throws -> AttestationProof {
        challenges.append(challenge)
        if let failure { throw failure }
        return AttestationProof(keyId: Data(repeating: 1, count: 32), object: Data("proof \(challenges.count)".utf8), challenge: challenge)
    }
}

final class AttestationTests: XCTestCase {
    private let challenge = Data((0..<56).map { UInt8($0) })

    override func setUp() { AttestServer.reset() }

    private func accounts(_ attester: FakeAttester) -> ServerAccounts {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AttestServer.self]
        return ServerAccounts(baseURL: URL(string: "https://example.test")!, store: MemoryStore(),
                              session: URLSession(configuration: configuration), attester: attester)
    }

    private func requireProof() {
        AttestServer.challengeBody = #"{"required":true,"challenge":"\#(challenge.base64EncodedString())"}"#
    }

    private func signupBody() throws -> [String: Any] {
        let body = try XCTUnwrap(AttestServer.seen.last(where: { $0.path.hasSuffix("/accounts") })?.body)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    func testNoProofIsMadeWhenTheServerDoesNotAskForIt() async throws {
        let attester = FakeAttester()
        try await accounts(attester).claim(handle: "name.bcdf1234")
        XCTAssertTrue(attester.challenges.isEmpty)
        XCTAssertNil(try signupBody()["attestation"])
        XCTAssertNotNil(try signupBody()["identityKey"], "The registration itself is as before")
    }

    func testTheProofIsMadeForTheServersChallengeAndSentWithTheSignup() async throws {
        requireProof()
        let attester = FakeAttester()
        try await accounts(attester).claim(handle: "name.bcdf1234")
        XCTAssertEqual(attester.challenges, [challenge])
        let body = try signupBody()
        let proof = try XCTUnwrap(body["attestation"] as? [String: String])
        XCTAssertEqual(proof["keyId"], Data(repeating: 1, count: 32).base64EncodedString())
        XCTAssertEqual(proof["challenge"], challenge.base64EncodedString())
        XCTAssertEqual(proof["object"], Data("proof 1".utf8).base64EncodedString())
        // The registration is at the top level, next to it, exactly as the server reads it.
        for key in ["identityKey", "deliveryKey", "deviceSecret", "registrationId", "signedKey", "lastResortKey", "oneTimeKeys", "postQuantumKeys"] {
            XCTAssertNotNil(body[key], key)
        }
    }

    func testAnOlderServerWithoutTheQuestionIsNotAsked() async throws {
        AttestServer.challengeStatus = 404
        let attester = FakeAttester()
        try await accounts(attester).claim(handle: "name.bcdf1234")
        XCTAssertTrue(attester.challenges.isEmpty)
    }

    func testARefusedProofGivesAClearError() async {
        requireProof()
        AttestServer.accountStatus = 403
        do {
            try await accounts(FakeAttester()).claim(handle: "name.bcdf1234")
            XCTFail("Should have been refused")
        } catch {
            XCTAssertEqual(error as? AccountError, .attestationFailed)
            XCTAssertTrue(error.localizedDescription.contains("genuine"))
        }
    }

    func testAForbiddenAnswerWithNoProofIsNotMistakenForAFailedProof() async {
        AttestServer.accountStatus = 403
        do {
            try await accounts(FakeAttester()).claim(handle: "name.bcdf1234")
            XCTFail("Should have failed")
        } catch {
            XCTAssertEqual(error as? AccountError, .server(403))
        }
    }

    func testADeviceThatCannotProveItselfStopsBeforeAnythingIsSent() async {
        requireProof()
        let attester = FakeAttester()
        attester.failure = AccountError.deviceNotSupported
        do {
            try await accounts(attester).claim(handle: "name.bcdf1234")
            XCTFail("Should have failed")
        } catch {
            XCTAssertEqual(error as? AccountError, .deviceNotSupported)
        }
        XCTAssertFalse(AttestServer.seen.contains { $0.path.hasSuffix("/accounts") }, "No account request was made")
    }

    func testEachTryMakesAFreshProof() async throws {
        requireProof()
        let attester = FakeAttester()
        let service = accounts(attester)
        attester.failure = AccountError.attestationFailed
        do { try await service.claim(handle: "name.bcdf1234") } catch {}
        attester.failure = nil
        try await service.claim(handle: "name.bcdf1234")
        XCTAssertEqual(attester.challenges.count, 2, "A proof is never reused")
        let proof = try XCTUnwrap(try signupBody()["attestation"] as? [String: String])
        XCTAssertEqual(proof["object"], Data("proof 2".utf8).base64EncodedString())
    }

    /// On a real device only: asks Apple for a genuine attestation, and keeps it for the server's verifier to check.
    func testARealDeviceCanMakeAProofAndItIsKeptForTheServerToCheck() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("The simulator can't attest")
        #else
        let challenge = Data((0..<56).map { _ in UInt8.random(in: 0...255) })
        let proof = try await AppAttester().prove(challenge: challenge)
        XCTAssertEqual(proof.keyId.count, 32)
        XCTAssertGreaterThan(proof.object.count, 1_000)
        let sample: [String: String] = [
            "keyId": proof.keyId.base64EncodedString(), "object": proof.object.base64EncodedString(),
            "challenge": proof.challenge.base64EncodedString(),
        ]
        let file = URL.documentsDirectory.appending(path: "attest-sample.json")
        try JSONSerialization.data(withJSONObject: sample).write(to: file)
        #endif
    }
}
