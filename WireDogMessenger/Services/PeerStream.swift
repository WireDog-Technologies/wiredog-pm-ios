import Foundation

/// Turns a connection that delivers whole messages into the ordered bytes a `TransferStream` is.
///
/// The connection underneath takes everything it is given at once, so the writer is held back here: it waits while more
/// than `window` bytes have not yet been read at the other end. That keeps memory bounded and progress bars honest.
final class PeerStream: TransferStream, @unchecked Sendable {
    static let window = 1024 * 1024
    private static let dataMessage: UInt8 = 0
    private static let readMessage: UInt8 = 1

    private let lock = NSLock()
    private var send: (@Sendable (Data) throws -> Void)?
    private var end: (@Sendable () -> Void)?
    private var buffer = Data()
    private var reader: (count: Int, continuation: CheckedContinuation<Data, Error>)?
    private var writer: CheckedContinuation<Void, Error>?
    /// Sent and not yet reported as read.
    private var outstanding = 0
    /// Read here and not yet reported to the other end.
    private var unreported = 0
    private var ended = false

    /// `send` hands one message to the connection, in order. `end` shuts the connection.
    init(send: @escaping @Sendable (Data) throws -> Void, end: @escaping @Sendable () -> Void) {
        self.send = send
        self.end = end
    }

    func write(_ data: Data) async throws {
        guard let send = lock.withLock({ () -> (@Sendable (Data) throws -> Void)? in
            outstanding += data.count
            return self.send
        }) else { throw TransferError.closed }
        do { try send(Data([Self.dataMessage]) + data) }
        catch {
            close()
            throw TransferError.closed
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            if ended {
                lock.unlock()
                continuation.resume(throwing: TransferError.closed)
            } else if outstanding < Self.window {
                lock.unlock()
                continuation.resume()
            } else {
                writer = continuation
                lock.unlock()
            }
        }
    }

    func read(exactly count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            lock.lock()
            if buffer.count >= count {
                let (data, report) = take(count)
                lock.unlock()
                report?()
                continuation.resume(returning: data)
            } else if ended {
                lock.unlock()
                continuation.resume(throwing: TransferError.closed)
            } else {
                reader = (count, continuation)
                lock.unlock()
            }
        }
    }

    /// One message from the other end.
    func received(_ message: Data) {
        guard let kind = message.first else { return }
        let body = message.dropFirst()
        lock.lock()
        if kind == Self.readMessage {
            guard body.count == 4 else { lock.unlock(); return close() }
            outstanding = max(0, outstanding - body.reduce(0) { $0 << 8 | Int($1) })
            let resumed = outstanding < Self.window ? writer : nil
            if resumed != nil { writer = nil }
            lock.unlock()
            resumed?.resume()
            return
        }
        // Something that sends far past the window is not the app.
        guard kind == Self.dataMessage, !ended, buffer.count + body.count <= 2 * Self.window else { lock.unlock(); return close() }
        buffer.append(body)
        guard let waiting = reader, buffer.count >= waiting.count else { lock.unlock(); return }
        reader = nil
        let (data, report) = take(waiting.count)
        lock.unlock()
        report?()
        waiting.continuation.resume(returning: data)
    }

    /// Ends the connection, from either side. What has already arrived can still be read.
    func close() {
        lock.lock()
        ended = true
        let stuckReader = reader, stuckWriter = writer, shut = end
        reader = nil
        writer = nil
        send = nil
        end = nil
        lock.unlock()
        stuckReader?.continuation.resume(throwing: TransferError.closed)
        stuckWriter?.resume(throwing: TransferError.closed)
        shut?()
    }

    /// Call with the lock held. Returns the bytes, and the report to send once the lock is released.
    private func take(_ count: Int) -> (Data, (() -> Void)?) {
        let data = Data(buffer.prefix(count))
        buffer.removeFirst(count)
        unreported += count
        guard unreported >= Self.window / 4, let send else { return (data, nil) }
        var message = Data([Self.readMessage])
        withUnsafeBytes(of: UInt32(unreported).bigEndian) { message.append(contentsOf: $0) }
        unreported = 0
        // If the report can't be sent the connection is going, and that ends both sides on its own.
        return (data, { try? send(message) })
    }
}
