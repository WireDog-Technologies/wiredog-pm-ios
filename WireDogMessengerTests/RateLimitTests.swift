import XCTest
@testable import WireDogMessenger

/// Answers every request with whatever the test says.
private final class StubServer: URLProtocol {
    nonisolated(unsafe) static var reply: (status: Int, headers: [String: String]) = (200, [:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: Self.reply.headers)!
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

final class RateLimitTests: XCTestCase {
    private func accounts() -> ServerAccounts {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        return ServerAccounts(baseURL: URL(string: "https://example.test")!, store: MemoryStore(),
                              session: URLSession(configuration: configuration))
    }

    func testTheWaitIsReadFromTheServersAnswer() async {
        StubServer.reply = (429, ["Retry-After": "90"])
        do {
            _ = try await accounts().send("GET", "v1/messages", body: nil, as: nil)
            XCTFail("Should have been told to wait")
        } catch {
            XCTAssertEqual(error as? AccountError, .rateLimited(retryAfter: 90))
            XCTAssertEqual(error.localizedDescription, "Too many tries. Try again in 2 minutes.")
        }
    }

    func testWithoutAWaitItSaysToWaitAWhile() async {
        StubServer.reply = (429, [:])
        do {
            _ = try await accounts().send("GET", "v1/messages", body: nil, as: nil)
            XCTFail("Should have been told to wait")
        } catch {
            XCTAssertEqual(error as? AccountError, .rateLimited(retryAfter: nil))
            XCTAssertEqual(error.localizedDescription, "Too many tries. Wait a while and try again.")
        }
    }

    func testOtherAnswersAreNotMistakenForALimit() async throws {
        StubServer.reply = (200, ["Retry-After": "90"])
        _ = try await accounts().send("GET", "v1/messages", body: nil, as: nil)
    }

    func testTheWaitIsRoundedUp() {
        XCTAssertEqual(AccountError.waitText(0), "1 second")
        XCTAssertEqual(AccountError.waitText(1), "1 second")
        XCTAssertEqual(AccountError.waitText(45), "45 seconds")
        XCTAssertEqual(AccountError.waitText(60), "1 minute")
        XCTAssertEqual(AccountError.waitText(61), "2 minutes")
        XCTAssertEqual(AccountError.waitText(3_600), "1 hour")
        XCTAssertEqual(AccountError.waitText(3_601), "2 hours")
        XCTAssertEqual(AccountError.waitText(86_400), "24 hours")
    }
}
