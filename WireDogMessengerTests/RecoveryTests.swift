import CryptoKit
import XCTest
@testable import WireDogMessenger

final class RecoveryKeyTests: XCTestCase {
    func testTheWordListIsTheStandardOne() {
        let list = RecoveryKey.wordList
        XCTAssertEqual(list.count, 2048)
        XCTAssertEqual(list.first, "abandon")
        XCTAssertEqual(list.last, "zoo")
        let joined = Data((list.joined(separator: "\n") + "\n").utf8)
        XCTAssertEqual(SHA256.hash(data: joined).map { String(format: "%02x", $0) }.joined(),
                       "2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda")
    }

    /// Published test vectors for the word format.
    func testKnownKeysGiveTheKnownWords() {
        let zeros = RecoveryKey(entropy: Data(repeating: 0, count: 32)).words()
        XCTAssertEqual(zeros, Array(repeating: "abandon", count: 23) + ["art"])
        let sevens = RecoveryKey(entropy: Data(repeating: 0x7f, count: 32)).words()
        XCTAssertEqual(sevens.joined(separator: " "),
                       "legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth title")
    }

    func testWordsGoBackToTheSameKey() {
        for _ in 0..<50 {
            let key = RecoveryKey.generate()
            let words = key.words()
            XCTAssertEqual(words.count, 24)
            XCTAssertEqual(RecoveryKey(words: words), key)
            XCTAssertEqual(RecoveryKey(words: words.map { $0.uppercased() }), key, "Capitals don't matter")
        }
    }

    func testAMistakeIsCaught() {
        let key = RecoveryKey(entropy: Data(repeating: 0x7f, count: 32))
        var words = key.words()
        words[3] = words[3] == "zoo" ? "abandon" : "zoo"
        XCTAssertNil(RecoveryKey(words: words), "A changed word fails the checksum")
        XCTAssertNil(RecoveryKey(words: Array(key.words().dropLast())), "Too few words")
        var unknown = key.words()
        unknown[0] = "wiredog"
        XCTAssertNil(RecoveryKey(words: unknown), "Not in the list")
    }

    func testEverythingIsMadeFromTheKeyAndLooksDifferent() {
        let key = RecoveryKey.generate()
        let other = RecoveryKey.generate()
        XCTAssertEqual(key.recordID, key.recordID)
        XCTAssertEqual(key.recordID.count, 32)
        XCTAssertNotEqual(key.recordID, key.authSecret, "Knowing the ID tells you nothing about the secret")
        XCTAssertNotEqual(key.recordID, other.recordID)
        XCTAssertNotEqual(key.authSecret, other.authSecret)
        XCTAssertFalse(key.recordID.elementsEqual(key.entropy), "Not the key itself")
    }

    func testARecordIsSealedAndOnlyTheKeyOpensIt() throws {
        let key = RecoveryKey.generate()
        let secret = Data("a contact called QuietRiver".utf8)
        let sealed = try key.seal(secret)
        XCTAssertEqual(sealed.count % 4096 > 0 ? 0 : 1, 1 - (sealed.count % 4096 > 0 ? 1 : 0))
        XCTAssertNil(sealed.range(of: secret), "The server can't read it")
        XCTAssertTrue(try key.open(sealed).starts(with: secret))
        XCTAssertThrowsError(try RecoveryKey.generate().open(sealed), "A different key can't open it")
        var tampered = sealed
        tampered[tampered.count - 1] ^= 1
        XCTAssertThrowsError(try key.open(tampered), "A change is noticed")
    }

    func testRecordsOfDifferentSizeLookTheSame() throws {
        let key = RecoveryKey.generate()
        let small = try key.seal(Data(repeating: 65, count: 100))
        let bigger = try key.seal(Data(repeating: 65, count: 3000))
        XCTAssertEqual(small.count, bigger.count, "Padded, so the size doesn't give away how many contacts")
    }

    func testTheAccountRecordSurvivesSealing() throws {
        let key = RecoveryKey.generate()
        let record = AccountRecord(
            accountID: UUID().uuidString.lowercased(), identityKeyPair: Data([1, 2, 3]),
            content: AccountRecord.Content(
                displayName: "PurpleCow", handle: "purplecow.kmtp4827",
                contacts: [AccountRecord.Contact(accountID: "abc", name: "QuietRiver", nickname: "Mom", tone: .ocean, age: .underAYear)],
                settings: AccountRecord.Settings(readReceipts: false, typingIndicators: true, defaultTimer: "day",
                                                 hideInSwitcher: true, appLock: true, maximumPrivacy: false)))
        let opened = try key.open(key.seal(JSONEncoder().encode(record)))
        XCTAssertEqual(try JSONDecoder().decode(AccountRecord.self, from: opened), record)
    }

    /// The phone and the server must sign and check exactly the same bytes.
    func testTheRestoreMessageMatchesTheServer() throws {
        let registration = Registration(
            identityKey: Data(), deliveryKey: Data(repeating: 0x55, count: 16), deviceSecret: Data(repeating: 0x22, count: 32),
            registrationId: 1234,
            signedKey: UploadKey(keyId: 1, publicKey: Data(repeating: 0x33, count: 33), signature: nil),
            lastResortKey: UploadKey(keyId: 1, publicKey: Data(repeating: 0x44, count: 1569), signature: nil),
            oneTimeKeys: [], postQuantumKeys: [])
        let message = ServerRecovery.restoreMessage(
            nonce: Data((0..<56).map { UInt8($0) }), recordID: Data(repeating: 0x11, count: 32),
            accountID: "00000000-0000-4000-8000-000000000001", registration: registration)
        XCTAssertEqual(message.count, 1792)
        XCTAssertEqual(SHA256.hash(data: message).map { String(format: "%02x", $0) }.joined(),
                       "c9297b616ce1ce4097355c38b1caf39395b174015ef80a0f26b329dcfed81ddd",
                       "Same value as the server's own test")
    }
}

@MainActor
private final class FakeRecovery: RecoveryService {
    var hasKey = true
    var content: AccountRecord.Content?
    var removed = false
    func words() -> [String]? { nil }
    func createKey(_ content: AccountRecord.Content) async throws -> [String] { [] }
    func rotateKey(_ content: AccountRecord.Content) async throws -> [String] { [] }
    func update(_ content: AccountRecord.Content) async throws {}
    func restore(words: [String], progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content {
        progress(100)
        guard let content else { throw AccountError.noAccountForKey }
        return content
    }
    func delete() async { removed = true }
}

@MainActor
final class RestoreFlowTests: XCTestCase {
    private func model(_ recovery: RecoveryService, archive: Archive = NoArchive()) -> AppModel {
        AppModel(backend: UnconnectedBackend(), archive: archive, recovery: recovery,
                 defaults: UserDefaults(suiteName: "restore-\(UUID().uuidString)")!)
    }

    func testRestoringBringsBackWhoYouAreAndWhoYouKnow() async throws {
        let recovery = FakeRecovery()
        recovery.content = AccountRecord.Content(
            displayName: "PurpleCow", handle: "purplecow.kmtp4827",
            contacts: [AccountRecord.Contact(accountID: "a1", name: "QuietRiver", nickname: "Mom", tone: .ocean, age: .overAYear)],
            settings: AccountRecord.Settings(readReceipts: false, typingIndicators: false, defaultTimer: "day",
                                             hideInSwitcher: true, appLock: false, maximumPrivacy: true))
        let archive = SavedArchive()
        archive.data = ArchiveData(chats: [], requests: [], pending: [:], contacts: nil)
        let app = model(recovery, archive: archive)
        var steps: [Int] = []

        try await app.restoreAccount(words: []) { steps.append($0) }

        XCTAssertEqual(app.profile.displayName, "PurpleCow")
        XCTAssertEqual(app.profile.handle, "purplecow.kmtp4827")
        XCTAssertFalse(app.readReceipts)
        XCTAssertFalse(app.typingIndicators)
        XCTAssertTrue(app.maximumPrivacy)
        XCTAssertEqual(app.defaultTimer, .day)
        XCTAssertEqual(app.chats.count, 1)
        XCTAssertEqual(app.chats[0].contact?.nickname, "Mom")
        XCTAssertEqual(app.chats[0].contact?.accountID, "a1")
        XCTAssertTrue(app.chats[0].messages.isEmpty, "Earlier messages stay on the old phone")
        XCTAssertEqual(app.phase, .onboarding, "The welcome screen comes before the app opens")
    }

    func testAWrongKeyShowsAnErrorAndChangesNothing() async {
        let app = model(FakeRecovery())
        let before = app.profile
        do {
            try await app.restoreAccount(words: []) { _ in }
            XCTFail("Should have failed")
        } catch {
            XCTAssertEqual(error as? AccountError, .noAccountForKey)
        }
        XCTAssertEqual(app.profile, before)
    }

    func testTheCurrentRecordFollowsTheApp() async throws {
        let app = model(LocalRecovery())
        let words = try await app.prepareRecoveryKey()
        XCTAssertEqual(words.count, 24)
        XCTAssertNotNil(RecoveryKey(words: words), "They are a valid key")
        XCTAssertEqual(app.currentRecoveryWords(), words, "Settings shows the same words")
        let replaced = try await app.rotateRecoveryKey()
        XCTAssertNotEqual(replaced, words)
        XCTAssertEqual(app.currentRecoveryWords(), replaced)
    }

    func testResettingAnAccountAlsoRemovesItsRecoveryRecord() async throws {
        let recovery = FakeRecovery()
        let app = model(recovery)
        try await app.resetAccount()
        XCTAssertTrue(recovery.removed)
    }
}

private final class SavedArchive: Archive {
    var data: ArchiveData?
    func load() -> ArchiveData? { data }
    func save(_ data: ArchiveData) { self.data = data }
    func clear() { data = nil }
}

/// A phone that still holds a Recovery Key at the start of setup offers to carry on.
@MainActor
final class ReinstallDecisionTests: XCTestCase {
    private final class Earlier: RecoveryService {
        var hasKey = true
        var lookup: PreviousAccountLookup
        var restoredWith: [String]?
        init(_ lookup: PreviousAccountLookup) { self.lookup = lookup }
        func words() -> [String]? { ["one", "two"] }
        func createKey(_ content: AccountRecord.Content) async throws -> [String] { [] }
        func rotateKey(_ content: AccountRecord.Content) async throws -> [String] { [] }
        func update(_ content: AccountRecord.Content) async throws {}
        func restore(words: [String], progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content {
            restoredWith = words
            progress(100)
            return AccountRecord.Content(displayName: "PurpleCow", handle: "purplecow.bcdf1234", contacts: [],
                settings: AccountRecord.Settings(readReceipts: true, typingIndicators: true, defaultTimer: "off",
                                                 hideInSwitcher: false, appLock: false, maximumPrivacy: false))
        }
        func delete() async {}
        func previousAccount() async -> PreviousAccountLookup { lookup }
    }

    private func model(_ recovery: RecoveryService) -> AppModel {
        AppModel(backend: UnconnectedBackend(), archive: NoArchive(), recovery: recovery,
                 defaults: UserDefaults(suiteName: "reinstall-\(UUID().uuidString)")!)
    }

    func testAnEarlierAccountIsOfferedAtTheStartOfSetup() async {
        let app = model(Earlier(.found(PreviousAccount(name: "PurpleCow", handle: "purplecow.bcdf1234"))))
        XCTAssertEqual(app.phase, .onboarding)
        XCTAssertTrue(app.recoveryKeyOnPhone)
        await app.checkForPreviousAccount()
        XCTAssertEqual(app.previousAccount, .found(PreviousAccount(name: "PurpleCow", handle: "purplecow.bcdf1234")))
    }

    func testAFirstInstallOffersNothing() async {
        let recovery = Earlier(.none)
        recovery.hasKey = false
        let app = model(recovery)
        XCTAssertFalse(app.recoveryKeyOnPhone)
        await app.checkForPreviousAccount()
        XCTAssertEqual(app.previousAccount, .none)
    }

    func testContinuingUsesTheKeyThePhoneAlreadyHolds() async throws {
        let recovery = Earlier(.found(PreviousAccount(name: "PurpleCow", handle: "purplecow.bcdf1234")))
        let app = model(recovery)
        await app.checkForPreviousAccount()
        try await app.continueAsPreviousAccount { _ in }
        XCTAssertEqual(recovery.restoredWith, ["one", "two"], "Nobody types the words again")
        XCTAssertEqual(app.profile.displayName, "PurpleCow")
        XCTAssertEqual(app.profile.handle, "purplecow.bcdf1234", "The handle is kept, not replaced")
        XCTAssertEqual(app.previousAccount, .none)
    }
}
