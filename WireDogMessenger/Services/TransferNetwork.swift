import Foundation
import Network

/// What the new phone puts in its QR code: a one-time secret, and the ID to look for nearby.
/// It holds no address: a code can only ever lead to a device that is close by.
struct TransferInvite: Codable, Equatable {
    /// What the other device is being asked to do: take the whole account (a new phone) or join it (an iPad, a Mac).
    enum Purpose: Equatable { case move, link }

    var id: String
    var secret: Data
    var purpose: Purpose = .move
    /// For a device that wants to join: what it is called and what it is, shown to the person on the phone before they approve.
    var deviceName: String? = nil
    var deviceKind: String? = nil

    private enum CodingKeys: String, CodingKey { case id, secret, deviceName, deviceKind }

    static let prefix = "wiredog-move:"
    static let linkPrefix = "wiredog-link:"

    /// The code as shown in the QR: URL-safe base64 with no padding.
    var code: String {
        (purpose == .link ? Self.linkPrefix : Self.prefix) + (try? JSONEncoder().encode(self))!.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init(id: String, secret: Data, purpose: Purpose = .move, deviceName: String? = nil, deviceKind: String? = nil) {
        self.id = id; self.secret = secret
        self.purpose = purpose; self.deviceName = deviceName; self.deviceKind = deviceKind
    }

    /// Reads a scanned code. Nil for anything that isn't one, including a code with the wrong shape.
    init?(code: String) {
        let purpose: Purpose
        if code.hasPrefix(Self.prefix) { purpose = .move } else if code.hasPrefix(Self.linkPrefix) { purpose = .link } else { return nil }
        var text = String(code.dropFirst((purpose == .link ? Self.linkPrefix : Self.prefix).count)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard text.count < 2_000, let data = Data(base64Encoded: text), let invite = try? JSONDecoder().decode(TransferInvite.self, from: data),
              invite.secret.count == 32, invite.id.count == 16, invite.id.allSatisfy(\.isHexDigit) else { return nil }
        // A name that is shown to the person is short, on one line, and plain.
        var checked = invite
        checked.purpose = purpose
        checked.deviceName = invite.deviceName.flatMap { Clean.name($0, limit: 40) }.flatMap { $0.isEmpty ? nil : $0 }
        checked.deviceKind = ["iphone", "ipad", "mac"].contains(invite.deviceKind ?? "") ? invite.deviceKind : nil
        self = checked
    }
}

/// How two devices find each other and get a stream of bytes between them.
protocol TransferTransport: Sendable {
    /// Becomes findable under `id`.
    func advertise(id: String) async throws -> TransferAdvertisement
    func connect(to id: String, timeout: TimeInterval) async throws -> TransferStream
}

struct TransferAdvertisement: Sendable {
    /// One stream for each device that connects.
    let connections: AsyncThrowingStream<TransferStream, Error>
    /// Stops being findable and ends `connections`. Streams already handed out stay open.
    let stop: @Sendable () -> Void
}

enum TransferTransports {
    /// Tests replace this with one that stays in memory.
    nonisolated(unsafe) static var current: TransferTransport = NearbyTransport()
}

/// The new phone: shows a code, waits for the old phone to connect, and hands over the encrypted link.
final class TransferListener: @unchecked Sendable {
    private var advertisement: TransferAdvertisement?
    private(set) var invite: TransferInvite?
    private let transport: TransferTransport

    init(transport: TransferTransport = TransferTransports.current) { self.transport = transport }

    /// Starts listening and makes the code to show.
    func start(purpose: TransferInvite.Purpose = .move, deviceName: String? = nil, deviceKind: String? = nil) async throws -> TransferInvite {
        var secret = Data(count: 32)
        guard secret.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else { throw TransferError.tampered }
        var idBytes = Data(count: 8)
        _ = idBytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 8, $0.baseAddress!) }
        let id = idBytes.map { String(format: "%02x", $0) }.joined()

        advertisement = try await transport.advertise(id: id)
        let made = TransferInvite(id: id, secret: secret, purpose: purpose, deviceName: deviceName, deviceKind: deviceKind)
        invite = made
        return made
    }

    /// Waits for the old phone. A connection that doesn't know the secret is dropped and the wait goes on, so a stray
    /// connection can't end the transfer; only a few are allowed.
    func accept(timeout: TimeInterval = 300) async throws -> SecureTransferLink {
        guard let invite, let connections = advertisement?.connections else { throw TransferError.closed }
        return try await withThrowingTaskGroup(of: SecureTransferLink.self) { group in
            group.addTask {
                var failures = 0
                for try await stream in connections {
                    do {
                        let link = SecureTransferLink(stream: stream, secret: invite.secret, isConnector: false)
                        // A device that connects says its first words at once. One that doesn't is not waited for long, so a
                        // stray connection can't hold up the one that is.
                        try await link.handshake(timeout: 8)
                        return link
                    } catch {
                        stream.close()
                        failures += 1
                        if failures >= 5 { throw TransferError.tampered }
                    }
                }
                throw TransferError.closed
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw TransferError.timedOut
            }
            defer { group.cancelAll() }
            guard let link = try await group.next() else { throw TransferError.timedOut }
            return link
        }
    }

    func stop() {
        advertisement?.stop()
        advertisement = nil
    }
}

/// The old phone: finds the new one from the scanned code and connects.
enum TransferConnector {
    static func connect(_ invite: TransferInvite, timeout: TimeInterval = 15,
                        transport: TransferTransport = TransferTransports.current) async throws -> SecureTransferLink {
        AppLog.info("transfer", "Looking for the other device nearby")
        let stream = try await transport.connect(to: invite.id, timeout: timeout)
        let link = SecureTransferLink(stream: stream, secret: invite.secret, isConnector: true)
        try await link.handshake()
        return link
    }
}

/// Whether this device is on a local network (Wi-Fi or a wired connection) it could reach the other device on. Moving an
/// account and linking a device go straight between the two devices, so they can't start over mobile data alone.
enum LocalNetwork {
    /// Tests replace this: they run on a computer or on a phone that may have no Wi-Fi.
    nonisolated(unsafe) static var check: @Sendable () async -> Bool = { await currentlyOnLocalNetwork() }

    static func currentlyOnLocalNetwork() async -> Bool {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return true }
        #if targetEnvironment(simulator)
        return true
        #else
        return await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let lock = NSLock()
            nonisolated(unsafe) var answered = false
            monitor.pathUpdateHandler = { path in
                lock.lock(); defer { lock.unlock() }
                guard !answered else { return }
                answered = true
                monitor.cancel()
                continuation.resume(returning: path.status == .satisfied && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)))
            }
            monitor.start(queue: .global(qos: .userInitiated))
        }
        #endif
    }
}
