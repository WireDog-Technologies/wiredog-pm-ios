import CryptoKit
import Foundation

/// Raw bytes, in order, between the two phones. A real connection in the app, and a pair of in-memory pipes in tests.
protocol TransferStream: Sendable {
    func write(_ data: Data) async throws
    func read(exactly count: Int) async throws -> Data
    func close()
}

enum TransferError: LocalizedError, Equatable {
    /// The other phone went away.
    case closed
    /// Something arrived that was changed, repeated, out of order or not made with the code on the screen.
    case tampered
    case tooLarge
    case timedOut
    case unsupported
    case refused(String)
    /// iOS would not let this app look for devices on the local network (Settings, Privacy and Security, Local Network).
    case localNetworkDenied
    /// This device is not on Wi-Fi (or a wired network), so the other device can't be reached directly.
    case notOnWiFi
    /// The other device was reached but never answered: for a Mac, usually Local Network is off for the app.
    case noAnswer

    var errorDescription: String? {
        switch self {
        case .closed: return "The other device stopped answering."
        case .tampered: return "The connection didn't check out. Start again."
        case .tooLarge: return "That was larger than expected. Start again."
        case .timedOut: return "Couldn't find the other device. Make sure both are on the same Wi-Fi, awake and unlocked, then try again."
        case .unsupported: return "The other device has a different version of the app. Update both and try again."
        case .refused(let reason): return reason
        case .noAnswer:
            return "Reached the other device, but it didn't answer. On a Mac, open System Settings, Privacy & Security, Local Network and turn on WireDog PM, then run it again. On an iPhone or iPad, turn on Local Network for the app in Settings."
        case .notOnWiFi:
            return "This device isn't on Wi-Fi. Connect it to the same Wi-Fi as the other device, then try again."
        case .localNetworkDenied:
            return "This app isn't allowed to find devices on your Wi-Fi. Turn on Local Network for WireDog PM in Settings, Privacy & Security, Local Network, then try again."
        }
    }
}

/// An encrypted, authenticated channel between two phones that share a one-time secret, which the new phone shows as
/// a QR code and the old phone scans. Anyone who has not seen the code can neither read nor join the conversation.
///
/// Both phones send a random value; the keys for each direction come from the secret and those two values (HKDF with
/// SHA-256), so every transfer uses new keys. Every frame is sealed with AES-256-GCM under a key for its direction and
/// a counter that goes up by one, and the direction and counter are authenticated, so a changed, repeated, dropped,
/// reordered or reflected frame fails. The secret is 256 bits and only symmetric cryptography is used, so a recording
/// of the transfer can't be opened later, even by a quantum computer.
final class SecureTransferLink: @unchecked Sendable {
    static let frameLimit = 64 * 1024
    private static let label = Data("wpm-move-v1".utf8)

    private let stream: TransferStream
    private let secret: Data
    private let isConnector: Bool
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0

    /// `isConnector` is true on the phone that scanned the code (the old phone).
    init(stream: TransferStream, secret: Data, isConnector: Bool) {
        self.stream = stream
        self.secret = secret
        self.isConnector = isConnector
    }

    func close() { stream.close() }

    // MARK: Handshake

    /// Swaps random values, makes the keys, and proves both phones hold the secret.
    func handshake(timeout: TimeInterval = 20) async throws {
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await self.performHandshake() }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    // A read that is waiting can't be interrupted by anything but the connection closing, so close it:
                    // otherwise the wait never ends and neither does this.
                    self.stream.close()
                    throw TransferError.noAnswer
                }
                defer { group.cancelAll() }
                try await group.next()
            }
        } catch {
            AppLog.error("transfer", "The handshake did not finish: \(error)")
            // Fail closed: whoever is on the other end is told by the connection ending, not left waiting.
            stream.close()
            throw error
        }
    }

    private func performHandshake() async throws {
        guard secret.count == 32 else { throw TransferError.tampered }
        var mine = Data(count: 32)
        guard mine.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else { throw TransferError.tampered }
        AppLog.info("transfer", "Handshake: sending my value")
        try await stream.write(mine)
        AppLog.info("transfer", "Handshake: sent, waiting for theirs")
        let theirs = try await stream.read(exactly: 32)
        AppLog.info("transfer", "Handshake: got theirs")
        let (connectorNonce, listenerNonce) = isConnector ? (mine, theirs) : (theirs, mine)
        let salt = connectorNonce + listenerNonce
        func key(_ direction: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt, info: Self.label + Data(direction.utf8), outputByteCount: 32)
        }
        let toListener = key("c2s"), toConnector = key("s2c")
        (sendKey, receiveKey) = isConnector ? (toListener, toConnector) : (toConnector, toListener)
        // The connector speaks first, then the listener. A wrong secret fails right here.
        if isConnector {
            try await sendFrame(Data("hello".utf8))
            guard try await receiveFrame() == Data("ready".utf8) else { throw TransferError.tampered }
        } else {
            guard try await receiveFrame() == Data("hello".utf8) else { throw TransferError.tampered }
            try await sendFrame(Data("ready".utf8))
        }
        AppLog.info("transfer", "Handshake: done")
    }

    // MARK: Frames

    private func additionalData(direction: UInt8, counter: UInt64) -> Data {
        var data = Self.label
        data.append(direction)
        withUnsafeBytes(of: counter.bigEndian) { data.append(contentsOf: $0) }
        return data
    }

    private func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: bytes)
    }

    private func sendFrame(_ plain: Data) async throws {
        guard let sendKey, plain.count <= Self.frameLimit else { throw TransferError.tooLarge }
        let direction: UInt8 = isConnector ? 0 : 1
        let sealed = try AES.GCM.seal(plain, using: sendKey, nonce: try nonce(sendCounter),
                                      authenticating: additionalData(direction: direction, counter: sendCounter))
        sendCounter += 1
        var frame = Data()
        withUnsafeBytes(of: UInt32(sealed.ciphertext.count + sealed.tag.count).bigEndian) { frame.append(contentsOf: $0) }
        frame.append(sealed.ciphertext)
        frame.append(sealed.tag)
        try await stream.write(frame)
    }

    private func receiveFrame() async throws -> Data {
        guard let receiveKey else { throw TransferError.tampered }
        let header = try await stream.read(exactly: 4)
        let length = Int(header.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard length >= 16, length <= Self.frameLimit + 16 else {
            stream.close()
            throw TransferError.tooLarge
        }
        let body = try await stream.read(exactly: length)
        // What the other phone sends is sealed in the other direction.
        let direction: UInt8 = isConnector ? 1 : 0
        do {
            let box = try AES.GCM.SealedBox(nonce: try nonce(receiveCounter), ciphertext: body.dropLast(16), tag: body.suffix(16))
            let plain = try AES.GCM.open(box, using: receiveKey, authenticating: additionalData(direction: direction, counter: receiveCounter))
            receiveCounter += 1
            return plain
        } catch {
            stream.close()
            throw TransferError.tampered
        }
    }

    // MARK: Messages

    /// Sends any amount of data: its length first, then pieces that fit in a frame.
    func send(_ message: Data, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        var length = Data()
        withUnsafeBytes(of: UInt64(message.count).bigEndian) { length.append(contentsOf: $0) }
        try await sendFrame(length)
        var offset = 0
        let piece = 32 * 1024
        while offset < message.count {
            let end = min(offset + piece, message.count)
            try await sendFrame(message.subdata(in: offset..<end))
            offset = end
            progress?(Double(offset) / Double(max(1, message.count)))
        }
    }

    /// Receives one message, refusing anything larger than `limit` before it is read.
    func receive(limit: Int, progress: (@Sendable (Double) -> Void)? = nil) async throws -> Data {
        let header = try await receiveFrame()
        guard header.count == 8 else { throw TransferError.tampered }
        let total = header.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard total <= UInt64(limit) else { throw TransferError.tooLarge }
        var message = Data()
        message.reserveCapacity(Int(total))
        while message.count < Int(total) {
            let part = try await receiveFrame()
            guard message.count + part.count <= Int(total) else { throw TransferError.tampered }
            message.append(part)
            progress?(Double(message.count) / Double(max(1, Int(total))))
        }
        return message
    }
}

/// Two pipes in memory, for tests: what one end writes the other reads. Each side can be tapped to change what passes.
final class MemoryTransferPipe: @unchecked Sendable {
    final class End: TransferStream, @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private var waiters: [(Int, CheckedContinuation<Data, Error>)] = []
        private var closed = false
        fileprivate weak var peer: End?
        /// Called with everything this end writes, before the other end sees it. Can change or drop it.
        var tap: (@Sendable (Data) -> Data?)?
        private(set) var written: [Data] = []

        func write(_ data: Data) async throws {
            guard let peer else { throw TransferError.closed }
            lock.withLock { written.append(data) }
            if let out = tap?(data) ?? (tap == nil ? data : nil) { peer.deliver(out) }
        }

        /// For tests: makes bytes appear as if the other end had sent them.
        func inject(_ data: Data) { deliver(data) }

        fileprivate func deliver(_ data: Data) {
            lock.lock()
            buffer.append(data)
            var ready: [(CheckedContinuation<Data, Error>, Data)] = []
            while let first = waiters.first, buffer.count >= first.0 {
                waiters.removeFirst()
                ready.append((first.1, buffer.prefix(first.0)))
                buffer.removeFirst(first.0)
            }
            lock.unlock()
            for (continuation, data) in ready { continuation.resume(returning: data) }
        }

        func read(exactly count: Int) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if buffer.count >= count {
                    let data = buffer.prefix(count)
                    buffer.removeFirst(count)
                    lock.unlock()
                    continuation.resume(returning: Data(data))
                } else if closed {
                    lock.unlock()
                    continuation.resume(throwing: TransferError.closed)
                } else {
                    waiters.append((count, continuation))
                    lock.unlock()
                }
            }
        }

        func close() {
            lock.lock()
            closed = true
            let stuck = waiters
            waiters = []
            lock.unlock()
            for (_, continuation) in stuck { continuation.resume(throwing: TransferError.closed) }
            peer?.closeFromPeer()
        }

        fileprivate func closeFromPeer() {
            lock.lock()
            closed = true
            let stuck = waiters
            waiters = []
            lock.unlock()
            for (_, continuation) in stuck { continuation.resume(throwing: TransferError.closed) }
        }
    }

    let connector = End()
    let listener = End()

    init() {
        connector.peer = listener
        listener.peer = connector
    }
}
