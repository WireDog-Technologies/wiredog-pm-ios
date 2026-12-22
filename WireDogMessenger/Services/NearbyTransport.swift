import Foundation
import MultipeerConnectivity

/// Reaches the other device only if it is nearby: over the Wi-Fi network both are on, or directly between the two.
/// A device is found by the random ID in its code, never by an address, so a code cannot send anything across the
/// internet. The ID is public and proves nothing: `SecureTransferLink` is what checks the other end holds the secret.
struct NearbyTransport: TransferTransport {
    /// Also listed under NSBonjourServices in Info.plist.
    static let serviceType = "wpm-move"

    func advertise(id: String) async throws -> TransferAdvertisement {
        let host = NearbyHost(id: id)
        let connections = host.start()
        return TransferAdvertisement(connections: connections, stop: { host.stop() })
    }

    func connect(to id: String, timeout: TimeInterval) async throws -> TransferStream {
        let search = NearbySearch(id: id, timeout: timeout)
        return try await search.run()
    }

    static func failure(_ error: Error) -> TransferError {
        let code = (error as NSError).code
        AppLog.error("transfer", "Nearby connections could not start, code \(code)")
        // The system's "not permitted to look on the local network".
        return code == -72008 ? .localNetworkDenied : .closed
    }
}

/// One session with one other device.
private final class NearbyConnection: NSObject, MCSessionDelegate, @unchecked Sendable {
    let session: MCSession
    private let lock = NSLock()
    private var stream: PeerStream?
    /// Messages that arrived before the session reported being connected.
    private var early: [Data] = []
    private var settled = false
    private var outcome: Result<TransferStream, Error>?
    private var completion: ((Result<TransferStream, Error>) -> Void)?

    init(peer: MCPeerID) {
        session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        super.init()
        session.delegate = self
    }

    /// Called once, when the connection is made or has failed.
    func whenSettled(_ completion: @escaping (Result<TransferStream, Error>) -> Void) {
        lock.lock()
        guard let outcome else {
            self.completion = completion
            lock.unlock()
            return
        }
        self.outcome = nil
        lock.unlock()
        completion(outcome)
    }

    func settle(_ result: Result<TransferStream, Error>) {
        lock.lock()
        guard !settled else { lock.unlock(); return }
        settled = true
        let deliver = completion
        completion = nil
        if deliver == nil { outcome = result }
        lock.unlock()
        if case .failure = result { session.disconnect() }
        deliver?(result)
    }

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        switch state {
        case .connected:
            let made = PeerStream(
                send: { try session.send($0, toPeers: [peerID], with: .reliable) },
                // A moment's grace, so that the last message sent is not dropped with the connection.
                end: { [self] in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                        self.session.disconnect()
                        self.lock.withLock { self.stream = nil }
                    }
                })
            lock.lock()
            if settled { lock.unlock(); return session.disconnect() }
            stream = made
            let waiting = early
            early = []
            lock.unlock()
            waiting.forEach { made.received($0) }
            AppLog.info("transfer", "Connection ready")
            settle(.success(made))
        case .notConnected:
            if let open = lock.withLock({ stream }) { open.close() }
            else { settle(.failure(TransferError.closed)) }
        default:
            break
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        lock.lock()
        guard let open = stream else {
            if early.count < 4 { early.append(data) }
            lock.unlock()
            return
        }
        lock.unlock()
        open.received(data)
    }

    // Only messages are used.
    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) { stream.close() }
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) { progress.cancel() }
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

/// The device showing the code: waits to be found.
private final class NearbyHost: NSObject, MCNearbyServiceAdvertiserDelegate, @unchecked Sendable {
    /// The most devices that may try while one code is showing.
    private static let limit = 8
    private let peer: MCPeerID
    private let advertiser: MCNearbyServiceAdvertiser
    private let lock = NSLock()
    private var tried: [NearbyConnection] = []
    private var continuation: AsyncThrowingStream<TransferStream, Error>.Continuation?

    init(id: String) {
        peer = MCPeerID(displayName: id)
        advertiser = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: nil, serviceType: NearbyTransport.serviceType)
        super.init()
        advertiser.delegate = self
    }

    func start() -> AsyncThrowingStream<TransferStream, Error> {
        let (connections, continuation) = AsyncThrowingStream<TransferStream, Error>.makeStream()
        lock.withLock { self.continuation = continuation }
        advertiser.startAdvertisingPeer()
        return connections
    }

    /// Stops being findable. Connections already made stay open.
    func stop() {
        advertiser.stopAdvertisingPeer()
        lock.withLock { continuation }?.finish()
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        lock.lock()
        guard tried.count < Self.limit, let continuation else {
            lock.unlock()
            return invitationHandler(false, nil)
        }
        let connection = NearbyConnection(peer: peer)
        tried.append(connection)
        lock.unlock()
        AppLog.info("transfer", "A device is connecting")
        connection.whenSettled { if case .success(let stream) = $0 { continuation.yield(stream) } }
        invitationHandler(true, connection.session)
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        lock.withLock { continuation }?.finish(throwing: NearbyTransport.failure(error))
    }
}

/// The device that scanned the code: looks for the one with that ID and asks to connect.
private final class NearbySearch: NSObject, MCNearbyServiceBrowserDelegate, @unchecked Sendable {
    private let id: String
    private let timeout: TimeInterval
    private let connection: NearbyConnection
    private let browser: MCNearbyServiceBrowser
    private let lock = NSLock()
    private var invited = false

    init(id: String, timeout: TimeInterval) {
        self.id = id
        self.timeout = timeout
        // This end's name is seen by others nearby, so it says nothing about the person or the device.
        let peer = MCPeerID(displayName: "wpm")
        connection = NearbyConnection(peer: peer)
        browser = MCNearbyServiceBrowser(peer: peer, serviceType: NearbyTransport.serviceType)
        super.init()
        browser.delegate = self
    }

    func run() async throws -> TransferStream {
        defer { browser.stopBrowsingForPeers() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TransferStream, Error>) in
                connection.whenSettled { continuation.resume(with: $0) }
                browser.startBrowsingForPeers()
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [connection] in
                    connection.settle(.failure(TransferError.timedOut))
                }
            }
        } onCancel: { connection.settle(.failure(CancellationError())) }
    }

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        guard peerID.displayName == id else { return }
        let first = lock.withLock { () -> Bool in
            defer { invited = true }
            return !invited
        }
        if first { browser.invitePeer(peerID, to: connection.session, withContext: nil, timeout: timeout) }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {}

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        connection.settle(.failure(NearbyTransport.failure(error)))
    }
}
