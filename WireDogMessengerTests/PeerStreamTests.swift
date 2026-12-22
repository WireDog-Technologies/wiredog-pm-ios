import XCTest
@testable import WireDogMessenger

final class PeerStreamTests: XCTestCase {
    /// Delivers one end's messages to the other, in order, as the real connection does.
    private final class Wire: @unchecked Sendable {
        private let queue = DispatchQueue(label: "wire")
        private let lock = NSLock()
        private var count = 0
        weak var other: PeerStream?
        var sent: Int { lock.withLock { count } }
        func send(_ message: Data) {
            lock.withLock { count += message.count }
            queue.async { self.other?.received(message) }
        }
    }

    private func pair() -> (PeerStream, PeerStream, Wire) {
        let there = Wire(), back = Wire()
        let a = PeerStream(send: { there.send($0) }, end: {})
        let b = PeerStream(send: { back.send($0) }, end: {})
        there.other = b
        back.other = a
        return (a, b, there)
    }

    func testMuchMoreThanTheWindowCrossesTheEncryptedLink() async throws {
        let (a, b, _) = pair()
        let secret = Data(repeating: 9, count: 32)
        let old = SecureTransferLink(stream: a, secret: secret, isConnector: true)
        let new = SecureTransferLink(stream: b, secret: secret, isConnector: false)
        async let one: Void = old.handshake()
        async let two: Void = new.handshake()
        _ = try await (one, two)
        let big = Data((0..<5_000_000).map { UInt8(truncatingIfNeeded: $0) })
        async let sent: Void = old.send(big)
        let got = try await new.receive(limit: 6_000_000)
        try await sent
        XCTAssertEqual(got, big)
    }

    func testTheWriterWaitsWhileNobodyReadsAndClosingFreesIt() async throws {
        let (a, b, wire) = pair()
        let writing = Task {
            for _ in 0..<64 { try await a.write(Data(count: 64 * 1024)) }
        }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertLessThanOrEqual(wire.sent, PeerStream.window + 64 * 1024, "Held back at the window")
        a.close()
        do { try await writing.value; XCTFail("A closed stream takes no more") }
        catch { XCTAssertEqual(error as? TransferError, .closed) }
        b.close()
    }

    func testWhatHasArrivedCanStillBeReadAfterTheConnectionEnds() async throws {
        let (_, b, _) = pair()
        b.received(Data([0, 1, 2, 3]))
        b.close()
        let got = try await b.read(exactly: 3)
        XCTAssertEqual(got, Data([1, 2, 3]))
        do { _ = try await b.read(exactly: 1); XCTFail("Nothing more will come") }
        catch { XCTAssertEqual(error as? TransferError, .closed) }
    }
}
