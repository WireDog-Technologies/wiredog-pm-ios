import CryptoKit
import XCTest
@testable import WireDogMessenger

private final class BackupMemoryArchive: Archive {
    var data: ArchiveData?
    func load() -> ArchiveData? { data }
    func save(_ data: ArchiveData) { self.data = data }
    func clear() { data = nil }
}

/// A recovery service for restore tests: holds a key, and "restores" to a fixed account record.
private final class TestRecovery: RecoveryService {
    var key: RecoveryKey?
    var content: AccountRecord.Content?
    init(key: RecoveryKey? = nil, content: AccountRecord.Content? = nil) { self.key = key; self.content = content }
    var hasKey: Bool { key != nil }
    func words() -> [String]? { key?.words() }
    func createKey(_ content: AccountRecord.Content) async throws -> [String] { key = key ?? .generate(); return key!.words() }
    var pending = false
    var previous: RecoveryKey?
    var hasPendingKey: Bool { pending }
    var previousKeyWords: [String]? { previous?.words() }
    func forgetPreviousKey() { previous = nil }
    func rotateKey(_ content: AccountRecord.Content) async throws -> [String] { previous = key; key = .generate(); pending = true; return key!.words() }
    func finishNewKey() async -> WordsState { pending = false; return .good }
    func update(_ content: AccountRecord.Content) async throws {}
    func restore(words: [String], progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content {
        guard let content, let made = RecoveryKey(words: words) else { throw AccountError.invalidKey }
        key = made
        return content
    }
    func delete() async { key = nil }
}

final class BackupFormatTests: XCTestCase {
    private func archive(messages: [ArchivedMessage]) -> ArchiveData {
        let person = ArchivedPerson(name: "Mom", tone: .amber, age: .new)
        let chat = ArchivedChat(id: UUID(), accountID: "mom", person: person, preview: "hi", time: "9:00 AM", unread: 0, messages: messages)
        return ArchiveData(chats: [chat], pending: [:], contacts: ["mom": person])
    }

    private func message(_ text: String, expires: Double? = nil) -> ArchivedMessage {
        ArchivedMessage(id: UUID(), text: text, outgoing: true, time: "9:00 AM", status: .read, expiresIn: expires, expiresAt: nil, sentAt: nil, deleted: nil, notice: nil)
    }

    func testBackupSecretsAreNotTheRecordSecrets() {
        let key = RecoveryKey.generate()
        XCTAssertEqual(key.backupID.count, 32)
        XCTAssertEqual(key.backupAuth.count, 32)
        XCTAssertEqual(Set([key.backupID, key.backupAuth, key.recordID, key.authSecret]).count, 4, "All four are different")
        XCTAssertEqual(RecoveryKey(entropy: key.entropy).backupID, key.backupID, "Always the same from the same key")
        XCTAssertNotEqual(RecoveryKey.generate().backupID, key.backupID)
    }

    func testABackupComesBackExactlyAndOnlyWithTheRightKey() throws {
        let key = RecoveryKey.generate()
        let data = Data((0..<20_000).map { UInt8($0 % 251) })
        let sealed = try key.sealBackup(data)
        XCTAssertEqual(try key.openBackup(sealed), data)
        XCTAssertThrowsError(try RecoveryKey.generate().openBackup(sealed))
        // A backup is not a record, and a record is not a backup.
        XCTAssertThrowsError(try key.open(sealed))
        XCTAssertThrowsError(try key.openBackup(try key.seal(data)))
    }

    func testAnyChangeToABackupIsCaught() throws {
        let key = RecoveryKey.generate()
        let sealed = try key.sealBackup(Data(repeating: 7, count: 5_000))
        for position in [0, 11, 12, sealed.count / 2, sealed.count - 17, sealed.count - 1] {
            var bad = sealed
            bad[position] ^= 1
            XCTAssertThrowsError(try key.openBackup(bad), "byte \(position)")
        }
        XCTAssertThrowsError(try key.openBackup(sealed.dropLast()))
        XCTAssertThrowsError(try key.openBackup(Data()))
        XCTAssertThrowsError(try key.openBackup(Data(repeating: 0, count: 64)))
    }

    func testBackupsOfSimilarSizeLookTheSameAndTextShrinks() throws {
        let key = RecoveryKey.generate()
        let one = try key.sealBackup(Data(String(repeating: "hello there ", count: 400).utf8))
        let two = try key.sealBackup(Data(String(repeating: "hello there ", count: 420).utf8))
        XCTAssertEqual(one.count, two.count, "Padded to a standard size")
        XCTAssertLessThan(one.count, 4_800, "Text is compressed first")
        XCTAssertGreaterThanOrEqual(try key.sealBackup(Data()).count, 541, "Even an empty backup is not tiny")
    }

    func testALargeBackupIsHandled() throws {
        let key = RecoveryKey.generate()
        let data = Data((0..<5_000_000).map { _ in UInt8.random(in: 0...255) })
        XCTAssertEqual(try key.openBackup(try key.sealBackup(data)), data)
    }

    func testMessagesThatDisappearWithinADayAreLeftOut() {
        let kept = [message("no timer"), message("a week", expires: 7 * 86_400), message("a day and a second", expires: 86_401)]
        let dropped = [message("an hour", expires: 3_600), message("exactly a day", expires: 86_400), message("30 seconds", expires: 30)]
        var data = archive(messages: kept + dropped)
        let group = ArchivedGroupChat(id: UUID(), record: GroupRecord(state: GroupState(id: "g1", version: 1, title: "Club", members: [], timer: nil)), preview: "", time: "", unread: 0, messages: [message("fast", expires: 60), message("slow")])
        data.groupChats = [group]
        let backup = data.forBackup()
        XCTAssertEqual(backup.chats[0].messages.map(\.text), ["no timer", "a week", "a day and a second"])
        XCTAssertEqual(backup.groupChats?[0].messages.map(\.text), ["slow"])
        XCTAssertEqual(backup.contacts, data.contacts)
        XCTAssertEqual(data.chats[0].messages.count, 6, "The phone's own copy is untouched")
    }

    func testLocalBackupsRoundTripAndDelete() async throws {
        let key = RecoveryKey.generate()
        let vault = BackupVault()
        let service = LocalBackups(vault: vault, key: { key })
        let data = archive(messages: [message("hello")])
        try await service.upload(data)
        XCTAssertEqual(vault.count, 1)
        let fetched = try await service.fetch(words: key.words())
        XCTAssertEqual(fetched, data)
        let other = try await service.fetch(words: RecoveryKey.generate().words())
        XCTAssertNil(other, "Another key finds nothing")
        XCTAssertEqual(try service.open(try service.sealed(data), words: key.words()), data)
        XCTAssertThrowsError(try service.open(try service.sealed(data), words: RecoveryKey.generate().words()))
        await service.delete()
        XCTAssertEqual(vault.count, 0)
        let none = LocalBackups(vault: vault, key: { nil })
        do { try await none.upload(data); XCTFail("No key") } catch { XCTAssertEqual(error as? BackupError, .noKey) }
    }
}

@MainActor
final class BackupFlowTests: XCTestCase {
    private var clock = Date()
    private let vault = BackupVault()

    override func setUp() async throws { clock = Date(); vault.failUploads = false }

    private struct Phone {
        let model: AppModel
        let archive: BackupMemoryArchive
        let recovery: TestRecovery
    }

    private func person(_ id: String, _ name: String) -> ArchivedPerson { ArchivedPerson(name: name, tone: .amber, age: .new) }

    private func msg(_ text: String, expires: Double? = nil) -> ArchivedMessage {
        ArchivedMessage(id: UUID(), text: text, outgoing: true, time: "9:00 AM", status: .read, expiresIn: expires, expiresAt: nil, sentAt: nil, deleted: nil, notice: nil)
    }

    private func phone(key: RecoveryKey?, seed: ArchiveData? = nil, record: AccountRecord.Content? = nil, vault: BackupVault? = nil) -> Phone {
        let archive = BackupMemoryArchive()
        archive.data = seed
        let recovery = TestRecovery(key: key, content: record)
        let backups = LocalBackups(vault: vault ?? self.vault, key: { recovery.key })
        let model = AppModel(backend: UnconnectedBackend(), archive: archive, recovery: recovery, backups: backups,
                             defaults: UserDefaults(suiteName: "backup-\(UUID().uuidString)")!, now: { self.clock })
        model.profile.displayName = "Me"
        model.finishOnboarding()
        model.load()
        return Phone(model: model, archive: archive, recovery: recovery)
    }

    private func seed() -> ArchiveData {
        let mom = person("mom", "Mom"), sam = person("sam", "Sam")
        let chats = [
            ArchivedChat(id: UUID(), accountID: "mom", person: mom, preview: "see you", time: "9:00 AM", unread: 2,
                         messages: [msg("hello"), msg("see you"), msg("secret", expires: 600)]),
            ArchivedChat(id: UUID(), accountID: "sam", person: sam, preview: "ok", time: "8:00 AM", unread: 0, messages: [msg("ok")]),
        ]
        return ArchiveData(chats: chats, pending: [:], contacts: ["mom": mom, "sam": sam])
    }

    private func record(contacts: [String] = ["mom", "sam", "newfriend"]) -> AccountRecord.Content {
        AccountRecord.Content(
            displayName: "Me", handle: "me.bcdf1234",
            contacts: contacts.map { AccountRecord.Contact(accountID: $0, name: $0.capitalized, nickname: nil, tone: .amber, age: .new) },
            settings: AccountRecord.Settings(readReceipts: false, typingIndicators: true, defaultTimer: "off", hideInSwitcher: true, appLock: true, maximumPrivacy: false),
            blocked: [AccountRecord.Blocked(accountID: "troll", name: "Troll", tone: .slate)])
    }

    /// A fixed wait, only for showing that nothing happens.
    private func settle() async throws { try await Task.sleep(for: .milliseconds(150)) }

    /// Waits for what the test needs, however busy the Mac is, up to ten seconds.
    private func wait(until done: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let end = Date().addingTimeInterval(10)
        while !done() {
            guard Date() < end else { return XCTFail("Still waiting after ten seconds", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testTurningBackupsOnSendsOneAndShowsWhen() async throws {
        let key = RecoveryKey.generate()
        let a = phone(key: key, seed: seed())
        XCTAssertEqual(a.model.lastBackup, "Never")
        a.model.backupsOn = true
        try await wait { vault.count == 1 && a.model.backupState == .idle }
        XCTAssertEqual(vault.count, 1)
        XCTAssertEqual(a.model.backupState, .idle)
        XCTAssertTrue(a.model.lastBackup.hasPrefix("Today"))
        let stored = try await LocalBackups(vault: vault, key: { key }).fetch(words: key.words())
        XCTAssertEqual(stored?.chats.map(\.accountID).sorted(), ["mom", "sam"])
        XCTAssertEqual(stored?.chats.first { $0.accountID == "mom" }?.messages.map(\.text), ["hello", "see you"], "The ten minute message is left out")
    }

    func testTurningBackupsOffRemovesTheStoredCopyAtOnce() async throws {
        let a = phone(key: .generate(), seed: seed())
        a.model.backupsOn = true
        try await wait { vault.count == 1 && a.model.backupState == .idle }
        XCTAssertEqual(vault.count, 1)
        a.model.backupsOn = false
        try await wait { vault.count == 0 && a.model.lastBackup == "Never" }
        XCTAssertEqual(vault.count, 0)
        XCTAssertEqual(a.model.lastBackup, "Never")
    }

    func testWithoutARecoveryKeyNothingIsSentAndItSaysSo() async throws {
        let a = phone(key: nil, seed: seed())
        XCTAssertFalse(a.model.hasRecoveryKey)
        await a.model.backUpNow()
        XCTAssertEqual(a.model.backupState, .failed)
        XCTAssertEqual(vault.count, 0)
    }

    func testABackupIsSentOncePerDayAndOnlyWhenSomethingChanged() async throws {
        let a = phone(key: .generate(), seed: seed())
        a.model.backupsOn = true
        try await wait { vault.uploads == 1 && a.model.backupState == .idle }
        XCTAssertEqual(vault.uploads, 1)
        clock.addTimeInterval(23 * 3_600)
        a.model.removeExpired(); try await settle()
        XCTAssertEqual(vault.uploads, 1, "Not yet a day")
        clock.addTimeInterval(2 * 3_600)
        a.model.removeExpired(); try await settle()
        XCTAssertEqual(vault.uploads, 1, "A day on, but nothing changed: nothing to send")
        XCTAssertTrue(a.model.lastBackup.hasPrefix("Today"), "Still counted as backed up")
        a.model.send("a new message", to: a.model.chats[0].id)
        clock.addTimeInterval(25 * 3_600)
        a.model.removeExpired(); try await wait { vault.uploads == 2 && a.model.backupState == .idle }
        XCTAssertEqual(vault.uploads, 2, "Something new: sent")
    }

    func testAFailedBackupIsTriedAgainAfterAnHourNotBefore() async throws {
        let a = phone(key: .generate(), seed: seed())
        vault.failUploads = true
        a.model.backupsOn = true
        try await wait { a.model.backupState == .failed }
        XCTAssertEqual(a.model.backupState, .failed)
        XCTAssertEqual(a.model.lastBackup, "Never")
        vault.failUploads = false
        clock.addTimeInterval(30 * 60)
        a.model.backUpIfDue(); try await settle()
        XCTAssertEqual(vault.count, 0, "Too soon after the failure")
        clock.addTimeInterval(31 * 60)
        a.model.backUpIfDue(); try await wait { vault.count == 1 && a.model.backupState == .idle }
        XCTAssertEqual(vault.count, 1)
        XCTAssertEqual(a.model.backupState, .idle)
    }

    func testANewPhoneGetsTheMessagesAndTheLatestPeopleBack() async throws {
        let key = RecoveryKey.generate()
        let old = phone(key: key, seed: seed())
        old.model.backupsOn = true
        try await wait { vault.count == 1 && old.model.backupState == .idle }

        let new = phone(key: nil, record: record())
        try await new.model.restoreAccount(words: key.words()) { _ in }
        XCTAssertEqual(new.model.restoredMessages, true)
        XCTAssertTrue(new.model.backupsOn, "Backups carry on from the new phone")
        let mom = try XCTUnwrap(new.model.chats.first { $0.contact?.accountID == "mom" })
        XCTAssertEqual(mom.messages.compactMap { m -> String? in if case .text(let t) = m.body { return t }; return nil }, ["hello", "see you"])
        XCTAssertEqual(mom.preview, "see you")
        XCTAssertNotNil(new.model.chats.first { $0.contact?.accountID == "sam" })
        XCTAssertNotNil(new.model.chats.first { $0.contact?.accountID == "newfriend" }, "Someone added after the backup is there too")
        XCTAssertEqual(new.model.chats.count, 3)
        XCTAssertEqual(new.model.blockedPeople.map(\.id), ["troll"], "The block list comes from the account record")
        XCTAssertEqual(new.model.profile.handle, "me.bcdf1234")
        XCTAssertFalse(new.model.readReceipts)
        // And it is on disk on the new phone.
        XCTAssertEqual(new.archive.data?.chats.count, 3)
    }

    private func smallJPEG(_ color: UIColor) -> Data {
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 192, height: 192), format: format).image { color.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 192, height: 192)) }.jpegData(compressionQuality: 0.7)!
    }

    func testPhotosComeBackWithANewPhone() async throws {
        let key = RecoveryKey.generate()
        let old = phone(key: key, seed: seed())
        let momsPhoto = smallJPEG(.systemRed), mine = smallJPEG(.systemBlue)
        old.model.avatars.save(momsPhoto, for: "mom")
        old.model.avatars.save(mine, for: AppModel.ownPhotoKey)
        old.model.backupsOn = true
        try await wait { vault.count == 1 && old.model.backupState == .idle }

        var content = record()
        content.avatar = mine
        let new = phone(key: nil, record: content)
        try await new.model.restoreAccount(words: key.words()) { _ in }
        XCTAssertEqual(new.model.profilePhoto, mine, "Our own photo comes from the account record")
        XCTAssertEqual(new.model.photo(for: "mom"), momsPhoto, "Our contacts' photos come from the backup")
        XCTAssertNil(new.model.photo(for: "sam"))
    }

    func testARestoreWithoutABackupKeepsOnlyOurOwnPhoto() async throws {
        var content = record()
        content.avatar = smallJPEG(.systemGreen)
        let new = phone(key: nil, record: content)
        try await new.model.restoreAccount(words: RecoveryKey.generate().words()) { _ in }
        XCTAssertNotNil(new.model.profilePhoto)
        XCTAssertTrue(new.model.avatars.all().keys.allSatisfy { $0 == AppModel.ownPhotoKey })
    }

    func testRestoreWithNoBackupSaysSoAndStillBringsThePeople() async throws {
        let key = RecoveryKey.generate()
        let new = phone(key: nil, record: record())
        try await new.model.restoreAccount(words: key.words()) { _ in }
        XCTAssertNil(new.model.restoredMessages)
        XCTAssertEqual(new.model.chats.count, 3)
        XCTAssertFalse(new.model.backupsOn)
        XCTAssertTrue(new.model.chats.allSatisfy { $0.messages.isEmpty })
    }

    func testAnUnreadableBackupDoesNotStopTheAccountComingBack() async throws {
        let key = RecoveryKey.generate()
        vault.put(key.backupID, Data(repeating: 9, count: 600))
        let new = phone(key: nil, record: record())
        try await new.model.restoreAccount(words: key.words()) { _ in }
        XCTAssertEqual(new.model.restoredMessages, false)
        XCTAssertEqual(new.model.chats.count, 3, "The people are back anyway")
        XCTAssertEqual(new.model.profile.handle, "me.bcdf1234")
    }

    func testABackupFileTheyKeptRestoresWithTheirWordsAndNoServerCopy() async throws {
        let key = RecoveryKey.generate()
        let old = phone(key: key, seed: seed())
        let file = try old.model.exportBackupFile()
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(file.lastPathComponent.hasPrefix("WireDog-backup-"))
        XCTAssertTrue(file.pathExtension == "wpbackup")
        XCTAssertEqual(vault.count, 0, "Making a file sends nothing")

        let new = phone(key: nil, record: record())
        new.model.restoreBackupFile = file
        try await new.model.restoreAccount(words: key.words()) { _ in }
        XCTAssertEqual(new.model.restoredMessages, true)
        XCTAssertEqual(new.model.chats.first { $0.contact?.accountID == "mom" }?.messages.count, 2)

        // The wrong words don't open it.
        let other = phone(key: nil, record: record())
        other.model.restoreBackupFile = file
        try await other.model.restoreAccount(words: RecoveryKey.generate().words()) { _ in }
        XCTAssertEqual(other.model.restoredMessages, false)
    }

    func testANewRecoveryKeyReplacesTheBackupUnderTheNewKey() async throws {
        let old = RecoveryKey.generate()
        let a = phone(key: old, seed: seed())
        a.model.backupsOn = true
        try await wait { vault.get(old.backupID) != nil && a.model.backupState == .idle }
        XCTAssertNotNil(vault.get(old.backupID))
        let words = try await a.model.rotateRecoveryKey()
        XCTAssertNotNil(vault.get(old.backupID), "The old copy stays until the new words have been shown")
        await a.model.finishNewRecoveryKey()
        try await wait { vault.get(old.backupID) == nil && vault.count == 1 && a.model.backupState == .idle }
        let fresh = try XCTUnwrap(RecoveryKey(words: words))
        XCTAssertNil(vault.get(old.backupID), "Nothing is left that the old key could open")
        XCTAssertNotNil(vault.get(fresh.backupID), "A new backup is made under the new key")
    }

    func testDeletingTheAccountDeletesTheBackup() async throws {
        let a = phone(key: .generate(), seed: seed())
        a.model.backupsOn = true
        try await wait { vault.count == 1 && a.model.backupState == .idle }
        XCTAssertEqual(vault.count, 1)
        try await a.model.resetAccount()
        XCTAssertEqual(vault.count, 0)
        XCTAssertFalse(a.model.backupsOn)
    }

    func testMessagesThatVanishQuicklyNeverReachTheServerCopy() async throws {
        let key = RecoveryKey.generate()
        let a = phone(key: key, seed: seed())
        a.model.backupsOn = true
        try await wait { vault.get(key.backupID) != nil && a.model.backupState == .idle }
        let sealed = try XCTUnwrap(vault.get(key.backupID))
        let json = String(decoding: try key.openBackup(sealed), as: UTF8.self)
        XCTAssertFalse(json.contains("secret"))
        XCTAssertTrue(json.contains("hello"))
    }
}
