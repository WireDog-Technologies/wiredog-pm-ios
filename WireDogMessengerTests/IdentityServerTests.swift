import LibSignalClient
import XCTest
@testable import WireDogMessenger

/// One key per account, through the real server: a repeated first message is asked for again and shown once, a first
/// contact is asked about until the list has them, and a wrong answer leaves everything as it was. Needs
/// a local test server (not included in this repository).
@MainActor
final class IdentityServerTests: XCTestCase {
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
        let accounts: ServerAccounts
        let stateFile: URL
        let vault: LocalVault
        let id: String
        var state: ProtocolStateFile { ProtocolStateFile(file: stateFile, vault: vault) }
    }

    override func setUp() { TestServer.trustTheTestLog() }
    override func tearDown() { TransparencyTrust.override = nil }

    private func phone(_ name: String) async throws -> Phone {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let accounts = ServerAccounts(baseURL: base, store: MemoryKeyStore())
        try await accounts.claim(handle: "\(name)\(Int.random(in: 1000...9999)).bcdf1234")
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        let vault = LocalVault(keyStore: MemoryKeyStore())
        let root = try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!)
        let messenger = ServerMessenger(accounts: accounts, stateFile: file, vault: vault, trustRoot: root)
        messenger.conversationDelay = 0...0
        let model = AppModel(backend: UnconnectedBackend(), accounts: accounts, messenger: messenger, archive: Store(),
                             defaults: UserDefaults(suiteName: "identity-\(UUID().uuidString)")!)
        model.profile.displayName = name
        model.finishOnboarding()
        return Phone(model: model, messenger: messenger, accounts: accounts, stateFile: file, vault: vault,
                     id: try XCTUnwrap(try accounts.savedAccount()?.accountID))
    }

    private func know(_ a: Phone, _ b: Phone, name: String) {
        a.model.chats.append(Chat(kind: .direct(Contact(accountID: b.id, name: name, tone: .amber)), title: name, tone: .amber))
    }

    private func settle(_ phones: [Phone], rounds: Int = 20) async {
        for _ in 0..<rounds {
            try? await Task.sleep(for: .milliseconds(100))
            for phone in phones { await phone.model.checkInbox() }
        }
    }

    private func incoming(_ phone: Phone) -> [String] {
        (phone.model.chats.first?.messages ?? []).compactMap { message in
            guard case .text(let text) = message.body, !message.outgoing else { return nil }
            return text
        }
    }

    /// Takes all of an account's one-time keys, so the next first message is made with the reusable one.
    private func useUpOneTimeKeys(of phone: Phone) async throws {
        let taker = ServerAccounts(baseURL: base, store: MemoryKeyStore())
        try await taker.claim(handle: "taker\(Int.random(in: 1000...9999)).bcdf1234")
        let account = try XCTUnwrap(try taker.savedAccount())
        let body = try JSONSerialization.data(withJSONObject: ["accountId": phone.id])
        for _ in 0..<DeviceAccount.oneTimeKeyCount { _ = try await taker.send("POST", "v1/keys/bundle", body: body, as: account) }
    }

    func testThreeFirstMessagesAndASessionResetAfterTheFirstShowEachExactlyOnce() async throws {
        try await threeFirstMessages(reusableKey: true)
    }

    func testTheSameWithOneTimeKeys() async throws {
        try await threeFirstMessages(reusableKey: false)
    }

    private func threeFirstMessages(reusableKey: Bool) async throws {
        let alice = try await phone("idal"), bob = try await phone("idbo")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        if reusableKey { try await useUpOneTimeKeys(of: bob) }
        let chat = alice.model.chats[0].id

        alice.model.send("one", to: chat)
        try await Task.sleep(for: .milliseconds(600))
        await settle([bob], rounds: 5)
        XCTAssertEqual(incoming(bob), ["one"])
        // Alice has collected nothing, so what she sends next still opens the conversation the same way.
        bob.messenger.resetSession(with: alice.id, device: nil)
        alice.model.send("two", to: chat)
        try await Task.sleep(for: .milliseconds(400))
        alice.model.send("three", to: chat)
        try await Task.sleep(for: .milliseconds(600))
        await settle([bob], rounds: 8)
        if reusableKey { XCTAssertEqual(incoming(bob), ["one"], "Refused for now") }
        await settle([alice, bob], rounds: 30)

        XCTAssertEqual(incoming(bob).sorted(), ["one", "three", "two"], "All three, each once")
        // And the conversation works afterwards.
        bob.model.send("got them", to: bob.model.chats[0].id)
        await settle([alice, bob], rounds: 15)
        XCTAssertEqual(incoming(alice), ["got them"])
    }

    private func notes(_ phone: Phone) -> Int {
        (phone.model.chats.first?.messages ?? []).filter { message in
            guard case .notice(let text) = message.body else { return false }
            return text.contains("couldn't be opened")
        }.count
    }

    /// A photo is not sent again, so the chat has to say one was refused.
    func testARefusedPhotoIsSaidOnce() async throws {
        let alice = try await phone("idpa"), bob = try await phone("idpb")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        try await useUpOneTimeKeys(of: bob)
        try await alice.messenger.send(Payload(kind: .text, text: "one", id: UUID().uuidString), to: bob.id)
        await settle([bob], rounds: 5)
        XCTAssertEqual(incoming(bob), ["one"])
        bob.messenger.resetSession(with: alice.id, device: nil)
        let photo = AttachmentPointer(id: String(repeating: "a", count: 32), key: Data(repeating: 1, count: 64),
                                      digest: Data(repeating: 2, count: 32), size: 10, storedSize: 64, kind: .image, contentType: "image/jpeg")
        for _ in 0..<2 {
            try await alice.messenger.send(Payload(kind: .text, text: "", id: UUID().uuidString, attachments: [photo]), to: bob.id)
        }
        await settle([bob], rounds: 10)
        XCTAssertEqual(notes(bob), 1, "Two refused, said once")
        XCTAssertEqual(incoming(bob), ["one"])
    }

    /// The server hands the same sealed message over a second time.
    func testATrueReplayShowsNoNote() async throws {
        let alice = try await phone("idta"), bob = try await phone("idtb")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        try await useUpOneTimeKeys(of: bob)
        try await alice.messenger.send(Payload(kind: .text, text: "once", id: UUID().uuidString), to: bob.id)
        let account = try XCTUnwrap(try bob.accounts.savedAccount())
        struct Waiting: Decodable { struct Item: Decodable { var envelope: Data }; var messages: [Item] }
        let held = try JSONDecoder().decode(Waiting.self, from: try await bob.accounts.send("GET", "v1/messages", body: nil, as: account)).messages
        let envelope = try XCTUnwrap(held.first?.envelope)
        await settle([bob], rounds: 5)
        XCTAssertEqual(incoming(bob), ["once"])

        bob.messenger.resetSession(with: alice.id, device: nil)
        let body = try JSONSerialization.data(withJSONObject: [
            "accountId": bob.id,
            "messages": [["deviceNumber": 1, "registrationId": account.registration.registrationId, "envelope": envelope.base64EncodedString()]],
        ])
        _ = try await alice.accounts.send("POST", "v1/messages", body: body, as: try XCTUnwrap(try alice.accounts.savedAccount()))
        await settle([bob], rounds: 8)
        XCTAssertEqual(notes(bob), 0)
        XCTAssertEqual(incoming(bob), ["once"])
        XCTAssertNil(try bob.state.read().sessions["\(alice.id).1"], "Nothing was set up again")
    }

    // MARK: A false alarm from the list

    /// Alice and bob, with the list made to disagree with the key alice saved for him.
    private func mismatched() async throws -> (Phone, Phone) {
        let alice = try await phone("idfa"), bob = try await phone("idfb")
        try await Task.sleep(for: .seconds(1))
        try await alice.messenger.send(Payload(kind: .request, name: "A", text: "Hi"), to: bob.id)
        var state = try alice.state.read()
        var list = state.transparency ?? TransparencyState()
        list.verified = [:]
        list.mismatched = [bob.id]
        state.transparency = list
        alice.state.write(state)
        do { try await send(alice, to: bob); XCTFail("The list blocks") } catch AccountError.transparencyFailure {}
        return (alice, bob)
    }

    private func send(_ from: Phone, to: Phone) async throws {
        try await from.messenger.send(Payload(kind: .text, text: "hello", id: UUID().uuidString), to: to.id)
    }

    func testVerifyingByHandLiftsTheBlockAndTakingItBackRestoresIt() async throws {
        let (alice, bob) = try await mismatched()
        _ = alice.messenger.setKeyVerified(true, for: bob.id)
        try await send(alice, to: bob)

        // Even with every proof looking wrong, and new sessions to make, the person's own check stands.
        TransparencyTrust.override = PrivateKey.generate().publicKey
        alice.messenger.resetSession(with: bob.id, device: nil)
        try await send(alice, to: bob)
        XCTAssertFalse(try alice.state.read().sessions.isEmpty)

        // A different key is still refused.
        var state = try alice.state.read()
        let real = state.identities[bob.id]
        state.identities[bob.id] = try DeviceAccount.generate().registration.identityKey
        state.sessions = [:]
        state.knownDevices = [:]
        alice.state.write(state)
        // (The mark was for the other key, so the list blocks again; either refusal is right.)
        do { try await send(alice, to: bob); XCTFail("Another key was accepted") }
        catch AccountError.safetyNumberChanged {} catch AccountError.transparencyFailure {}
        XCTAssertTrue(try alice.state.read().sessions.isEmpty)

        state = try alice.state.read()
        state.identities[bob.id] = real
        alice.state.write(state)
        _ = alice.messenger.setKeyVerified(false, for: bob.id)
        do { try await send(alice, to: bob); XCTFail("The normal rules are back") } catch AccountError.transparencyFailure {}
    }

    func testAGoodProofAtTheDailyCheckLiftsTheBlock() async throws {
        let (alice, bob) = try await mismatched()
        await alice.messenger.recheckContacts(now: Date())   // puts them on the daily round
        let entry = try XCTUnwrap(try alice.state.read().transparency?.waiting?[bob.id])
        XCTAssertGreaterThan(entry.next.timeIntervalSinceNow, 86_000)
        XCTAssertFalse(alice.messenger.keyCheckLine(for: bob.id))
        await alice.messenger.recheckContacts(now: Date().addingTimeInterval(2 * 86_400))
        try await send(alice, to: bob)
    }

    // MARK: What "Verified" vouches for

    /// A device being set up again: the account record holds bob (with or without his key), the backup says Verified.
    private func restored(withKey: Bool) async throws -> (Phone, Phone, AppModel) {
        let alice = try await phone("idra"), bob = try await phone("idrb")
        try await Task.sleep(for: .seconds(1))
        let key = withKey ? try XCTUnwrap(try bob.accounts.savedAccount()).registration.identityKey : nil
        var saved = ArchivedChat(id: UUID(), accountID: bob.id, person: ArchivedPerson(name: "Bob", tone: .amber, age: .new),
                                 preview: "", time: "", unread: 0, messages: [])
        saved.verified = true
        let content = AccountRecord.Content(
            displayName: "A", handle: "alice.bcdf1234",
            contacts: [AccountRecord.Contact(accountID: bob.id, name: "Bob", nickname: nil, tone: .amber, age: .new, identityKey: key)],
            settings: AccountRecord.Settings(readReceipts: true, typingIndicators: true, defaultTimer: "off",
                                             hideInSwitcher: false, appLock: false, maximumPrivacy: false))
        let model = AppModel(backend: UnconnectedBackend(), accounts: alice.accounts, messenger: alice.messenger, archive: Store(),
                             recovery: StubRecovery(content: content), backups: StubBackups(data: ArchiveData(chats: [saved], pending: [:])),
                             defaults: UserDefaults(suiteName: "restored-\(UUID().uuidString)")!)
        try await model.restoreAccount(words: RecoveryKey.generate().words()) { _ in }
        return (alice, bob, model)
    }

    private func listDisagrees(_ alice: Phone, about bob: Phone) throws {
        var state = try alice.state.read()
        var list = state.transparency ?? TransparencyState()
        list.mismatched = [bob.id]
        list.verified = [:]
        state.transparency = list
        alice.state.write(state)
    }

    func testARestoreWithoutTheKeyDoesNotKeepVerified() async throws {
        let (alice, bob, model) = try await restored(withKey: false)
        XCTAssertEqual(model.chats.first?.contact?.verified, false)
        try await send(alice, to: bob)               // the key is first seen now
        model.removeExpired()                        // the catch-up runs and must not mark it
        try listDisagrees(alice, about: bob)
        do { try await send(alice, to: bob); XCTFail("The list should block") } catch AccountError.transparencyFailure {}
        XCTAssertNil(try alice.state.read().verifiedKeys?[bob.id])
    }

    func testARestoreWithTheKeyKeepsVerifiedAndRefusesAnotherKey() async throws {
        let (alice, bob, model) = try await restored(withKey: true)
        XCTAssertEqual(model.chats.first?.contact?.verified, true)
        try listDisagrees(alice, about: bob)
        try await send(alice, to: bob)
        var state = try alice.state.read()
        state.identities[bob.id] = try DeviceAccount.generate().registration.identityKey
        state.sessions = [:]
        state.knownDevices = [:]
        alice.state.write(state)
        do { try await send(alice, to: bob); XCTFail("Another key was accepted") }
        catch AccountError.safetyNumberChanged {} catch AccountError.transparencyFailure {}
        XCTAssertTrue(try alice.state.read().sessions.isEmpty)
    }

    func testAContactVerifiedBeforeThisVersionStaysSoAfterTheUpdate() async throws {
        let alice = try await phone("idva"), bob = try await phone("idvb")
        try await send(alice, to: bob)
        // As the older version left it: a key for each device, the chat shown as Verified, nothing else.
        var state = try alice.state.read()
        state.identities["\(bob.id).1"] = state.identities.removeValue(forKey: bob.id)
        state.newKeys = nil
        state.transparency = nil
        alice.state.write(state)
        var contact = Contact(accountID: bob.id, name: "Bob", tone: .amber)
        contact.verified = true
        alice.model.chats = [Chat(kind: .direct(contact), title: "Bob", tone: .amber)]
        alice.model.removeExpired()
        XCTAssertNotNil(try alice.state.read().verifiedKeys?[bob.id])
        try listDisagrees(alice, about: bob)
        try await send(alice, to: bob)
    }

    func testAFirstContactIsAskedAboutAgainUntilTheListHasThem() async throws {
        let alice = try await phone("idra"), bob = try await phone("idrb")
        try await Task.sleep(for: .seconds(1))   // the test server publishes twice a second
        try await alice.messenger.send(Payload(kind: .request, name: "A", text: "Hi"), to: bob.id)
        // As if bob had not been listed when his keys were fetched.
        var state = try alice.state.read()
        state.transparency?.verified = [:]
        var mine = state.transparency ?? TransparencyState()
        mine.waiting = [bob.id: .init(since: .distantPast, next: .distantPast)]
        state.transparency = mine
        alice.state.write(state)
        XCTAssertTrue(alice.messenger.keyCheckLine(for: bob.id))
        XCTAssertEqual(alice.messenger.transparencyStatus(for: bob.id), .unverified)
        await alice.messenger.recheckContacts()
        guard case .verified = alice.messenger.transparencyStatus(for: bob.id) else { return XCTFail("Not checked") }
        XCTAssertFalse(alice.messenger.keyCheckLine(for: bob.id))
    }

    func testNotYetStaysWhileTheListCannotBeAsked() async throws {
        let alice = try await phone("idoa")
        var state = try alice.state.read()
        var mine = state.transparency ?? TransparencyState()
        let unknown = UUID().uuidString.lowercased()
        mine.waiting = [unknown: .init(since: .distantPast, next: .distantPast)]
        state.transparency = mine
        alice.state.write(state)
        await alice.messenger.recheckContacts()
        XCTAssertEqual(alice.messenger.transparencyStatus(for: unknown), .unverified)
        XCTAssertTrue(alice.messenger.keyCheckLine(for: unknown))
        let entry = try XCTUnwrap(try alice.state.read().transparency?.waiting?[unknown])
        XCTAssertEqual(entry.tries, 1)
        XCTAssertGreaterThan(entry.next, Date())
    }

    func testAWrongProofOrAnotherKeyBlocksAndLeavesEverythingAsItWas() async throws {
        let alice = try await phone("idwa"), bob = try await phone("idwb")
        try await Task.sleep(for: .seconds(1))
        TransparencyTrust.override = PrivateKey.generate().publicKey   // every proof now looks wrong
        do { try await alice.messenger.send(Payload(kind: .request, name: "A", text: "Hi"), to: bob.id); XCTFail("Sent anyway") }
        catch AccountError.transparencyFailure {}
        var state = try alice.state.read()
        XCTAssertTrue(state.sessions.isEmpty)
        XCTAssertNil(state.identities[bob.id])
        XCTAssertNil(state.knownDevices[bob.id])

        TestServer.trustTheTestLog()
        state.identities[bob.id] = try DeviceAccount.generate().registration.identityKey   // another key is already known
        alice.state.write(state)
        do { try await alice.messenger.send(Payload(kind: .request, name: "A", text: "Hi"), to: bob.id); XCTFail("Sent anyway") }
        catch AccountError.safetyNumberChanged {}
        XCTAssertEqual(try alice.state.read().identities[bob.id], state.identities[bob.id], "The saved key is never replaced")
        XCTAssertTrue(try alice.state.read().sessions.isEmpty)
    }

    /// With no proof at all, a contact already known is never held up.
    func testAMissingProofNeverBlocksAKnownContact() async throws {
        let alice = try await phone("idma"), bob = try await phone("idmb")
        try await alice.messenger.send(Payload(kind: .request, name: "A", text: "Hi"), to: bob.id)
        var state = try alice.state.read()
        state.transparency = TransparencyState()
        state.sessions = [:]
        alice.state.write(state)
        TransparencyTrust.override = nil   // the test host's own address: prod's key, which this server's lists don't carry
        TransparencyTrust.serverOverride = URL(string: "https://intwpmconnect.wiredogvpn.com")
        defer { TransparencyTrust.serverOverride = nil }
        try await alice.messenger.send(Payload(kind: .text, text: "still goes", id: UUID().uuidString), to: bob.id)
    }
}

/// A Recovery Key whose restore hands back a given record, for the account the device is already signed in to.
private struct StubRecovery: RecoveryService {
    let content: AccountRecord.Content
    var hasKey: Bool { true }
    func words() -> [String]? { nil }
    func createKey(_ content: AccountRecord.Content) async throws -> [String] { [] }
    func rotateKey(_ content: AccountRecord.Content) async throws -> [String] { [] }
    func update(_ content: AccountRecord.Content) async throws {}
    func restore(words: [String], progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content { self.content }
    func delete() async {}
}

private struct StubBackups: BackupService {
    let data: ArchiveData
    var hasKey: Bool { true }
    func upload(_ data: ArchiveData) async throws {}
    func sealed(_ data: ArchiveData) throws -> Data { Data() }
    func fetch(words: [String]) async throws -> ArchiveData? { data }
    func open(_ sealed: Data, words: [String]) throws -> ArchiveData { data }
    func delete() async {}
}
