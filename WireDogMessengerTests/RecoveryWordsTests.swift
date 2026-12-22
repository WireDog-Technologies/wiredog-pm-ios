import LibSignalClient
import XCTest
@testable import WireDogMessenger

/// Making new Recovery Key words with several devices: the words on a screen always work, the old ones stop only once the
/// new ones have been shown, a removed device never learns them, and nothing is erased that may be the only copy.
/// Needs a local test server (not included in this repository).
@MainActor
final class RecoveryWordsTests: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:3999")!

    private final class Store: Archive {
        var data: ArchiveData?
        func load() -> ArchiveData? { data }
        func save(_ data: ArchiveData) { self.data = data }
        func clear() { data = nil }
    }

    /// One device: what survives closing the app is in the stores.
    private final class Device {
        let accountStore = MemoryKeyStore(), keyStore = MemoryKeyStore(), changeStore = MemoryKeyStore()
        let stateFile = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        let vault = LocalVault(keyStore: MemoryKeyStore())
        var accounts: ServerAccounts!, messenger: ServerMessenger!, model: AppModel!
        var recovery: ServerRecovery { ServerRecovery(accounts: accounts, store: keyStore, changes: changeStore) }
        var id: String { (try? accounts.savedAccount()?.accountID ?? "") ?? "" }
        var number: Int { (try? accounts.savedAccount()?.device) ?? 0 }
    }

    override func setUp() { TestServer.trustTheTestLog() }
    override func tearDown() { TransparencyTrust.override = nil }

    private func device() async throws -> Device {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let device = Device()
        device.accounts = ServerAccounts(baseURL: base, store: device.accountStore)
        let root = try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!)
        device.messenger = ServerMessenger(accounts: device.accounts, stateFile: device.stateFile, vault: device.vault, trustRoot: root)
        device.messenger.conversationDelay = 0...0
        device.messenger.preferenceDelay = 0...0
        device.model = AppModel(backend: UnconnectedBackend(), accounts: device.accounts, messenger: device.messenger, archive: Store(),
                                recovery: device.recovery, backups: ServerBackups(accounts: device.accounts, store: device.keyStore),
                                defaults: UserDefaults(suiteName: "words-\(UUID().uuidString)")!)
        device.model.deviceRegistry = ServerDeviceRegistry(accounts: device.accounts, messenger: device.messenger, recoveryStore: device.keyStore)
        return device
    }

    private func mainDevice(_ name: String) async throws -> Device {
        let main = try await device()
        try await main.accounts.claim(handle: "\(name)\(Int.random(in: 1000...9999)).bcdf1234")
        main.model.profile.displayName = name
        main.model.finishOnboarding()
        _ = try await main.model.prepareRecoveryKey()
        await main.model.finishNewRecoveryKey()
        return main
    }

    private func link(to main: Device, on existing: Device? = nil) async throws -> Device {
        let linked: Device
        if let existing { linked = existing } else { linked = try await device() }
        let bundle = try await main.model.makeLinkBundle()
        try await linked.model.adoptLinkBundle(try JSONDecoder().decode(TransferBundle.self, from: JSONEncoder().encode(bundle)),
                                               deviceName: "Test iPad", kind: .ipad)
        await settle([main, linked])
        return linked
    }

    private func settle(_ devices: [Device], rounds: Int = 15) async {
        for _ in 0..<rounds {
            try? await Task.sleep(for: .milliseconds(100))
            for device in devices { await device.model.checkInbox() }
        }
    }

    private func words(_ device: Device) throws -> [String] { try XCTUnwrap(device.recovery.words()) }

    /// Tries the words on a clean device, without moving the account: the record is there and the server accepts the proof.
    private func stillWork(_ words: [String], for device: Device) async throws -> Bool {
        let key = try XCTUnwrap(RecoveryKey(words: words))
        let account = try XCTUnwrap(try device.accounts.savedAccount())
        do { _ = try await device.accounts.send("POST", "v1/recovery/fetch", body: JSONEncoder().encode(["recordId": key.recordID]), as: nil) }
        catch AccountError.notFound { return false }
        struct Answer: Decodable { var words: String }
        let data = try await device.accounts.send("POST", "v1/recovery/words/check", body: JSONEncoder().encode(["restore": key.restoreProof]), as: account)
        return try JSONDecoder().decode(Answer.self, from: data).words != "replaced"
    }

    private func restored(_ words: [String], on existing: Device? = nil) async throws -> Device {
        let new: Device
        if let existing { new = existing } else { new = try await device() }
        try await new.model.restoreAccount(words: words) { _ in }
        return new
    }

    // MARK: New words reach the other devices

    func testNewWordsMadeOnTheMainDeviceReachALinkedOneThatWasClosed() async throws {
        let main = try await mainDevice("wmaa")
        let tablet = try await link(to: main)
        let first = try words(main)
        _ = try await main.model.rotateRecoveryKey()
        await main.model.finishNewRecoveryKey()
        let second = try words(main)
        XCTAssertNotEqual(first, second)
        // The tablet was closed: it gets them when it next opens.
        await settle([tablet])
        XCTAssertEqual(try words(tablet), second)
        let oldWork = try await stillWork(first, for: main)
        XCTAssertFalse(oldWork)
        let checked = await tablet.model.checkRecoveryWords()
        XCTAssertEqual(checked, .good)
    }

    func testNewWordsMadeOnALinkedDeviceReachTheMainOne() async throws {
        let main = try await mainDevice("wmbb")
        let tablet = try await link(to: main)
        let first = try words(main)
        _ = try await tablet.model.rotateRecoveryKey()
        await tablet.model.finishNewRecoveryKey()
        await settle([main, tablet])
        XCTAssertEqual(try words(main), try words(tablet))
        XCTAssertNotEqual(try words(main), first)
        XCTAssertEqual(main.recovery.previousKeyWords, first, "Kept until a backup is stored under the new words")
    }

    func testARemovedDeviceNeverGetsTheNewWords() async throws {
        let main = try await mainDevice("wmcc")
        let tablet = try await link(to: main)
        let first = try words(main)
        await main.model.loadDevices()
        try await main.model.removeDevice(try XCTUnwrap(main.model.devices.first { !$0.thisDevice }))
        _ = try await main.model.rotateRecoveryKey()
        await main.model.finishNewRecoveryKey()
        await settle([tablet])
        XCTAssertNotEqual(tablet.recovery.words(), try words(main))
        XCTAssertEqual(try main.messenger.otherDevices().count, 0)
        let oldWork = try await stillWork(first, for: main)
        XCTAssertFalse(oldWork, "The words the removed device holds no longer work")
    }

    // MARK: The app closed at every step

    func testClosedBeforeTheNewWordsWereShownTheOldOnesStillWork() async throws {
        let main = try await mainDevice("wmdd")
        let first = try words(main)
        _ = try await main.recovery.rotateKey(AccountRecord.Content(displayName: "A", handle: "a.bcdf1234", contacts: [],
            settings: AccountRecord.Settings(readReceipts: true, typingIndicators: true, defaultTimer: "off",
                                             hideInSwitcher: false, appLock: false, maximumPrivacy: false)))
        // Closed here: the record is saved, the words were never committed.
        let pending = try words(main)
        let oldWork = try await stillWork(first, for: main), newWork = try await stillWork(pending, for: main)
        XCTAssertTrue(oldWork)
        XCTAssertTrue(newWork, "Whatever is on a screen works")
        XCTAssertFalse(main.recovery.pendingKeyWasShown, "Not committed behind the person's back")
        _ = try await restored(first)
    }

    func testALostReplyToTheCommitIsRepeatedSafely() async throws {
        let main = try await mainDevice("wmee")
        let first = try words(main)
        _ = try await main.model.rotateRecoveryKey()
        let second = try words(main)
        // The commit reached the server and the answer was lost.
        let account = try XCTUnwrap(try main.accounts.savedAccount())
        let key = try XCTUnwrap(RecoveryKey(words: second))
        _ = try await main.accounts.send("POST", "v1/recovery/words/commit", body: JSONEncoder().encode(["restore": key.restoreProof]), as: account)
        XCTAssertEqual(try words(main), second, "Still shown, and the device still holds both")
        let finished = await main.recovery.finishNewKey()
        XCTAssertEqual(finished, .good)
        XCTAssertEqual(try words(main), second)
        let oldWork = try await stillWork(first, for: main)
        XCTAssertFalse(oldWork)
        _ = try await restored(second)
    }

    func testWordsReplacedElsewhereAreNotShownAndNothingIsSavedUnderThem() async throws {
        let main = try await mainDevice("wmff")
        let tablet = try await link(to: main)
        _ = try await main.model.rotateRecoveryKey()
        await main.model.finishNewRecoveryKey()
        // The tablet never received them.
        let held = try words(tablet)
        let state = await tablet.recovery.checkWords()
        XCTAssertEqual(state, .replaced)
        do { _ = try await restored(held); XCTFail("Replaced words restored") } catch AccountError.noAccountForKey {}
        XCTAssertNotNil(tablet.recovery.words(), "Nothing is erased for it")
    }

    // MARK: Devices

    func testTheWordsWorkAfterTheMainDeviceWasRemovedAndKeptDevicesCarryOn() async throws {
        let main = try await mainDevice("wmgg")
        let tablet = try await link(to: main)
        let saved = try words(main)
        await tablet.model.loadDevices()
        try await tablet.model.removeDevice(try XCTUnwrap(tablet.model.devices.first { $0.number == 1 }))
        let new = try await restored(saved)
        XCTAssertEqual(new.number, 1)
        XCTAssertEqual(new.id, tablet.id)
        await settle([new, tablet])
        // The restore made a new delivery key: the kept device takes it, and stops sending the old one to contacts.
        let fresh = try XCTUnwrap(try new.accounts.savedAccount()).registration.deliveryKey
        XCTAssertNotEqual(fresh, try XCTUnwrap(try main.accounts.savedAccount()).registration.deliveryKey)
        XCTAssertEqual(try tablet.accounts.savedAccount()?.registration.deliveryKey, fresh)

        let friend = try await mainDevice("wmhh")
        try await tablet.messenger.send(Payload(kind: .request, name: "T", text: "Hi"), to: friend.id)
        var got: [Incoming] = []
        for _ in 0..<30 where got.isEmpty { try await Task.sleep(for: .milliseconds(100)); got = try await friend.messenger.receive() }
        XCTAssertEqual(got.first?.payload.deliveryKey, fresh, "What a contact is told is the account's current key")
    }

    func testALinkedDeviceThatContinuesHereLeavesNoSecondEntry() async throws {
        let main = try await mainDevice("wmii")
        let tablet = try await link(to: main)
        _ = try await restored(try words(tablet), on: tablet)
        XCTAssertEqual(tablet.number, 1)
        let left = await tablet.model.devicesStillSignedIn()
        XCTAssertTrue(left.isEmpty, "Its old linked entry went with the restore")
    }

    func testLinkingAgainAfterAReinstallRemovesTheOldEntry() async throws {
        let main = try await mainDevice("wmjj")
        let tablet = try await link(to: main)
        let before = tablet.number
        _ = try await link(to: main, on: tablet)
        XCTAssertNotEqual(tablet.number, before)
        await main.model.loadDevices()
        XCTAssertEqual(main.model.devices.count, 2)
    }

    func testStartingOverOnALinkedDeviceLeavesTheAccountAlone() async throws {
        let main = try await mainDevice("wmkk")
        let tablet = try await link(to: main)
        let saved = try words(main)
        tablet.model.startOverOnThisDevice()
        XCTAssertNil(tablet.recovery.words())
        XCTAssertNil(try tablet.accounts.savedAccount())
        let work = try await stillWork(saved, for: main)
        XCTAssertTrue(work)
        try await main.accounts.checkSignIn()
    }

    func testAReinstalledDeviceWithReplacedWordsIsNotTakenForAFirstInstall() async throws {
        let main = try await mainDevice("wmll")
        let tablet = try await link(to: main)
        _ = try await main.model.rotateRecoveryKey()
        await main.model.finishNewRecoveryKey()
        let found = await tablet.recovery.previousAccount()
        guard case .unusable = found else { return XCTFail("Welcome back, not a new start that would erase the words: \(found)") }
    }

    // MARK: The backup, a failed deletion and a replaced device

    private func chat(_ main: Device) {
        main.model.chats = [Chat(kind: .direct(Contact(accountID: "11111111-1111-4111-8111-111111111111", name: "QuietRiver", tone: .ocean)),
                                 title: "QuietRiver", tone: .ocean, messages: [Message(body: .text("keep me"), outgoing: true, time: "9:00", status: .sent)])]
    }

    private func backedUp(_ words: [String], by device: Device) async throws -> Bool {
        try await ServerBackups(accounts: device.accounts, store: device.keyStore).fetch(words: words) != nil
    }

    func testTheBackupMovesToNewWordsMadeOnALinkedDevice() async throws {
        let main = try await mainDevice("wmba")
        let tablet = try await link(to: main)
        chat(main)
        let first = try words(main)
        main.model.backupsOn = true
        for _ in 0..<50 where main.model.backupState != .idle || main.model.lastBackup == "Never" { try await Task.sleep(for: .milliseconds(100)) }
        let there = try await backedUp(first, by: main)
        XCTAssertTrue(there)

        _ = try await tablet.model.rotateRecoveryKey()
        await tablet.model.finishNewRecoveryKey()
        let second = try words(tablet)
        let kept = try await backedUp(first, by: main)
        XCTAssertTrue(kept, "The only copy stays until there is one under the new words")
        await settle([main, tablet], rounds: 30)
        let moved = try await backedUp(second, by: main), gone = try await backedUp(first, by: main)
        XCTAssertTrue(moved)
        XCTAssertFalse(gone)
        let new = try await restored(second)
        XCTAssertEqual(new.model.chats.first?.messages.first?.body, .text("keep me"))
    }

    /// New words made on a linked device, and the main device is lost before it ever opens again.
    func testNewWordsStillFindTheBackupIfTheMainDeviceIsLost() async throws {
        let main = try await mainDevice("wmbc")
        let tablet = try await link(to: main)
        chat(main)
        main.model.backupsOn = true
        for _ in 0..<50 where main.model.backupState != .idle || main.model.lastBackup == "Never" { try await Task.sleep(for: .milliseconds(100)) }
        _ = try await tablet.model.rotateRecoveryKey()
        await tablet.model.finishNewRecoveryKey()
        let new = try await restored(try words(tablet))
        XCTAssertEqual(new.model.chats.first?.messages.first?.body, .text("keep me"))
    }

    private struct FailingDelete: AccountService {
        let real: ServerAccounts
        func claim(handle: String) async throws { try await real.claim(handle: handle) }
        func deleteAccount() async throws { throw AccountError.unreachable }
        func checkSignIn() async throws { try await real.checkSignIn() }
        var accountID: String? { real.accountID }
    }

    func testAFailedAccountDeletionLeavesTheWordsWorking() async throws {
        let main = try await mainDevice("wmfd")
        let saved = try words(main)
        let model = AppModel(backend: UnconnectedBackend(), accounts: FailingDelete(real: main.accounts), messenger: main.messenger,
                             archive: Store(), recovery: main.recovery, defaults: UserDefaults(suiteName: "fail-\(UUID().uuidString)")!)
        model.finishOnboarding()
        do { try await model.resetAccount(); XCTFail("It should have failed") } catch {}
        XCTAssertEqual(main.recovery.words(), saved)
        let work = try await stillWork(saved, for: main)
        XCTAssertTrue(work)
        _ = try await restored(saved)
    }

    func testAReplacedMainDeviceKeepsItsSavedWords() async throws {
        let main = try await mainDevice("wmrp")
        let saved = try words(main)
        _ = try await restored(saved)
        await main.model.checkInbox()
        XCTAssertEqual(main.model.phase, .signedOut)
        XCTAssertEqual(main.recovery.words(), saved, "They may be the only copy")
        XCTAssertTrue(main.model.chats.isEmpty)
    }

    // MARK: Saved words the server says are no good

    private enum Answer { case replaced, noRecord, noAnswer }

    /// New words are made on the tablet; the main device is reinstalled before it received them.
    private func reinstalled(_ answer: Answer, _ tag: String) async throws -> (main: Device, tablet: Device, newWords: [String]) {
        let main = try await mainDevice(tag)
        let tablet = try await link(to: main)
        let old = try words(main)
        if answer == .replaced {
            // The old record is still there: only the words were replaced.
            let account = try XCTUnwrap(try tablet.accounts.savedAccount())
            _ = try await tablet.recovery.rotateKey(content)
            let key = try XCTUnwrap(RecoveryKey(words: try words(tablet)))
            _ = try await tablet.accounts.send("POST", "v1/recovery/words/commit", body: JSONEncoder().encode(["restore": key.restoreProof]), as: account)
        } else {
            _ = try await tablet.model.rotateRecoveryKey()
            await tablet.model.finishNewRecoveryKey()
        }
        XCTAssertEqual(try words(main), old)
        return (main, tablet, try words(tablet))
    }

    private var content: AccountRecord.Content {
        AccountRecord.Content(displayName: "A", handle: "a.bcdf1234", contacts: [],
            settings: AccountRecord.Settings(readReceipts: true, typingIndicators: true, defaultTimer: "off",
                                             hideInSwitcher: false, appLock: false, maximumPrivacy: false))
    }

    private func startOverAndRestore(_ main: Device, _ newWords: [String]) async throws {
        main.model.phase = .onboarding
        await main.model.checkForPreviousAccount()
        guard case .unusable = main.model.previousAccount else { return XCTFail("\(main.model.previousAccount)") }
        XCTAssertFalse(main.model.startOverDeletesAccount)
        main.model.startOverOnThisDevice()
        XCTAssertNil(main.recovery.words())
        let back = try await restored(newWords, on: main)
        XCTAssertEqual(back.number, 1)
        try await back.accounts.checkSignIn()
    }

    func testReplacedWordsOnlyClearTheDeviceAndTheNewOnesRestore() async throws {
        let (main, _, newWords) = try await reinstalled(.replaced, "wmua")
        try await startOverAndRestore(main, newWords)
    }

    func testWordsWithNoRecordOnlyClearTheDeviceAndTheNewOnesRestore() async throws {
        let (main, _, newWords) = try await reinstalled(.noRecord, "wmub")
        try await startOverAndRestore(main, newWords)
    }

    func testAContinueThatFailsForThatReasonLeadsToTheSamePlace() async throws {
        let (main, _, _) = try await reinstalled(.noRecord, "wmud")
        main.model.phase = .onboarding
        do { try await main.model.continueAsPreviousAccount { _ in }; XCTFail("The old words restored") } catch {}
        await main.model.checkForPreviousAccount()
        XCTAssertFalse(main.model.startOverDeletesAccount)
        // Losing the connection afterwards does not bring the delete question back.
        let offline = ServerAccounts(baseURL: URL(string: "http://127.0.0.1:9")!, store: main.accountStore)
        let model = AppModel(backend: UnconnectedBackend(), accounts: offline, messenger: main.messenger, archive: Store(),
                             recovery: ServerRecovery(accounts: offline, store: main.keyStore, changes: main.changeStore),
                             defaults: UserDefaults(suiteName: "off-\(UUID().uuidString)")!)
        model.phase = .onboarding
        model.previousAccount = main.model.previousAccount
        await model.checkForPreviousAccount()
        XCTAssertFalse(model.startOverDeletesAccount)
    }

    func testNoAnswerChangesNothing() async throws {
        let main = try await mainDevice("wmuc")
        let offline = ServerAccounts(baseURL: URL(string: "http://127.0.0.1:9")!, store: main.accountStore)
        let found = await ServerRecovery(accounts: offline, store: main.keyStore, changes: main.changeStore).previousAccount()
        XCTAssertEqual(found, .unknown)
        let model = AppModel(backend: UnconnectedBackend(), accounts: offline, messenger: main.messenger, archive: Store(),
                             recovery: ServerRecovery(accounts: offline, store: main.keyStore, changes: main.changeStore),
                             defaults: UserDefaults(suiteName: "off-\(UUID().uuidString)")!)
        model.phase = .onboarding
        await model.checkForPreviousAccount()
        XCTAssertTrue(model.startOverDeletesAccount, "As before: deleting needs the server, so nothing happens offline")
        do { try await model.resetAccount(); XCTFail("Deleted with no connection") } catch {}
        XCTAssertNotNil(main.recovery.words())
        XCTAssertNotNil(try main.accounts.savedAccount())
    }

    // MARK: Nothing left behind

    private func recordExists(_ words: [String], on device: Device) async throws -> Bool {
        let key = try XCTUnwrap(RecoveryKey(words: words))
        do { _ = try await device.accounts.send("POST", "v1/recovery/fetch", body: JSONEncoder().encode(["recordId": key.recordID]), as: nil); return true }
        catch AccountError.notFound { return false }
    }

    func testARecordThatCouldNotBeRemovedIsTriedAgain() async throws {
        let main = try await mainDevice("wmra")
        let first = try words(main)
        // As if removing it had failed after the commit: it is noted, and still on the server.
        _ = try await main.model.rotateRecoveryKey()
        let second = try words(main)
        let account = try XCTUnwrap(try main.accounts.savedAccount())
        let key = try XCTUnwrap(RecoveryKey(words: second))
        _ = try await main.accounts.send("POST", "v1/recovery/words/commit", body: JSONEncoder().encode(["restore": key.restoreProof]), as: account)
        let offline = ServerAccounts(baseURL: URL(string: "http://127.0.0.1:9")!, store: main.accountStore)
        var noted = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(try main.changeStore.load())) as? [String: Any])
        noted["unremoved"] = [try XCTUnwrap(RecoveryKey(words: first)).entropy.base64EncodedString()]
        noted["pending"] = nil
        noted["recordSaved"] = false
        try main.changeStore.save(JSONSerialization.data(withJSONObject: noted))
        await ServerRecovery(accounts: offline, store: main.keyStore, changes: main.changeStore).removeReplacedRecords()
        XCTAssertTrue(main.recovery.hasRecordsToRemove, "No answer: kept")
        let still = try await recordExists(first, on: main)
        XCTAssertTrue(still)
        await main.recovery.removeReplacedRecords()
        XCTAssertFalse(main.recovery.hasRecordsToRemove)
        let after = try await recordExists(first, on: main)
        XCTAssertFalse(after)
    }

    func testDeletingTheAccountRemovesEveryRecordItHolds() async throws {
        let main = try await mainDevice("wmrb")
        let first = try words(main)
        _ = try await main.model.rotateRecoveryKey()   // saved, not committed
        let second = try words(main)
        try await main.model.resetAccount()
        let verify = try await mainDevice("wmrc")
        let firstLeft = try await recordExists(first, on: verify), secondLeft = try await recordExists(second, on: verify)
        XCTAssertFalse(firstLeft)
        XCTAssertFalse(secondLeft)
    }

    private func leftUnderEarlierWords(_ tag: String) async throws -> (Device, [String]) {
        let main = try await mainDevice(tag)
        chat(main)
        let first = try words(main)
        main.model.backupsOn = true
        for _ in 0..<50 where main.model.backupState != .idle || main.model.lastBackup == "Never" { try await Task.sleep(for: .milliseconds(100)) }
        // New words, committed, with no new backup yet: as when the upload fails.
        _ = try await main.recovery.rotateKey(content)
        let finished = await main.recovery.finishNewKey()
        XCTAssertEqual(finished, .good)
        let there = try await backedUp(first, by: main)
        XCTAssertTrue(there)
        return (main, first)
    }

    func testTurningBackupsOffRemovesTheCopyUnderTheWordsBefore() async throws {
        let (main, first) = try await leftUnderEarlierWords("wmrd")
        main.model.backupsOn = false
        var left = true
        for _ in 0..<50 where left { try await Task.sleep(for: .milliseconds(100)); left = try await backedUp(first, by: main) }
        XCTAssertFalse(left)
    }

    func testDeletingTheAccountRemovesTheCopyUnderTheWordsBefore() async throws {
        let (main, first) = try await leftUnderEarlierWords("wmre")
        try await main.model.resetAccount()
        let verify = try await mainDevice("wmrf")
        let left = try await backedUp(first, by: verify)
        XCTAssertFalse(left)
    }
}
