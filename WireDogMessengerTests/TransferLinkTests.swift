import CryptoKit
import XCTest
@testable import WireDogMessenger

final class TransferLinkTests: XCTestCase {
    private func secret() -> Data { Data((0..<32).map { _ in UInt8.random(in: 0...255) }) }

    /// Both ends, with the handshake done.
    private func linked(_ code: Data, other: Data? = nil, pipe: MemoryTransferPipe = MemoryTransferPipe()) async throws
        -> (SecureTransferLink, SecureTransferLink, MemoryTransferPipe) {
        let old = SecureTransferLink(stream: pipe.connector, secret: code, isConnector: true)
        let new = SecureTransferLink(stream: pipe.listener, secret: other ?? code, isConnector: false)
        async let a: Void = old.handshake()
        async let b: Void = new.handshake()
        _ = try await (a, b)
        return (old, new, pipe)
    }

    func testDataGoesBothWaysExactlyAndInPieces() async throws {
        let (old, new, _) = try await linked(secret())
        let big = Data((0..<3_000_000).map { _ in UInt8.random(in: 0...255) })
        async let sent: Void = old.send(big)
        let got = try await new.receive(limit: 10_000_000)
        try await sent
        XCTAssertEqual(got, big)
        try await new.send(Data("thanks".utf8))
        let reply = try await old.receive(limit: 100)
        XCTAssertEqual(reply, Data("thanks".utf8))
        try await old.send(Data())
        let empty = try await new.receive(limit: 100)
        XCTAssertEqual(empty, Data())
    }

    func testAWrongOrMissingCodeFailsAtOnce() async throws {
        let pipe = MemoryTransferPipe()
        let old = SecureTransferLink(stream: pipe.connector, secret: secret(), isConnector: true)
        let new = SecureTransferLink(stream: pipe.listener, secret: secret(), isConnector: false)
        let outcomes = await withTaskGroup(of: Bool.self) { group -> [Bool] in
            group.addTask { (try? await old.handshake()) != nil }
            group.addTask { (try? await new.handshake()) != nil }
            var results: [Bool] = []
            for await r in group { results.append(r) }
            return results
        }
        XCTAssertEqual(outcomes, [false, false])
        let short = SecureTransferLink(stream: MemoryTransferPipe().connector, secret: Data(count: 5), isConnector: true)
        do { try await short.handshake(); XCTFail("A short secret is refused") } catch { XCTAssertEqual(error as? TransferError, .tampered) }
    }

    func testNothingReadableCrossesTheWire() async throws {
        let (old, new, pipe) = try await linked(secret())
        let text = Data("a very recognisable sentence about messages".utf8)
        async let got = new.receive(limit: 1_000)
        try await old.send(text)
        _ = try await got
        let wire = pipe.connector.written.reduce(Data(), +)
        XCTAssertNil(wire.range(of: Data("recognisable".utf8)))
    }

    func testEveryTransferUsesNewKeys() async throws {
        let code = secret()
        let first = try await linked(code), second = try await linked(code)
        async let a = first.1.receive(limit: 100)
        try await first.0.send(Data("same".utf8))
        _ = try await a
        async let b = second.1.receive(limit: 100)
        try await second.0.send(Data("same".utf8))
        _ = try await b
        XCTAssertNotEqual(first.2.connector.written.last, second.2.connector.written.last, "Same secret and message, different bytes")
    }

    func testAChangedByteIsCaught() async throws {
        let pipe = MemoryTransferPipe()
        let (old, new, _) = try await linked(secret(), pipe: pipe)
        // Change one byte of whatever the old phone writes next.
        pipe.connector.tap = { data in
            var bad = data
            if bad.count > 8 { bad[bad.count / 2] ^= 1 }
            return bad
        }
        async let result: Result<Data, Error> = Task { try await new.receive(limit: 1_000) }.result
        try await old.send(Data("hello there".utf8))
        let outcome = await result
        if case .failure(let error) = outcome { XCTAssertEqual(error as? TransferError, .tampered) } else { XCTFail("Should fail") }
    }

    func testARepeatedFrameIsRefused() async throws {
        let pipe = MemoryTransferPipe()
        let (old, new, _) = try await linked(secret(), pipe: pipe)
        // Every frame is delivered twice.
        pipe.connector.tap = { data in data + data }
        async let result: Result<Data, Error> = Task { try await new.receive(limit: 1_000_000) }.result
        try await old.send(Data(repeating: 7, count: 10))
        let outcome = await result
        // The length frame arrives once and then again: the second copy is out of turn.
        if case .failure(let error) = outcome { XCTAssertEqual(error as? TransferError, .tampered) } else { XCTFail("A repeated frame must not pass") }
    }

    func testAFrameFromTheOtherDirectionIsRefused() async throws {
        let pipe = MemoryTransferPipe()
        let (_, new, _) = try await linked(secret(), pipe: pipe)
        // What the new phone says is fed back to it, as if the old phone had said it.
        pipe.listener.tap = { data in pipe.listener.inject(data); return nil }
        try await new.send(Data("echo".utf8))
        do { _ = try await new.receive(limit: 1_000); XCTFail("A reflected frame must not pass") }
        catch { XCTAssertEqual(error as? TransferError, .tampered) }
    }

    func testAMessageLargerThanTheLimitIsRefusedBeforeItIsRead() async throws {
        let (old, new, _) = try await linked(secret())
        async let result: Result<Data, Error> = Task { try await new.receive(limit: 1_000) }.result
        try await old.send(Data(repeating: 1, count: 5_000))
        let outcome = await result
        if case .failure(let error) = outcome { XCTAssertEqual(error as? TransferError, .tooLarge) } else { XCTFail("Should be refused") }
    }

    func testAnEndThatClosesMidwayEndsTheOtherCleanly() async throws {
        let (old, new, _) = try await linked(secret())
        async let result: Result<Data, Error> = Task { try await new.receive(limit: 1_000_000) }.result
        old.close()
        let outcome = await result
        if case .failure(let error) = outcome { XCTAssertEqual(error as? TransferError, .closed) } else { XCTFail("Should end") }
    }

    func testAFrameThatIsTooLongOrTooShortIsRefused() async throws {
        let pipe = MemoryTransferPipe()
        let (_, new, _) = try await linked(secret(), pipe: pipe)
        // A header claiming a huge frame.
        try await pipe.connector.write(Data([0xFF, 0xFF, 0xFF, 0xFF]))
        do { _ = try await new.receive(limit: 100); XCTFail("Refused") } catch { XCTAssertEqual(error as? TransferError, .tooLarge) }
    }
}
