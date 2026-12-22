import Foundation
@testable import WireDogMessenger

/// Stands in for the nearby connection: both devices are in one process.
final class MemoryTransport: TransferTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var hosts: [String: AsyncThrowingStream<TransferStream, Error>.Continuation] = [:]
    /// The two ends only hold each other weakly, so the pipes are kept here.
    private var pipes: [MemoryTransferPipe] = []

    func advertise(id: String) async throws -> TransferAdvertisement {
        let (connections, continuation) = AsyncThrowingStream<TransferStream, Error>.makeStream()
        lock.withLock { hosts[id] = continuation }
        return TransferAdvertisement(connections: connections, stop: { continuation.finish() })
    }

    func connect(to id: String, timeout: TimeInterval) async throws -> TransferStream {
        let pipe = MemoryTransferPipe()
        guard let host = lock.withLock({ () -> AsyncThrowingStream<TransferStream, Error>.Continuation? in
            pipes.append(pipe)
            return hosts[id]
        }) else { throw TransferError.timedOut }
        host.yield(pipe.listener)
        return pipe.connector
    }
}
