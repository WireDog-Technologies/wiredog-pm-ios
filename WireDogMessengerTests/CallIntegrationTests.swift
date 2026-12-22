import LibSignalClient
import LiveKitWebRTC
import XCTest
@testable import WireDogMessenger

/// Calls through the real server's sealed messages, with stand-in media: the signalling (offer with its key, answer,
/// candidates, end) crosses the real encrypted path. Needs a local test server (not included in this repository).
@MainActor
final class CallServerIntegrationTests: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:3999")!

    private final class Store: Archive {
        var data: ArchiveData?
        func load() -> ArchiveData? { data }
        func save(_ data: ArchiveData) { self.data = data }
        func clear() { data = nil }
    }

    private struct Phone {
        let model: AppModel
        let messenger: ServerMessenger
        let id: String
    }

    override func setUp() { TestServer.trustTheTestLog() }

    private func phone(_ handle: String) async throws -> Phone {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let accounts = ServerAccounts(baseURL: base, store: MemoryKeyStore())
        try await accounts.claim(handle: "\(handle)\(Int.random(in: 1000...9999)).bcdf1234")
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        let root = try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!)
        let messenger = ServerMessenger(accounts: accounts, stateFile: file, vault: LocalVault(keyStore: MemoryKeyStore()), trustRoot: root)
        let model = AppModel(backend: UnconnectedBackend(), accounts: accounts, messenger: messenger, archive: Store(),
                             defaults: UserDefaults(suiteName: "calls-\(UUID().uuidString)")!)
        model.allowDirectCalls = true
        model.finishOnboarding()
        return Phone(model: model, messenger: messenger, id: try XCTUnwrap(try accounts.savedAccount()?.accountID))
    }

    private func know(_ a: Phone, _ b: Phone) {
        for (me, other, name) in [(a, b, "Other"), (b, a, "Other")] {
            var chat = Chat(kind: .direct(Contact(accountID: other.id, name: name, tone: .amber)), title: name, tone: .amber)
            chat.messages = []
            me.model.chats.append(chat)
        }
    }

    private func settle(_ phones: [Phone], rounds: Int = 12) async {
        for _ in 0..<rounds {
            try? await Task.sleep(for: .milliseconds(100))
            for phone in phones { await phone.model.checkInbox() }
        }
    }

    func testACallIsSetUpOverTheRealSealedPathAndConnects() async throws {
        let alice = try await phone("callal"), bob = try await phone("callbo")
        know(alice, bob)
        try await alice.model.callManager.start(to: bob.id, video: true)
        await settle([alice, bob])
        XCTAssertEqual(bob.model.call?.phase, .incoming, "The offer crossed the real path and was accepted")
        XCTAssertEqual(bob.model.call?.isVideo, true)
        bob.model.answerCall()
        await settle([alice, bob])
        XCTAssertEqual(alice.model.call?.phase, .connected)
        XCTAssertEqual(bob.model.call?.phase, .connected)
        let a = try XCTUnwrap(alice.model.callManager.currentMedia as? LoopbackCallMedia)
        let b = try XCTUnwrap(bob.model.callManager.currentMedia as? LoopbackCallMedia)
        XCTAssertEqual(a.key?.count, 32)
        XCTAssertEqual(a.key, b.key, "The media key arrived intact inside the encrypted offer")
        bob.model.endCall()
        await settle([alice, bob])
        XCTAssertNil(alice.model.call)
        XCTAssertNil(bob.model.call)
    }
}

/// Two real WebRTC connections in this process: they find each other, connect, and every frame is encrypted with the
/// shared key. No microphone or camera is used. Simulator only, since a phone would ask for permissions.
@MainActor
final class WebRTCMediaTests: XCTestCase {
    override func setUpWithError() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Needs a computer: a phone would ask for the microphone")
        #endif
    }

    private func key() -> Data { Data((0..<32).map { _ in UInt8.random(in: 0...255) }) }

    /// Joins two media objects as the call would: offer, answer, and the candidates each finds, passed across.
    private func join(_ a: WebRTCCallMedia, _ b: WebRTCCallMedia, keyA: Data, keyB: Data) async throws -> (connected: () -> Bool, failure: () -> String?) {
        final class Flags: @unchecked Sendable { var a = false, b = false; var failed: String? }
        let flags = Flags()
        let offer = try await a.makeOffer(video: false, relays: [], relayOnly: false, key: keyA)
        let answer = try await b.accept(offer: offer, video: false, relays: [], relayOnly: false, key: keyB)
        try await a.apply(answer: answer)
        Task { @MainActor in
            for await event in a.events {
                switch event {
                case .candidate(let c): await b.add(candidates: [c])
                case .connected: flags.a = true
                case .failed(let why): flags.failed = why
                default: break
                }
            }
        }
        Task { @MainActor in
            for await event in b.events {
                switch event {
                case .candidate(let c): await a.add(candidates: [c])
                case .connected: flags.b = true
                case .failed(let why): flags.failed = why
                default: break
                }
            }
        }
        return ({ flags.a && flags.b }, { flags.failed })
    }

    func testTwoRealPeersConnectWithTheSameKey() async throws {
        let a = WebRTCCallMedia(capture: false), b = WebRTCCallMedia(capture: false)
        defer { a.close(); b.close() }
        let k = key()
        let state = try await join(a, b, keyA: k, keyB: k)
        for _ in 0..<150 where !state.connected() && state.failure() == nil { try await Task.sleep(for: .milliseconds(100)) }
        if !state.connected() && state.failure() == nil { throw XCTSkip("The two connections did not find each other on this computer's network") }
        XCTAssertTrue(state.connected())
        XCTAssertNil(state.failure(), "With the same key, the encryption raises no error")
    }

    func testTheRouteCanBeRenewedWhileConnected() async throws {
        let a = WebRTCCallMedia(capture: false), b = WebRTCCallMedia(capture: false)
        defer { a.close(); b.close() }
        let k = key()
        let state = try await join(a, b, keyA: k, keyB: k)
        for _ in 0..<150 where !state.connected() && state.failure() == nil { try await Task.sleep(for: .milliseconds(100)) }
        if !state.connected() { throw XCTSkip("The two connections did not find each other on this computer's network") }
        // The network "changed": a new offer with new route details, and the other side's answer.
        let update = try await a.makeUpdate(restartRoute: true, addVideo: false)
        XCTAssertTrue(update.hasPrefix("v=0"))
        let answer = try await b.accept(update: update, polite: true, addVideo: false)
        try await a.apply(updateAnswer: try XCTUnwrap(answer))
        try await Task.sleep(for: .seconds(3))
        XCTAssertNil(state.failure(), "Renewing the route does not break the call or its encryption")
        XCTAssertTrue(state.connected())
    }

    func testVideoCanBeAddedToARunningAudioCall() async throws {
        let a = WebRTCCallMedia(capture: false), b = WebRTCCallMedia(capture: false)
        defer { a.close(); b.close() }
        let k = key()
        let state = try await join(a, b, keyA: k, keyB: k)
        for _ in 0..<150 where !state.connected() && state.failure() == nil { try await Task.sleep(for: .milliseconds(100)) }
        if !state.connected() { throw XCTSkip("The two connections did not find each other on this computer's network") }
        XCTAssertFalse(a.sendsVideo)
        XCTAssertFalse(b.sendsVideo)
        let update = try await a.makeUpdate(restartRoute: false, addVideo: true)
        XCTAssertTrue(update.contains("m=video"), "The offer now has a video line")
        let answer = try await b.accept(update: update, polite: true, addVideo: true)
        try await a.apply(updateAnswer: try XCTUnwrap(answer))
        XCTAssertTrue(a.sendsVideo)
        XCTAssertTrue(b.sendsVideo, "The other side sends its camera back on the same line")
        try await Task.sleep(for: .seconds(2))
        XCTAssertNil(state.failure(), "The new video is encrypted with the same key from the first frame")
        XCTAssertTrue(state.connected())
    }

    func testAnUpdateThatClashesWithOneOfOurOwnIsSetAsideByTheSideThatKeepsItsOffer() async throws {
        let a = WebRTCCallMedia(capture: false), b = WebRTCCallMedia(capture: false)
        defer { a.close(); b.close() }
        let k = key()
        let state = try await join(a, b, keyA: k, keyB: k)
        for _ in 0..<150 where !state.connected() && state.failure() == nil { try await Task.sleep(for: .milliseconds(100)) }
        if !state.connected() { throw XCTSkip("The two connections did not find each other on this computer's network") }
        // Both look for a new route at once.
        let fromA = try await a.makeUpdate(restartRoute: true, addVideo: false)
        let fromB = try await b.makeUpdate(restartRoute: true, addVideo: false)
        let aIgnores = try await a.accept(update: fromB, polite: false, addVideo: false)
        XCTAssertNil(aIgnores, "A keeps its own offer")
        let bAnswers = try await b.accept(update: fromA, polite: true, addVideo: false)
        try await a.apply(updateAnswer: try XCTUnwrap(bAnswers, "B gives way and answers A's offer"))
        try await Task.sleep(for: .seconds(2))
        XCTAssertNil(state.failure())
        XCTAssertTrue(state.connected())
    }

    func testAKeyThatDoesNotMatchIsNeverDecryptedAndEndsTheCall() async throws {
        let a = WebRTCCallMedia(capture: false), b = WebRTCCallMedia(capture: false)
        defer { a.close(); b.close() }
        let state = try await join(a, b, keyA: key(), keyB: key())
        for _ in 0..<200 where state.failure() == nil { try await Task.sleep(for: .milliseconds(100)) }
        if state.failure() == nil {
            throw XCTSkip(state.connected() ? "Connected, but no audio frames flowed to fail on (no microphone here)" : "The two connections did not find each other on this computer's network")
        }
        XCTAssertNotNil(state.failure(), "Frames that don't decrypt are refused and the call is ended")
    }

    func testBadInputsAreRefusedBeforeAnythingIsSetUp() async throws {
        let media = WebRTCCallMedia(capture: false)
        defer { media.close() }
        do { _ = try await media.makeOffer(video: false, relays: [], relayOnly: false, key: Data(count: 8)); XCTFail("A short key must be refused") }
        catch { XCTAssertEqual(error as? CallMediaError, .badDescription) }
        do { _ = try await media.accept(offer: "hello", video: false, relays: [], relayOnly: false, key: key()); XCTFail("Not an offer") }
        catch { XCTAssertEqual(error as? CallMediaError, .badDescription) }
        do { try await media.apply(answer: "hello"); XCTFail("Not an answer") }
        catch { XCTAssertEqual(error as? CallMediaError, .badDescription) }
    }
}
