import LibSignalClient
import XCTest
@testable import WireDogMessenger

private final class MemoryStore: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

/// The real app code against a real copy of the server. Runs only where a server is listening on
/// this Mac (the simulator); on a phone it is skipped.
final class RecoveryIntegrationTests: XCTestCase {
    override func setUp() { TestServer.trustTheTestLog() }

    private let base = URL(string: "http://127.0.0.1:3999")!

    private func phone() -> (accounts: ServerAccounts, recovery: ServerRecovery, accountStore: MemoryStore, keyStore: MemoryStore) {
        let accountStore = MemoryStore(), keyStore = MemoryStore()
        let accounts = ServerAccounts(baseURL: base, store: accountStore)
        return (accounts, ServerRecovery(accounts: accounts, store: keyStore), accountStore, keyStore)
    }

    private func content(_ name: String) -> AccountRecord.Content {
        AccountRecord.Content(
            displayName: name, handle: "restore.bcdf1234",
            contacts: [AccountRecord.Contact(accountID: "11111111-1111-4111-8111-111111111111", name: "QuietRiver",
                                             nickname: "Mom", tone: .ocean, age: .overAYear)],
            settings: AccountRecord.Settings(readReceipts: false, typingIndicators: true, defaultTimer: "day",
                                             hideInSwitcher: false, appLock: true, maximumPrivacy: false))
    }

    func testANewPhoneTakesTheAccountOverWithTheKey() async throws {
        do {
            _ = try await URLSession.shared.data(from: base.appending(path: "health"))
        } catch {
            throw XCTSkip("No test server on this Mac")
        }

        // The first phone: an account, a handle and a Recovery Key.
        let first = phone()
        try await first.accounts.claim(handle: "restore\(Int.random(in: 1000...9999)).bcdf1234".replacingOccurrences(of: "restore", with: "restore"))
        let account = try XCTUnwrap(try first.accounts.savedAccount())
        let words = try await first.recovery.createKey(content("PurpleCow"))
        XCTAssertEqual(words.count, 24)
        XCTAssertEqual(first.recovery.words(), words)
        let shown = await first.recovery.finishNewKey()
        XCTAssertEqual(shown, .good)
        _ = try await first.accounts.send("GET", "v1/messages", body: nil, as: account)

        // The record is brought up to date when something changes.
        try await first.recovery.update(content("PurpleCow Two"))

        // A second phone with only the words.
        let second = phone()
        var steps: [Int] = []
        let restored = try await second.recovery.restore(words: words) { steps.append($0) }
        XCTAssertEqual(restored, content("PurpleCow Two"))
        XCTAssertEqual(steps.last, 100)
        let newAccount = try XCTUnwrap(try second.accounts.savedAccount())
        XCTAssertEqual(newAccount.accountID, account.accountID, "Same account")
        XCTAssertEqual(newAccount.registration.identityKey, account.registration.identityKey, "Same identity: contacts see no change")
        XCTAssertNotEqual(newAccount.registration.deviceSecret, account.registration.deviceSecret)
        XCTAssertEqual(second.recovery.words(), words, "The new phone holds the key too")

        // The new phone works. The old one is signed out.
        _ = try await second.accounts.send("GET", "v1/messages", body: nil, as: newAccount)
        do {
            _ = try await first.accounts.send("GET", "v1/messages", body: nil, as: account)
            XCTFail("The old phone should be signed out")
        } catch {
            XCTAssertEqual(error as? AccountError, .signedOut)
        }

        // A new key replaces the old one: the old words stop working.
        let newWords = try await second.recovery.rotateKey(content("PurpleCow Two"))
        let finished = await second.recovery.finishNewKey()
        XCTAssertEqual(finished, .good)
        XCTAssertNotEqual(newWords, words)
        let third = phone()
        do {
            _ = try await third.recovery.restore(words: words) { _ in }
            XCTFail("The old key should no longer find anything")
        } catch {
            XCTAssertEqual(error as? AccountError, .noAccountForKey)
        }
        _ = try await third.recovery.restore(words: newWords) { _ in }
        XCTAssertEqual(try third.accounts.savedAccount()?.accountID, account.accountID)

        // A mistyped word is caught before anything is sent.
        var typo = newWords
        typo[0] = typo[0] == "zoo" ? "abandon" : "zoo"
        do {
            _ = try await phone().recovery.restore(words: typo) { _ in }
            XCTFail("A bad checksum should be refused")
        } catch {
            XCTAssertEqual(error as? AccountError, .invalidKey)
        }
    }

    private final class Kept: Archive {
        var data: ArchiveData?
        func load() -> ArchiveData? { data }
        func save(_ data: ArchiveData) { self.data = data }
        func clear() { data = nil }
    }

    private typealias App = (model: AppModel, accounts: ServerAccounts, recovery: ServerRecovery, keys: MemoryStore, words: [String])

    /// An app on the test server, with an account, a Recovery Key and one chat.
    @MainActor private func app() async throws -> App {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        TestServer.trustTheTestLog()
        let phone = phone()
        try await phone.accounts.claim(handle: "keep\(Int.random(in: 1000...9999)).bcdf1234")
        let messenger = ServerMessenger(accounts: phone.accounts,
                                        stateFile: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json"),
                                        vault: LocalVault(keyStore: MemoryKeyStore()))
        let model = AppModel(backend: UnconnectedBackend(), accounts: phone.accounts, messenger: messenger, archive: Kept(),
                             recovery: phone.recovery, defaults: UserDefaults(suiteName: "keep-\(UUID().uuidString)")!)
        model.finishOnboarding()
        let words = try await model.prepareRecoveryKey()
        model.chats = [Chat(kind: .direct(Contact(accountID: "11111111-1111-4111-8111-111111111111", name: "QuietRiver", tone: .ocean)),
                            title: "QuietRiver", tone: .ocean,
                            messages: [Message(body: .text("keep me"), outgoing: true, time: "9:00", status: .sent)])]
        return (model, phone.accounts, phone.recovery, phone.keyStore, words)
    }

    /// The server's real plain refusal, made by holding a secret it doesn't know. Returns the good account.
    private func spoilSignIn(_ accounts: ServerAccounts) throws -> Data {
        let good = try XCTUnwrap(try accounts.store.load())
        var account = try XCTUnwrap(try accounts.savedAccount())
        account.registration.deviceSecret = Data(repeating: 7, count: 32)
        try accounts.store.save(JSONEncoder().encode(account))
        return good
    }

    @MainActor func testAWrongAnswerErasesNothingAndClearsByItself() async throws {
        let app = try await app()
        let good = try spoilSignIn(app.accounts)
        await app.model.checkInbox()
        XCTAssertTrue(app.model.signInRefused)
        do { try await app.model.replaceHandle(); XCTFail("Refused") } catch {
            XCTAssertEqual(error as? AccountError, .unauthorized)
        }
        XCTAssertNotNil(try app.accounts.savedAccount(), "The account is kept")
        XCTAssertEqual(app.model.chats.count, 1)
        try app.accounts.store.save(good)
        app.model.retrySignInNow()
        await app.model.checkInbox()
        XCTAssertFalse(app.model.signInRefused)
        XCTAssertEqual(app.model.chats.first?.messages.count, 1)
    }

    @MainActor func testRestoringTheSameAccountKeepsItsChats() async throws {
        let app = try await app()
        _ = try spoilSignIn(app.accounts)
        await app.model.checkInbox()
        try await app.model.restoreAccount(words: app.words) { _ in }
        XCTAssertFalse(app.model.signInRefused)
        XCTAssertEqual(app.model.chats.first?.messages.first?.body, .text("keep me"))
        _ = try await app.accounts.send("GET", "v1/messages", body: nil, as: try XCTUnwrap(try app.accounts.savedAccount()))
    }

    func testANewAccountNeverReusesSavedWords() async throws {
        let app = try await app()
        let old = try XCTUnwrap(app.accounts.accountID)
        let oldKey = try XCTUnwrap(try app.keys.load())

        // A new account on the same device, with the old key still stored.
        app.accounts.forget()
        try await app.accounts.claim(handle: "fresh\(Int.random(in: 1000...9999)).bcdf1234")
        let fresh = try await app.recovery.createKey(content("Fresh"))
        XCTAssertNotEqual(fresh, app.words)
        XCTAssertNotEqual(try app.keys.load(), oldKey)
        // Made again for the same account, the key is kept.
        let again = try await app.recovery.createKey(content("Fresh"))
        XCTAssertEqual(again, fresh)

        let other = phone()
        _ = try await other.recovery.restore(words: app.words) { _ in }
        XCTAssertEqual(other.accounts.accountID, old, "The old words still bring the old account back")
    }
}

/// Deleting the app and installing it again: the Recovery Key stays in the Keychain, the rest of the phone is empty.
final class ReinstallIntegrationTests: XCTestCase {
    override func setUp() { TestServer.trustTheTestLog() }

    func testAReinstalledPhoneFindsWhoItWasAndCanContinueAsThem() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }

        // Before: an account, a handle and a Recovery Key, all on one phone.
        let keyStore = MemoryStore()
        let before = ServerAccounts(baseURL: base, store: MemoryStore())
        try await before.claim(handle: "back\(Int.random(in: 1000...9999)).bcdf1234")
        let accountID = try XCTUnwrap(try before.savedAccount()?.accountID)
        let recovery = ServerRecovery(accounts: before, store: keyStore)
        let words = try await recovery.createKey(AccountRecord.Content(
            displayName: "PurpleCow", handle: "purplecow.bcdf1234", contacts: [],
            settings: AccountRecord.Settings(readReceipts: true, typingIndicators: true, defaultTimer: "off",
                                             hideInSwitcher: false, appLock: false, maximumPrivacy: false)))

        // After a reinstall the app's own files are gone; the Keychain item with the key is not. (Here the account store is
        // new and empty, the key store is the same one.)
        let after = ServerAccounts(baseURL: base, store: MemoryStore())
        let reinstalled = ServerRecovery(accounts: after, store: keyStore)
        let found = await reinstalled.previousAccount()
        XCTAssertEqual(found, .found(PreviousAccount(name: "PurpleCow", handle: "purplecow.bcdf1234")))

        // "Continue as PurpleCow" is the existing restore, with the words the phone already holds.
        let content = try await reinstalled.restore(words: try XCTUnwrap(reinstalled.words())) { _ in }
        XCTAssertEqual(content.displayName, "PurpleCow")
        XCTAssertEqual(try after.savedAccount()?.accountID, accountID, "Same account, not a new one")
        XCTAssertEqual(words, reinstalled.words())

        // A clean phone has no key, so it finds nothing and setup is the normal first run.
        let clean = ServerRecovery(accounts: ServerAccounts(baseURL: base, store: MemoryStore()), store: MemoryStore())
        let nothing = await clean.previousAccount()
        XCTAssertEqual(nothing, .none)

        // A key whose record is gone (for example the account was deleted from another device) is not an earlier account.
        let orphan = MemoryStore()
        try orphan.save(RecoveryKey.generate().entropy)
        let lost = await ServerRecovery(accounts: ServerAccounts(baseURL: base, store: MemoryStore()), store: orphan).previousAccount()
        XCTAssertEqual(lost, .none)
    }
}

/// A report, sent by the real app code to a real copy of the server.
final class ReportIntegrationTests: XCTestCase {
    override func setUp() { TestServer.trustTheTestLog() }

    func testAReportReachesTheServerAsChosen() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }

        let reporter = ServerAccounts(baseURL: base, store: MemoryAccountStore())
        let bad = ServerAccounts(baseURL: base, store: MemoryAccountStore())
        try await reporter.claim(handle: "reporter\(Int.random(in: 1000...9999)).bcdf1234")
        try await bad.claim(handle: "troublemaker\(Int.random(in: 1000...9999)).bcdf1234")
        let badID = try XCTUnwrap(try bad.savedAccount()?.accountID)

        try await ServerReports(accounts: reporter).send(
            Report(accountID: badID, reason: .scam, note: "Wants gift cards", messages: ["send gift cards", "now"]))

        // Reading back what the server stored needs a small helper that only some test servers have.
        let data: Data
        do { (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:3998")!) } catch { throw XCTSkip("No read-back helper on this test server") }
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let row = try XCTUnwrap(rows.last)
        XCTAssertEqual(row["reason"] as? String, "scam")
        XCTAssertEqual(row["note"] as? String, "Wants gift cards")
        XCTAssertEqual(row["messages"] as? [String], ["send gift cards", "now"])
        XCTAssertEqual(row["reporter_age"] as? String, "under_week")
    }
}

private final class MemoryAccountStore: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

private final class KeyTestStore: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

/// The phone's key top-up, against a real copy of the server.
@MainActor
final class KeyTopUpIntegrationTests: XCTestCase {
    override func setUp() { TestServer.trustTheTestLog() }

    func testThePhoneRefillsItsKeysWhenTheServerRunsLow() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }

        let owner = ServerAccounts(baseURL: base, store: KeyTestStore())
        let visitor = ServerAccounts(baseURL: base, store: KeyTestStore())
        try await owner.claim(handle: "keys\(Int.random(in: 1000...9999)).bcdf1234")
        try await visitor.claim(handle: "visitor\(Int.random(in: 1000...9999)).bcdf1234")
        let ownerAccount = try XCTUnwrap(try owner.savedAccount())
        let visitorAccount = try XCTUnwrap(try visitor.savedAccount())
        let ownerID = try XCTUnwrap(ownerAccount.accountID)

        struct Counts: Decodable { var oneTimeKeys: Int; var postQuantumKeys: Int }
        func counts() async throws -> Counts {
            try JSONDecoder().decode(Counts.self, from: try await owner.send("GET", "v1/keys", body: nil, as: ownerAccount))
        }
        let start = try await counts()
        XCTAssertEqual(start.oneTimeKeys, 20)

        // Other people start conversations: each one uses up a key of each kind.
        let body = try JSONSerialization.data(withJSONObject: ["accountId": ownerID])
        for _ in 0..<12 { _ = try await visitor.send("POST", "v1/keys/bundle", body: body, as: visitorAccount) }
        let low = try await counts()
        XCTAssertEqual(low.oneTimeKeys, 8)

        // Plenty left: nothing is added. Low: the phone adds more.
        let messenger = ServerMessenger(accounts: owner,
                                        stateFile: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json"))
        await messenger.maintainKeys()
        let after = try await counts()
        XCTAssertEqual(after.oneTimeKeys, 28)
        XCTAssertEqual(after.postQuantumKeys, 28)

        // The new private keys are kept on the phone, and the old numbers are not reused.
        let saved = try XCTUnwrap(try owner.savedAccount())
        XCTAssertEqual(saved.preKeys.count, 40, "20 original, 20 new")
        let ids = try saved.preKeys.map { try PreKeyRecord(bytes: $0).id }
        XCTAssertEqual(Set(ids).count, ids.count)

        // Two weeks on, the signed and last-resort keys are replaced, and the server hands out the new ones.
        struct Bundle: Decodable {
            struct Key: Decodable { var keyId: UInt32 }
            struct Device: Decodable { var signedKey: Key; var postQuantumKey: Key }
            var devices: [Device]
        }
        func offered() async throws -> Bundle.Device {
            let data = try await visitor.send("POST", "v1/keys/bundle", body: body, as: visitorAccount)
            return try JSONDecoder().decode(Bundle.self, from: data).devices[0]
        }
        let before = try await offered()
        XCTAssertEqual(before.signedKey.keyId, 1)
        var aged = try XCTUnwrap(try owner.savedAccount())
        aged.keysRotatedAt = Date().addingTimeInterval(-15 * 24 * 3600)
        try owner.store.save(JSONEncoder().encode(aged))
        let again = ServerMessenger(accounts: owner,
                                    stateFile: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json"))
        await again.maintainKeys()
        let rotated = try XCTUnwrap(try owner.savedAccount())
        XCTAssertEqual(rotated.registration.signedKey.keyId, 2)
        XCTAssertNotNil(rotated.keysRotatedAt)
        XCTAssertEqual(rotated.retiredSignedKeys?.count, 1)
        let afterRotation = try await offered()
        XCTAssertEqual(afterRotation.signedKey.keyId, 2, "The server now offers the new signed key")

        // A second look straight away asks nothing of the server.
        let beforeThrottle = try await counts()
        for _ in 0..<5 { _ = try await visitor.send("POST", "v1/keys/bundle", body: body, as: visitorAccount) }
        await messenger.maintainKeys()
        let last = try await counts()
        XCTAssertEqual(last.oneTimeKeys, beforeThrottle.oneTimeKeys - 5, "Throttled: not checked again within ten minutes")
    }
}

/// Two phones talking through a real copy of the server, with sealed sender on.
/// The test server signs with a trust root made just for tests; its public half is below.
@MainActor
final class SealedSenderIntegrationTests: XCTestCase {
    override func setUp() { TestServer.trustTheTestLog() }

    static let testRoot = "BVNZ6jg6yBSDic19CodmiEZRK+eE9tWfWCAgjrzwjcBr"

    private func phone(_ base: URL, _ handle: String, root: PublicKey? = nil) async throws -> (messenger: ServerMessenger, id: String) {
        let accounts = ServerAccounts(baseURL: base, store: KeyTestStore())
        try await accounts.claim(handle: handle)
        let id = try XCTUnwrap(try accounts.savedAccount()?.accountID)
        let trust = try root ?? PublicKey(Data(base64Encoded: Self.testRoot)!)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        return (ServerMessenger(accounts: accounts, stateFile: file, vault: LocalVault(keyStore: KeyTestStore()), trustRoot: trust), id)
    }

    private func waitingFor(_ messenger: ServerMessenger) async throws -> [Incoming] {
        for _ in 0..<20 {
            let got = try await messenger.receive()
            if !got.isEmpty { return got }
            try await Task.sleep(for: .milliseconds(100))
        }
        return []
    }

    func testMessagesAreSealedAndContactsLearnEachOthersDeliveryKeys() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let alice = try await phone(base, "alice\(Int.random(in: 1000...9999)).bcdf1234")
        let bob = try await phone(base, "bobby\(Int.random(in: 1000...9999)).bcdf1234")

        // A first request has no delivery key to use, so it is signed in. It carries Alice's key.
        XCTAssertFalse(alice.messenger.knowsDeliveryKey(of: bob.id))
        try await alice.messenger.send(Payload(kind: .request, name: "Alice", text: "Hi Bob"), to: bob.id)
        let first = try await waitingFor(bob.messenger)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].from, alice.id, "The name is inside the sealed message")
        XCTAssertEqual(first[0].payload.text, "Hi Bob")
        XCTAssertTrue(bob.messenger.knowsDeliveryKey(of: alice.id))

        // Bob can now send to Alice without signing in, and his reply carries his key.
        try await bob.messenger.send(Payload(kind: .accept, name: "Bob"), to: alice.id)
        let reply = try await waitingFor(alice.messenger)
        XCTAssertEqual(reply.first?.from, bob.id)
        XCTAssertTrue(alice.messenger.knowsDeliveryKey(of: bob.id))

        // Both directions are now sealed sends. The key is still known afterwards: had the server refused it,
        // the phone would have forgotten it.
        for round in 1...3 {
            try await alice.messenger.send(Payload(kind: .text, text: "a\(round)", id: UUID().uuidString), to: bob.id)
            let toBob = try await waitingFor(bob.messenger)
            XCTAssertEqual(toBob.first?.payload.text, "a\(round)")
            try await bob.messenger.send(Payload(kind: .text, text: "b\(round)", id: UUID().uuidString), to: alice.id)
            let toAlice = try await waitingFor(alice.messenger)
            XCTAssertEqual(toAlice.first?.payload.text, "b\(round)")
        }
        XCTAssertTrue(alice.messenger.knowsDeliveryKey(of: bob.id))
        XCTAssertTrue(bob.messenger.knowsDeliveryKey(of: alice.id))
    }

    /// Bob restores his account on a new phone while Alice keeps hers. They must still reach each other both ways,
    /// receipts included.
    func testAContactStillReachesAPhoneThatRestoredItsAccount() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let alice = try await phone(base, "alicr\(Int.random(in: 1000...9999)).bcdf1234")
        // Bob keeps his accounts and recovery so a second phone can take over.
        let bobAccounts = ServerAccounts(baseURL: base, store: KeyTestStore())
        try await bobAccounts.claim(handle: "bobrs\(Int.random(in: 1000...9999)).bcdf1234")
        let bobID = try XCTUnwrap(try bobAccounts.savedAccount()?.accountID)
        let trust = try PublicKey(Data(base64Encoded: Self.testRoot)!)
        func messenger(_ accounts: ServerAccounts) -> ServerMessenger {
            let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
            return ServerMessenger(accounts: accounts, stateFile: file, vault: LocalVault(keyStore: KeyTestStore()), trustRoot: trust)
        }
        let bob = messenger(bobAccounts)
        let recovery = ServerRecovery(accounts: bobAccounts, store: KeyTestStore())
        let content = AccountRecord.Content(
            displayName: "Bob", handle: "bobrs.bcdf1234", contacts: [],
            settings: AccountRecord.Settings(readReceipts: true, typingIndicators: true, defaultTimer: "off",
                                             hideInSwitcher: false, appLock: false, maximumPrivacy: false))
        let words = try await recovery.createKey(content)

        // An established chat, in both directions.
        try await alice.messenger.send(Payload(kind: .request, name: "Alice", text: "Hi"), to: bobID)
        _ = try await waitingFor(bob)
        try await bob.send(Payload(kind: .accept, name: "Bob"), to: alice.id)
        _ = try await waitingFor(alice.messenger)
        try await alice.messenger.send(Payload(kind: .text, text: "before", id: UUID().uuidString), to: bobID)
        _ = try await waitingFor(bob)

        // Bob's account moves to a new phone with only the words.
        let newAccounts = ServerAccounts(baseURL: base, store: KeyTestStore())
        _ = try await ServerRecovery(accounts: newAccounts, store: KeyTestStore()).restore(words: words) { _ in }
        let bob2 = messenger(newAccounts)

        // The new phone writes first, as in the app.
        let sentID = UUID().uuidString
        try await bob2.send(Payload(kind: .text, text: "from the new phone", id: sentID), to: alice.id)
        let atAlice = try await waitingFor(alice.messenger)
        XCTAssertEqual(atAlice.first?.payload.text, "from the new phone")

        // Alice's notice that it arrived has to get back to the new phone.
        try await alice.messenger.send(Payload(kind: .delivered, ids: [sentID]), to: bobID)
        let back = try await waitingFor(bob2)
        XCTAssertEqual(back.first?.payload.kind, .delivered, "The delivered notice reaches the restored phone")

        // And plain messages from Alice reach it too.
        try await alice.messenger.send(Payload(kind: .text, text: "welcome back", id: UUID().uuidString), to: bobID)
        let text = try await waitingFor(bob2)
        XCTAssertEqual(text.first?.payload.text, "welcome back")
    }

    /// Two programs on one phone, as the app and its notification extension are: one account, one set of files.
    func testTheExtensionAndTheAppShareAnAccountAndNothingIsReadTwice() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let alice = try await phone(base, "alich\(Int.random(in: 1000...9999)).bcdf1234")

        let keychain = KeyTestStore(), vaultKey = KeyTestStore()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        let root = try PublicKey(Data(base64Encoded: Self.testRoot)!)
        let appAccounts = ServerAccounts(baseURL: base, store: keychain)
        try await appAccounts.claim(handle: "bobby\(Int.random(in: 1000...9999)).bcdf1234")
        let bobID = try XCTUnwrap(try appAccounts.savedAccount()?.accountID)
        let app = ServerMessenger(accounts: appAccounts, stateFile: file, vault: LocalVault(keyStore: vaultKey), trustRoot: root)
        let ext = ServerMessenger(accounts: ServerAccounts(baseURL: base, store: keychain), stateFile: file,
                                  vault: LocalVault(keyStore: vaultKey), trustRoot: root)

        // A message arrives while the app is closed: the extension reads it, and shows it.
        try await alice.messenger.send(Payload(kind: .request, name: "Alice", text: "Hi"), to: bobID)
        let shown = try await ext.collect()
        XCTAssertEqual(shown.map(\.payload.text), ["Hi"])
        // The app opens: it has that message at once, from the phone, with no call to the server.
        let instantly = app.takeWaiting()
        XCTAssertEqual(instantly.map(\.payload.text), ["Hi"])
        XCTAssertEqual(instantly.first?.from, alice.id)
        XCTAssertTrue(app.takeWaiting().isEmpty)
        let opened = try await app.receive()
        XCTAssertTrue(opened.isEmpty, "Already handed over, not again")
        // A second message the extension read: the usual way still delivers it once.
        try await alice.messenger.send(Payload(kind: .text, text: "Hi again", id: UUID().uuidString), to: bobID)
        _ = try await ext.collect()
        let second = try await app.receive()
        XCTAssertEqual(second.map(\.payload.text), ["Hi again"])
        let again = try await app.receive()
        XCTAssertTrue(again.isEmpty)

        // The app answers on the session the extension just used.
        try await app.send(Payload(kind: .accept, name: "Bob"), to: alice.id)
        let accepted = try await waitingFor(alice.messenger)
        XCTAssertEqual(accepted.first?.payload.kind, .accept)

        // Both read at the same moment: every message is read exactly once between them.
        for n in 1...6 { try await alice.messenger.send(Payload(kind: .text, text: "t\(n)", id: UUID().uuidString), to: bobID) }
        async let fromExtension = ext.collect()
        async let fromApp = app.receive()
        _ = try await (fromExtension, fromApp)
        var all = try await fromApp.map(\.payload.text)
        all += try await app.receive().map(\.payload.text)
        XCTAssertEqual(all.compactMap { $0 }.sorted(), ["t1", "t2", "t3", "t4", "t5", "t6"])

        // And the conversation still works both ways afterwards.
        try await app.send(Payload(kind: .text, text: "still here", id: UUID().uuidString), to: alice.id)
        let reply = try await waitingFor(alice.messenger)
        XCTAssertEqual(reply.first?.payload.text, "still here")
        let lastID = UUID().uuidString
        try await alice.messenger.send(Payload(kind: .text, text: "good", id: lastID), to: bobID)
        let last = try await ext.collect()
        XCTAssertEqual(last.last?.payload.text, "good")

        // The extension tells Alice it arrived, though the app has not opened: her message shows delivered.
        for delivery in NotificationContent.deliveries(for: last, directory: NotificationDirectory(known: [alice.id])) {
            try await ext.send(Payload(kind: .delivered, ids: delivery.ids), to: delivery.sender)
        }
        let receipts = try await waitingFor(alice.messenger)
        XCTAssertTrue(receipts.contains { $0.payload.kind == .delivered && ($0.payload.ids ?? []).contains(lastID) })
        let final = try await app.receive()
        XCTAssertEqual(final.first?.payload.text, "good")
    }

    /// Many messages both ways, the app and the extension reading at random and at once: nothing lost, nothing
    /// twice, nothing out of order, and the conversation still decrypts at the end.
    func testAHeavyConversationWithTheExtensionAndAppReadingAtOnce() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let alice = try await phone(base, "alici\(Int.random(in: 1000...9999)).bcdf1234")

        let keychain = KeyTestStore(), vaultKey = KeyTestStore()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        let root = try PublicKey(Data(base64Encoded: Self.testRoot)!)
        let appAccounts = ServerAccounts(baseURL: base, store: keychain)
        try await appAccounts.claim(handle: "bobbo\(Int.random(in: 1000...9999)).bcdf1234")
        let bobID = try XCTUnwrap(try appAccounts.savedAccount()?.accountID)
        let app = ServerMessenger(accounts: appAccounts, stateFile: file, vault: LocalVault(keyStore: vaultKey), trustRoot: root)
        let ext = ServerMessenger(accounts: ServerAccounts(baseURL: base, store: keychain), stateFile: file,
                                  vault: LocalVault(keyStore: vaultKey), trustRoot: root)

        // They know each other.
        try await alice.messenger.send(Payload(kind: .request, name: "Alice", text: "Hi"), to: bobID)
        _ = try await app.receive()
        try await app.send(Payload(kind: .accept, name: "Bob"), to: alice.id)
        _ = try await waitingFor(alice.messenger)

        var toBob: [String] = [], atBob: [String] = [], atAlice: [String] = []
        var sentByBob: [String] = []
        for round in 0..<12 {
            // Alice writes a few.
            for n in 0..<4 {
                let text = "a\(round)-\(n)"
                toBob.append(text)
                try await alice.messenger.send(Payload(kind: .text, text: text, id: UUID().uuidString), to: bobID)
            }
            // Bob's two programs read at once, in a random order, and the app may write while the extension reads.
            if Bool.random() {
                async let one = ext.collect()
                async let two = app.receive()
                _ = try await one
                atBob += try await two.compactMap(\.payload.text)
            } else {
                async let one = app.receive()
                async let two = ext.collect()
                atBob += try await one.compactMap(\.payload.text)
                _ = try await two
            }
            let text = "b\(round)"
            sentByBob.append(text)
            async let reading = ext.collect()
            try await app.send(Payload(kind: .text, text: text, id: UUID().uuidString), to: alice.id)
            _ = try await reading
            // Alice reads whatever is there.
            for _ in 0..<5 {
                let got = try await alice.messenger.receive()
                atAlice += got.compactMap(\.payload.text)
                if atAlice.count == sentByBob.count { break }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        // Whatever the extension read but the app hasn't yet taken.
        atBob += app.takeWaiting().compactMap(\.payload.text)
        atBob += try await app.receive().compactMap(\.payload.text)

        XCTAssertEqual(atBob, toBob, "Every message once, in the order it was sent")
        XCTAssertEqual(atAlice, sentByBob)
    }

    func testLongMessagesWorkUpToTheLimitAndFailCleanlyBeyond() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let alice = try await phone(base, "alicj\(Int.random(in: 1000...9999)).bcdf1234")
        let bob = try await phone(base, "bobbp\(Int.random(in: 1000...9999)).bcdf1234")
        try await alice.messenger.send(Payload(kind: .request, name: "Alice", text: "Hi"), to: bob.id)
        _ = try await waitingFor(bob.messenger)

        let ok = String(repeating: "word ", count: 6000)          // 30,000 characters
        try await alice.messenger.send(Payload(kind: .text, text: ok, id: UUID().uuidString), to: bob.id)
        let got = try await waitingFor(bob.messenger)
        XCTAssertEqual(got.first?.payload.text, ok)

        let tooLong = String(repeating: "word ", count: 20000)     // 100,000 characters
        do {
            try await alice.messenger.send(Payload(kind: .text, text: tooLong, id: UUID().uuidString), to: bob.id)
            XCTFail("A message larger than the server allows should be refused")
        } catch {
            // Refused with an error, not a crash, and the conversation still works.
        }
        try await alice.messenger.send(Payload(kind: .text, text: "after", id: UUID().uuidString), to: bob.id)
        let after = try await waitingFor(bob.messenger)
        XCTAssertEqual(after.first?.payload.text, "after")
    }

    /// Anyone who can reach an inbox can post a plain note that names a sender. It must be ignored.
    func testAPlainNoteThatNamesASenderIsIgnored() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let alice = try await phone(base, "alick\(Int.random(in: 1000...9999)).bcdf1234")
        let bob = try await phone(base, "bobbq\(Int.random(in: 1000...9999)).bcdf1234")
        let mallory = ServerAccounts(baseURL: base, store: KeyTestStore())
        try await mallory.claim(handle: "malor\(Int.random(in: 1000...9999)).bcdf1234")
        let malloryAccount = try XCTUnwrap(try mallory.savedAccount())

        // A real conversation first, so Bob has a friend to be impersonated.
        try await alice.messenger.send(Payload(kind: .request, name: "Alice", text: "Hi"), to: bob.id)
        _ = try await waitingFor(bob.messenger)

        // Mallory posts plain notes that say they are from Alice, in the old format.
        for type in [3, 2] {
            let note = #"{"from":"\#(alice.id)","device":1,"type":\#(type),"body":"AQIDBAUG"}"#
            let body = try JSONSerialization.data(withJSONObject: [
                "accountId": bob.id,
                "messages": [["deviceNumber": 1, "registrationId": 1, "envelope": Data(note.utf8).base64EncodedString()]],
            ])
            _ = try await mallory.request("POST", "v1/messages", body: body, as: malloryAccount)
        }
        let got = try await bob.messenger.receive()
        XCTAssertTrue(got.isEmpty, "Nothing came of it: no message, and no false warning about Alice")
        XCTAssertNil(bob.messenger.safetyNumberChangedFlag(for: alice.id))
    }

    /// What a group needs from the real messenger: copies to several people go side by side, each person's
    /// copies stay in the order they were written even with a random wait, and a key from the group lets a
    /// stranger be written to sealed.
    func testCopiesToSeveralPeopleKeepEachPersonsOrderWithARandomSpread() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let alice = try await phone(base, "alicl\(Int.random(in: 1000...9999)).bcdf1234")
        let bob = try await phone(base, "bobbr\(Int.random(in: 1000...9999)).bcdf1234")
        let carol = try await phone(base, "carol\(Int.random(in: 1000...9999)).bcdf1234")
        // Alice and Bob know each other; Carol is a stranger to Alice who only has a key from a group.
        try await alice.messenger.send(Payload(kind: .request, name: "Alice", text: "Hi"), to: bob.id)
        _ = try await waitingFor(bob.messenger)
        try await bob.messenger.send(Payload(kind: .accept, name: "Bob"), to: alice.id)
        _ = try await waitingFor(alice.messenger)

        let carolKey = try XCTUnwrap(carol.messenger.me?.deliveryKey)
        let started = Date()
        var tasks: [Task<Void, Error>] = []
        for n in 1...6 {
            for target in [bob.id, carol.id] {
                // Not awaited one by one: they are all in flight at once, as a group's copies are.
                tasks.append(Task { @MainActor in
                    try await alice.messenger.send(Payload(kind: .text, text: "m\(n)", id: UUID().uuidString), to: target,
                                                   spread: 0.4, deliveryKey: target == carol.id ? carolKey : nil)
                })
            }
        }
        for task in tasks { try await task.value }
        var atBob: [String] = [], atCarol: [String] = []
        for _ in 0..<30 where atBob.count < 6 || atCarol.count < 6 {
            atBob += try await bob.messenger.receive().compactMap(\.payload.text)
            atCarol += try await carol.messenger.receive().compactMap(\.payload.text)
            try await Task.sleep(for: .milliseconds(100))
        }
        let expected = (1...6).map { "m\($0)" }
        XCTAssertEqual(atBob, expected, "Bob's copies stay in order")
        XCTAssertEqual(atCarol, expected, "Carol's copies stay in order")
        // Waiting a random time per copy does not make 12 sends take 12 times as long: they run side by side.
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testAPhoneThatDoesNotTrustTheServersRootDropsTheMessage() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let alice = try await phone(base, "alicf\(Int.random(in: 1000...9999)).bcdf1234")
        let carol = try await phone(base, "carol\(Int.random(in: 1000...9999)).bcdf1234", root: PrivateKey.generate().publicKey)
        try await alice.messenger.send(Payload(kind: .request, name: "Alice", text: "Hi"), to: carol.id)
        try await Task.sleep(for: .milliseconds(300))
        let got = try await carol.messenger.receive()
        XCTAssertTrue(got.isEmpty, "A certificate her root does not vouch for is not believed")
    }

    func testARefusedDeliveryKeyFallsBackToSigningIn() async throws {
        let base = URL(string: "http://127.0.0.1:3999")!
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let alice = try await phone(base, "alicg\(Int.random(in: 1000...9999)).bcdf1234")
        let bob = try await phone(base, "bobbz\(Int.random(in: 1000...9999)).bcdf1234")
        try await alice.messenger.send(Payload(kind: .request, name: "Alice", text: "Hi"), to: bob.id)
        _ = try await waitingFor(bob.messenger)
        try await bob.messenger.send(Payload(kind: .accept, name: "Bob"), to: alice.id)
        _ = try await waitingFor(alice.messenger)

        // Alice holds a key for Bob that is wrong now (as if he restored his account).
        alice.messenger.setDeliveryKeyForTesting(Data(repeating: 9, count: 16), of: bob.id)
        try await alice.messenger.send(Payload(kind: .text, text: "still arrives", id: UUID().uuidString), to: bob.id)
        let got = try await waitingFor(bob.messenger)
        XCTAssertEqual(got.first?.payload.text, "still arrives")
        // And the next message from Bob teaches Alice his real key again.
        try await bob.messenger.send(Payload(kind: .text, text: "hello", id: UUID().uuidString), to: alice.id)
        _ = try await waitingFor(alice.messenger)
        XCTAssertTrue(alice.messenger.knowsDeliveryKey(of: bob.id))
    }
}


/// Files, end to end, through a real copy of our server and a stand-in storage service that checks signed addresses.
@MainActor
final class AttachmentIntegrationTests: XCTestCase {
    override func setUp() { TestServer.trustTheTestLog() }

    private let base = URL(string: "http://127.0.0.1:3999")!
    private let storage = URL(string: "http://127.0.0.1:3997")!

    private struct Person {
        var accounts: ServerAccounts
        var service: ServerAttachments
        var id: String
    }

    private func person(_ handle: String) async throws -> Person {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let accounts = ServerAccounts(baseURL: base, store: KeyTestStore())
        try await accounts.claim(handle: "\(handle)\(Int.random(in: 1000...9999)).bcdf1234")
        let cache = AttachmentCache(folder: FileManager.default.temporaryDirectory.appending(path: "cache-\(UUID().uuidString)"))
        return Person(accounts: accounts, service: ServerAttachments(accounts: accounts, cache: cache),
                      id: try XCTUnwrap(try accounts.savedAccount()?.accountID))
    }

    private func file(_ bytes: Int) throws -> (url: URL, data: Data) {
        let data = Data((0..<bytes).map { _ in UInt8.random(in: 0...255) })
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try data.write(to: url)
        return (url, data)
    }

    private func stored() async throws -> Int {
        Int(String(decoding: try await URLSession.shared.data(from: storage.appending(path: "__count")).0, as: UTF8.self)) ?? -1
    }

    private let photo = AttachmentDescription(kind: .image, contentType: "image/jpeg", fileName: nil, width: 640, height: 480,
                                              duration: nil, preview: Data(repeating: 7, count: 300))

    func testAFileGoesUpScrambledAndAnotherPhoneOpensIt() async throws {
        let alice = try await person("alice"), bob = try await person("bobby")
        let (input, original) = try file(300_000)
        let before = try await stored()
        let uploaded = try await alice.service.upload(input, as: photo)
        let after = try await stored()
        XCTAssertEqual(after, before + 1)
        let pointer = uploaded.pointer
        XCTAssertEqual(pointer.id.count, 32)
        XCTAssertEqual(pointer.size, 300_000)
        XCTAssertEqual(pointer.storedSize, AttachmentCipher.storedSize(forFileOf: 300_000))
        XCTAssertEqual(pointer.key.count, 64)
        XCTAssertEqual(uploaded.deleteToken.count, 32)
        XCTAssertEqual(Clean.attachments([pointer]), [pointer], "A pointer from our own upload passes the checks other phones apply")

        // Bob has none of it but the pointer, and gets the file through the server and the storage.
        let plain = try await bob.service.open(pointer)
        defer { try? FileManager.default.removeItem(at: plain) }
        XCTAssertEqual(try Data(contentsOf: plain), original)
        // What was kept on disk is the scrambled file, not the picture.
        let kept = try Data(contentsOf: bob.service.cache.url(for: pointer.id))
        XCTAssertEqual(kept.count, pointer.storedSize)
        XCTAssertNil(kept.range(of: original.prefix(64)))
        // And it is kept: a second look needs no trip.
        let first = try await bob.service.fetch(pointer)
        XCTAssertEqual(first, bob.service.cache.url(for: pointer.id))
    }

    func testTheSenderCanTakeAFileBackAndNobodyElseCan() async throws {
        let alice = try await person("alicd"), bob = try await person("bobbs")
        let (input, _) = try file(50_000)
        let uploaded = try await alice.service.upload(input, as: photo)
        let before = try await stored()
        // Bob can't, with a made-up secret.
        do { try await bob.service.delete(id: uploaded.pointer.id, token: Data(repeating: 1, count: 32)); XCTFail("Should be refused") }
        catch { XCTAssertEqual(error as? AccountError, .server(403)) }
        let stillThere = try await stored()
        XCTAssertEqual(stillThere, before)
        // Alice can.
        try await alice.service.delete(id: uploaded.pointer.id, token: uploaded.deleteToken)
        let gone = try await stored()
        XCTAssertEqual(gone, before - 1)
        do { _ = try await bob.service.fetch(uploaded.pointer); XCTFail("The file is gone") }
        catch { XCTAssertEqual(error as? AttachmentError, .expired) }
        // Deleting again is not an error.
        try await alice.service.delete(id: uploaded.pointer.id, token: uploaded.deleteToken)
    }

    func testAFileChangedInStorageIsNotAccepted() async throws {
        let alice = try await person("alicf"), bob = try await person("bobbt")
        let (input, _) = try file(40_000)
        let uploaded = try await alice.service.upload(input, as: photo)
        _ = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:3997/__corrupt?key=a/\(uploaded.pointer.id)")!)
        do { _ = try await bob.service.open(uploaded.pointer); XCTFail("A changed file must not open") }
        catch { XCTAssertEqual(error as? AttachmentError, .damaged) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bob.service.cache.url(for: uploaded.pointer.id).path), "And it isn't kept")
    }

    func testTheStorageServiceRefusesAnUploadOfTheWrongSize() async throws {
        let alice = try await person("alicg")
        let account = try XCTUnwrap(try alice.accounts.savedAccount())
        let slotBody = try JSONSerialization.data(withJSONObject: ["size": 1_000])
        let (status, data) = try await alice.accounts.request("POST", "v1/attachments", body: slotBody, as: account)
        XCTAssertEqual(status, 200)
        struct Slot: Decodable { var uploadUrl: URL }
        let slot = try JSONDecoder().decode(Slot.self, from: data)
        func put(_ bytes: Int) async throws -> Int {
            var request = URLRequest(url: slot.uploadUrl)
            request.httpMethod = "PUT"
            request.httpBody = Data(repeating: 1, count: bytes)
            return (try await URLSession.shared.data(for: request).1 as? HTTPURLResponse)?.statusCode ?? 0
        }
        let larger = try await put(1_001), smaller = try await put(999), exact = try await put(1_000)
        XCTAssertEqual(larger, 403, "Bigger than was asked for")
        XCTAssertEqual(smaller, 403)
        XCTAssertEqual(exact, 200)
    }

    func testAPointerTravelsInASealedMessageAndTheOtherPhoneOpensTheFile() async throws {
        let alice = try await person("alich"), bob = try await person("bobbu")
        let aliceMessenger = ServerMessenger(accounts: alice.accounts, stateFile: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json"),
                                             vault: LocalVault(keyStore: KeyTestStore()), trustRoot: try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!))
        let bobMessenger = ServerMessenger(accounts: bob.accounts, stateFile: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json"),
                                           vault: LocalVault(keyStore: KeyTestStore()), trustRoot: try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!))
        try await aliceMessenger.send(Payload(kind: .request, name: "Alice", text: "Hi"), to: bob.id)
        for _ in 0..<20 { if !(try await bobMessenger.receive()).isEmpty { break }; try await Task.sleep(for: .milliseconds(100)) }

        let (input, original) = try file(120_000)
        let uploaded = try await alice.service.upload(input, as: AttachmentDescription(kind: .file, contentType: "application/pdf",
                                                      fileName: "report.pdf", width: nil, height: nil, duration: nil, preview: nil))
        var payload = Payload(kind: .text, text: "Here it is", id: UUID().uuidString)
        payload.attachments = [uploaded.pointer]
        try await aliceMessenger.send(payload, to: bob.id)
        var received: [Incoming] = []
        for _ in 0..<20 where received.isEmpty { received = try await bobMessenger.receive(); try await Task.sleep(for: .milliseconds(100)) }
        let message = try XCTUnwrap(received.first)
        XCTAssertEqual(message.payload.text, "Here it is")
        let pointer = try XCTUnwrap(Clean.attachments(message.payload.attachments)?.first)
        XCTAssertEqual(pointer, uploaded.pointer)
        let plain = try await bob.service.open(pointer)
        defer { try? FileManager.default.removeItem(at: plain) }
        XCTAssertEqual(try Data(contentsOf: plain), original)
        XCTAssertEqual(plain.lastPathComponent.hasSuffix("report.pdf"), true)
    }
}


/// Backups, end to end, through a real copy of our server and a stand-in storage service that checks signatures.
@MainActor
final class BackupIntegrationTests: XCTestCase {
    override func setUp() { TestServer.trustTheTestLog() }

    private let base = URL(string: "http://127.0.0.1:3999")!
    private let storage = URL(string: "http://127.0.0.1:3997")!

    private func phone(_ handle: String, key: RecoveryKey) async throws -> ServerBackups {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let accounts = ServerAccounts(baseURL: base, store: KeyTestStore())
        try await accounts.claim(handle: "\(handle)\(Int.random(in: 1000...9999)).bcdf1234")
        let keys = KeyTestStore()
        try keys.save(key.entropy)
        return ServerBackups(accounts: accounts, store: keys)
    }

    private func stored() async throws -> Int {
        Int(String(decoding: try await URLSession.shared.data(from: storage.appending(path: "__count")).0, as: UTF8.self)) ?? -1
    }

    private func archive(_ messages: Int) -> ArchiveData {
        let person = ArchivedPerson(name: "Mom", tone: .amber, age: .new)
        let list = (0..<messages).map { n in
            ArchivedMessage(id: UUID(), text: "Message number \(n), with some words in it to make it a bit longer", outgoing: n % 2 == 0, time: "9:00 AM",
                            status: .read, expiresIn: nil, expiresAt: nil, sentAt: nil, deleted: nil, notice: nil)
        }
        return ArchiveData(chats: [ArchivedChat(id: UUID(), accountID: "mom", person: person, preview: "", time: "", unread: 0, messages: list)],
                           pending: [:], contacts: ["mom": person])
    }

    func testABackupGoesUpAndANewPhoneWithOnlyTheWordsGetsItBack() async throws {
        let key = RecoveryKey.generate()
        let old = try await phone("backa", key: key)
        let before = try await stored()
        let data = archive(5_000)
        try await old.upload(data)
        let after = try await stored()
        XCTAssertEqual(after, before + 1)

        // A new phone: a different account that has not signed in as anything, holding only the 24 words.
        let accounts = ServerAccounts(baseURL: base, store: KeyTestStore())
        let fresh = ServerBackups(accounts: accounts, store: KeyTestStore())
        let fetched = try await fresh.fetch(words: key.words())
        XCTAssertEqual(fetched, data)
        let other = try await fresh.fetch(words: RecoveryKey.generate().words())
        XCTAssertNil(other, "Another key finds nothing")
    }

    func testANewBackupReplacesTheOldAndTheOldFileIsRemoved() async throws {
        let key = RecoveryKey.generate()
        let old = try await phone("backb", key: key)
        try await old.upload(archive(100))
        let one = try await stored()
        let newer = archive(300)
        try await old.upload(newer)
        let two = try await stored()
        XCTAssertEqual(two, one, "One file in, one file out")
        let fetched = try await old.fetch(words: key.words())
        XCTAssertEqual(fetched, newer)
    }

    func testDeletingRemovesTheBackupAndItsFile() async throws {
        let key = RecoveryKey.generate()
        let old = try await phone("backc", key: key)
        let before = try await stored()
        try await old.upload(archive(50))
        await old.delete()
        let after = try await stored()
        XCTAssertEqual(after, before)
        let none = try await old.fetch(words: key.words())
        XCTAssertNil(none)
        // Deleting again is not an error.
        await old.delete()
    }

    func testNothingReadableIsInStorage() async throws {
        let key = RecoveryKey.generate()
        let old = try await phone("backd", key: key)
        let data = archive(10)
        let sealed = try old.sealed(data)
        XCTAssertNil(sealed.range(of: Data("Message number".utf8)))
        XCTAssertNil(sealed.range(of: Data("Mom".utf8)))
        XCTAssertEqual(try old.open(sealed, words: key.words()), data)
    }
}


/// The server's age voucher, end to end: the real server code signs it and the app checks it with the public key.
@MainActor
final class AgeProofIntegrationTests: XCTestCase {
    override func setUp() { TestServer.trustTheTestLog() }

    private let base = URL(string: "http://127.0.0.1:3999")!
    /// Public half of the throwaway test key in the local test server.
    private let testAgeSigner = "BV+sCUOlZam0huvleEsGNDm+Sq3n8yw2XjX9CkvTO1RV"

    func testTheServersVoucherChecksOutAndIsOnlyForThatAccount() async throws {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let key = try PublicKey(Data(base64Encoded: testAgeSigner)!)
        let accounts = ServerAccounts(baseURL: base, store: KeyTestStore())
        try await accounts.claim(handle: "ageok\(Int.random(in: 1000...9999)).bcdf1234")
        let id = try XCTUnwrap(try accounts.savedAccount()?.accountID)
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        let messenger = ServerMessenger(accounts: accounts, stateFile: file, vault: LocalVault(keyStore: KeyTestStore()),
                                        trustRoot: try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!))
        let made = await messenger.ageProof()
        let proof = try XCTUnwrap(made)
        XCTAssertEqual(proof.age, "under_week")
        XCTAssertEqual(proof.verified(for: id, key: key), .new)
        XCTAssertNil(proof.verified(for: UUID().uuidString.lowercased(), key: key), "Not for anyone else")
        XCTAssertNil(proof.verified(for: id, key: try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!)), "Not with another key")
        // Asked again soon: the same voucher, with no new call.
        let again = await messenger.ageProof()
        XCTAssertEqual(again, proof)
    }
}
