import CryptoKit
import Foundation
import LibSignalClient

/// Who a Recovery Key already on this phone belongs to, read from the record it unlocks.
struct PreviousAccount: Equatable {
    var name: String
    var handle: String
}

/// What a phone that is being set up can learn about an earlier account of its own.
enum PreviousAccountLookup: Equatable {
    /// No key on this phone, or the server has no record for it: a first install.
    case none
    /// The key is here and the record opened.
    case found(PreviousAccount)
    /// The key is here but the server could not be asked (offline). Who it was is not known yet.
    case unknown
    /// The server answered that the saved words cannot get the account back: they were replaced, or it has no record
    /// for them although this device still has a sign-in. Who it was, when the record could still be read.
    case unusable(PreviousAccount?)
}

/// What a device that finds an account from before was on it.
enum PreviousRole: Equatable {
    /// The main device, still signed in (or the server could not be asked).
    case main
    case linked
    /// No longer signed in: replaced by a restore elsewhere, or removed.
    case signedOut
}

/// Whether the words on this device still work.
enum WordsState: Equatable {
    case good
    /// New words were made elsewhere: these no longer bring the account back.
    case replaced
    /// The server could not be asked.
    case unknown
}

/// The Recovery Key, and the encrypted record on the server that it unlocks.
protocol RecoveryService {
    /// Whether this phone holds a key.
    var hasKey: Bool { get }
    /// The key as words, for showing it again after Face ID.
    func words() -> [String]?
    /// Makes a key if there is none, stores the encrypted record on the server, and gives the words.
    func createKey(_ content: AccountRecord.Content) async throws -> [String]
    /// A new key replaces the old one, which stops working.
    func rotateKey(_ content: AccountRecord.Content) async throws -> [String]
    /// Brings the stored record up to date after contacts or settings change.
    func update(_ content: AccountRecord.Content) async throws
    /// Takes the account over on this phone and signs the old one out. `progress` is 0 to 100.
    func restore(words: [String], progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content
    /// Removes the key and its record, as when the account is deleted.
    func delete() async
    /// Whether this phone already holds the key to an account (the app was deleted and installed again), and whose.
    func previousAccount() async -> PreviousAccountLookup
    /// `restore`, telling `committing` whether the words are for the account this device already holds. It is called once
    /// the record has opened, just before the server is asked to move the account.
    func restore(words: [String], committing: @MainActor @Sendable (_ sameAccount: Bool) -> Void,
                 progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content
    /// Whether the server answers that it has no record for the key on this device (true also with no key). Throws when
    /// it could not be asked.
    func hasNoRecord() async throws -> Bool
    /// Takes the key off this device. Its record and backup stay on the server, so the written words still work.
    func forgetKey()
    /// New words that are not the only ones yet: the old ones still work until `finishNewKey`.
    var hasPendingKey: Bool { get }
    /// The pending words have been on screen, so finishing can be retried without them.
    var pendingKeyWasShown: Bool { get }
    /// Call once new words have been shown: from then on they are the only ones. Safe to repeat.
    func finishNewKey() async -> WordsState
    /// Asks whether the words this device holds still work.
    func checkWords() async -> WordsState
    /// The current key, to send to the person's own other devices.
    var currentSecret: Data? { get }
    /// Takes words another of the person's devices made, once the server says they are the current ones.
    func adopt(_ secret: Data) async -> Bool
    /// The words these replaced, while a backup may still be stored only under them.
    var previousKeyWords: [String]? { get }
    func forgetPreviousKey()
    /// What lets the server remove the records together with the account: those of every set of words held here.
    var recordReferences: [RecoveryReference] { get }
    /// Records of replaced words that the server has not yet confirmed are removed.
    var hasRecordsToRemove: Bool { get }
    func removeReplacedRecords() async
}

extension RecoveryService {
    /// Previews and tests have no earlier account.
    func previousAccount() async -> PreviousAccountLookup { .none }
    func restore(words: [String], committing: @MainActor @Sendable (_ sameAccount: Bool) -> Void,
                 progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content {
        try await restore(words: words, progress: progress)
    }
    func hasNoRecord() async throws -> Bool { !hasKey }
    func forgetKey() {}
    var hasPendingKey: Bool { false }
    var pendingKeyWasShown: Bool { false }
    func finishNewKey() async -> WordsState { .good }
    func checkWords() async -> WordsState { .good }
    var currentSecret: Data? { nil }
    func adopt(_ secret: Data) async -> Bool { false }
    var previousKeyWords: [String]? { nil }
    func forgetPreviousKey() {}
    var recordReferences: [RecoveryReference] { [] }
    var hasRecordsToRemove: Bool { false }
    func removeReplacedRecords() async {}
}

/// For previews and tests: no server, and nothing leaves the phone.
final class LocalRecovery: RecoveryService {
    private var key: RecoveryKey?

    init(key: RecoveryKey? = nil) { self.key = key }

    var hasKey: Bool { key != nil }
    func words() -> [String]? { key?.words() }

    func createKey(_ content: AccountRecord.Content) async throws -> [String] {
        let made = key ?? RecoveryKey.generate()
        key = made
        return made.words()
    }

    func rotateKey(_ content: AccountRecord.Content) async throws -> [String] {
        key = RecoveryKey.generate()
        return key!.words()
    }

    func update(_ content: AccountRecord.Content) async throws {}

    func restore(words: [String], progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content {
        throw AccountError.unreachable
    }

    func delete() async { key = nil }
    func forgetKey() { key = nil }
}

/// What goes with the current words while they are being changed. Kept in the Keychain beside them.
private struct RecoveryChange: Codable, Equatable {
    /// The account all of this belongs to. It means nothing for any other.
    var account: String?
    /// New words, not yet the only ones. Never thrown away until the server says where they stand.
    var pending: Data?
    /// Their record is on the server, so they can be shown.
    var recordSaved = false
    var shown = false
    /// The server said the words held here were replaced.
    var replaced = false
    /// The words before, while a backup may still be stored only under them.
    var previous: Data?
    /// Replaced words whose record the server has not yet confirmed it removed.
    var unremoved: [Data]?
}

private final class MemoryChangesStore: SecretStore {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

struct ServerRecovery: RecoveryService {
    let accounts: ServerAccounts
    /// Holds the 32 bytes the words stand for. Stays on this phone: not in backups, not synced.
    let store: SecretStore
    /// What changes while new words are made.
    let changes: SecretStore

    static let changesService = "com.wiredog.messenger.recovery.changes"

    /// With a store of its own (tests), what changes is kept in memory unless a store for it is given too.
    init(accounts: ServerAccounts, store: SecretStore? = nil, changes: SecretStore? = nil) {
        self.accounts = accounts
        self.store = store ?? KeychainStore(service: "com.wiredog.messenger.recovery")
        self.changes = changes ?? (store == nil ? KeychainStore(service: Self.changesService) : MemoryChangesStore())
    }

    private static func key(_ data: Data?) -> RecoveryKey? {
        data.flatMap { $0.count == 32 ? RecoveryKey(entropy: $0) : nil }
    }

    private var saved: RecoveryKey? { Self.key((try? store.load()).flatMap { $0 }) }

    private var change: RecoveryChange {
        (try? changes.load()).flatMap { $0 }.flatMap { try? JSONDecoder().decode(RecoveryChange.self, from: $0) } ?? RecoveryChange()
    }

    private func set(_ change: RecoveryChange) throws {
        if change == RecoveryChange() { try? changes.delete() } else { try changes.save(JSONEncoder().encode(change)) }
    }

    /// The words to show and to save under: the new ones once their record is stored.
    private var live: RecoveryKey? {
        let change = change
        return (change.recordSaved ? Self.key(change.pending) : nil) ?? saved
    }

    var hasKey: Bool { live != nil }
    func words() -> [String]? { live?.words() }
    var hasPendingKey: Bool { change.recordSaved && change.pending != nil }
    var pendingKeyWasShown: Bool { hasPendingKey && change.shown }
    var currentSecret: Data? { saved?.entropy }
    var previousKeyWords: [String]? { Self.key(change.previous)?.words() }
    var recordReferences: [RecoveryReference] {
        let change = change
        let held = [saved, Self.key(change.pending), Self.key(change.previous)] + (change.unremoved ?? []).map(Self.key)
        var seen = Set<Data>()
        return held.compactMap { $0 }.filter { seen.insert($0.entropy).inserted }
            .map { RecoveryReference(recordID: $0.recordID, auth: $0.authSecret) }
    }

    var hasRecordsToRemove: Bool { !(change.unremoved ?? []).isEmpty }

    /// Kept and tried again until the server confirms, so no record of replaced words stays behind.
    func removeReplacedRecords() async {
        for entropy in change.unremoved ?? [] {
            guard let key = Self.key(entropy), await remove(key) else { continue }
            var next = change
            next.unremoved?.removeAll { $0 == entropy }
            if next.unremoved?.isEmpty == true { next.unremoved = nil }
            try? set(next)
        }
    }

    func forgetPreviousKey() {
        var next = change
        next.previous = nil
        try? set(next)
    }

    func createKey(_ content: AccountRecord.Content) async throws -> [String] {
        // A saved key is used again only when its record is for the account signed in now. A key left from another
        // account is never reused: that would write over the record the other account is restored from.
        let account = try signedInAccount()
        let held = saved
        var own = false
        if let held { own = try await owner(of: held) == account.accountID }
        if own, let held, !hasPendingKey {
            try await upload(held, content)
            return held.words()
        }
        // A key left from another account is not carried into anything below: it is replaced, never removed.
        let words = try await makeKey(content, replacingCurrent: !own)
        AppLog.info("recovery", "Recovery Key created")
        return words
    }

    func rotateKey(_ content: AccountRecord.Content) async throws -> [String] {
        // Words already shown are finished first, so they are not dropped for newer ones.
        if pendingKeyWasShown { _ = await finishNewKey() }
        let words = try await makeKey(content, replacingCurrent: false)
        AppLog.info("recovery", "New Recovery Key saved")
        return words
    }

    /// The first half: the server is told the new words are coming, and their record is saved. The old words, if any,
    /// keep working until `finishNewKey`.
    private func makeKey(_ content: AccountRecord.Content, replacingCurrent: Bool) async throws -> [String] {
        let account = try signedInAccount().accountID
        var next = change
        if next.account != account { next = RecoveryChange(account: account) }
        // An attempt that did not get as far as the screen is carried on with the same words.
        let key = (next.shown ? nil : Self.key(next.pending)) ?? RecoveryKey.generate()
        next.pending = key.entropy
        next.recordSaved = false
        next.shown = false
        try set(next)
        try await tell("v1/recovery/words/begin", key)
        // The record under the new words says what came before, so the last backup can be found even if the device
        // that makes backups is lost before it saves one under them.
        try await upload(key, content, replacing: replacingCurrent ? nil : saved)
        next = change
        next.recordSaved = true
        next.replaced = false
        try set(next)
        if replacingCurrent || saved == nil { try store.save(key.entropy) }
        return key.words()
    }

    func finishNewKey() async -> WordsState {
        var next = change
        guard next.recordSaved, let pending = Self.key(next.pending) else { return .good }
        next.shown = true
        try? set(next)
        do {
            try await tell("v1/recovery/words/commit", pending)
        } catch AccountError.wordsReplaced {
            next.pending = nil
            next.recordSaved = false
            next.shown = false
            next.replaced = true
            try? set(next)
            return .replaced
        } catch {
            return .unknown
        }
        let old = saved
        do { try store.save(pending.entropy) } catch { return .unknown }
        next.pending = nil
        next.recordSaved = false
        next.shown = false
        next.replaced = false
        if let old, old != pending {
            next.previous = old.entropy
            next.unremoved = (next.unremoved ?? []) + [old.entropy]
        }
        try? set(next)
        await removeReplacedRecords()
        AppLog.info("recovery", "Recovery Key replaced")
        return .good
    }

    /// Where the server says a key's words stand: "current", "pending", "replaced" or "none".
    private func standing(of key: RecoveryKey) async throws -> String {
        struct Answer: Decodable { var words: String }
        let body = try JSONEncoder().encode(["restore": key.restoreProof])
        let data = try await accounts.send("POST", "v1/recovery/words/check", body: body, as: try signedInAccount())
        return try JSONDecoder().decode(Answer.self, from: data).words
    }

    func checkWords() async -> WordsState {
        guard let key = live else { return .good }
        do {
            let replaced = try await standing(of: key) == "replaced"
            var next = change
            next.replaced = replaced
            try? set(next)
            return replaced ? .replaced : .good
        } catch {
            return change.replaced ? .replaced : .unknown
        }
    }

    func adopt(_ secret: Data) async -> Bool {
        guard let key = Self.key(secret), (try? await standing(of: key)) == "current" else { return false }
        let old = saved
        do { try store.save(secret) } catch { return false }
        var next = change
        next.account = accounts.accountID
        next.pending = nil
        next.recordSaved = false
        next.shown = false
        next.replaced = false
        if let old, old != key { next.previous = old.entropy }
        try? set(next)
        return true
    }

    private func tell(_ path: String, _ key: RecoveryKey) async throws {
        let body = try JSONEncoder().encode(["restore": key.restoreProof])
        _ = try await accounts.send("POST", path, body: body, as: try signedInAccount())
    }

    func update(_ content: AccountRecord.Content) async throws {
        // A device holding replaced words saves nothing under them.
        guard let key = live, !change.replaced else { return }
        do {
            try await upload(key, content)
        } catch AccountError.wordsReplaced {
            var next = change
            next.replaced = true
            try? set(next)
            throw AccountError.wordsReplaced
        }
    }

    func delete() async {
        guard let key = live else { return }
        await remove(key)
        forgetKey()
    }

    func hasNoRecord() async throws -> Bool {
        guard let key = live else { return true }
        do {
            _ = try await accounts.send("POST", "v1/recovery/fetch", body: JSONEncoder().encode(["recordId": key.recordID]), as: nil)
            return false
        } catch AccountError.notFound {
            return true
        }
    }

    func forgetKey() {
        try? store.delete()
        try? changes.delete()
    }

    /// The account a key's record is for. Nil when the server has no record, or it doesn't open.
    private func owner(of key: RecoveryKey) async throws -> String? {
        struct Fetched: Decodable { var ciphertext: Data }
        do {
            let data = try await accounts.send("POST", "v1/recovery/fetch",
                                               body: JSONEncoder().encode(["recordId": key.recordID]), as: nil)
            guard let sealed = try? JSONDecoder().decode(Fetched.self, from: data).ciphertext,
                  let plain = try? key.open(sealed) else { return nil }
            return (try? JSONDecoder().decode(AccountRecord.self, from: plain))?.accountID
        } catch AccountError.notFound {
            return nil
        }
    }

    // MARK: Server

    private func signedInAccount() throws -> DeviceAccount {
        guard let account = try accounts.savedAccount(), account.accountID != nil else { throw AccountError.noAccount }
        return account
    }

    /// The most the server takes.
    static let maxRecordBytes = 128 * 1024

    /// The record, encrypted. If the contacts' keys would make it too big they are left out: a contact without one is
    /// simply treated as new, which is better than not saving at all.
    static func sealedRecord(_ key: RecoveryKey, accountID: String, identityKeyPair: Data,
                             content: AccountRecord.Content, previousKey: Data? = nil) throws -> Data {
        var record = AccountRecord(previousKey: previousKey, accountID: accountID, identityKeyPair: identityKeyPair, content: content)
        let sealed = try key.seal(JSONEncoder().encode(record))
        guard sealed.count > maxRecordBytes else { return sealed }
        // The delivery keys go first: a contact without one is told with the next message instead.
        for index in record.content.contacts.indices { record.content.contacts[index].deliveryKey = nil }
        let lighter = try key.seal(JSONEncoder().encode(record))
        guard lighter.count > maxRecordBytes else { return lighter }
        for index in record.content.contacts.indices { record.content.contacts[index].identityKey = nil }
        return try key.seal(JSONEncoder().encode(record))
    }

    private func upload(_ key: RecoveryKey, _ content: AccountRecord.Content, replacing: RecoveryKey? = nil) async throws {
        // An earlier "previous" that no backup has caught up with is kept over the words being replaced now.
        let before = change.previous ?? replacing?.entropy
        let account = try signedInAccount()
        let sealed = try Self.sealedRecord(key, accountID: account.accountID!, identityKeyPair: account.identityKeyPair,
                                           content: content, previousKey: before.flatMap { $0 == key.entropy ? nil : $0 })
        struct Body: Encodable {
            var recordId: Data
            var auth: Data
            var ciphertext: Data
            var restore: Data
        }
        let body = try JSONEncoder().encode(Body(recordId: key.recordID, auth: key.authSecret, ciphertext: sealed, restore: key.restoreProof))
        _ = try await accounts.send("PUT", "v1/recovery", body: body, as: account)
    }

    /// True once the server has said the record is gone.
    @discardableResult
    private func remove(_ key: RecoveryKey) async -> Bool {
        guard let account = try? signedInAccount() else { return false }
        struct Body: Encodable {
            var recordId: Data
            var auth: Data
        }
        guard let body = try? JSONEncoder().encode(Body(recordId: key.recordID, auth: key.authSecret)) else { return false }
        return (try? await accounts.send("POST", "v1/recovery/delete", body: body, as: account)) != nil
    }

    // MARK: Earlier account

    /// The key survives deleting the app (it lives in the Keychain), so a reinstall finds it here. Its record on the server
    /// holds the name and handle, which the server itself never keeps in readable form.
    func previousAccount() async -> PreviousAccountLookup {
        // New words not yet finished, then the ones before: either may be what the record is under.
        let change = change
        let keys = [change.recordSaved ? Self.key(change.pending) : nil, saved].compactMap { $0 }
        guard !keys.isEmpty else { return .none }
        var replaced: PreviousAccount?
        for key in keys {
            do {
                struct Fetched: Decodable { var ciphertext: Data }
                let data = try await accounts.send("POST", "v1/recovery/fetch",
                                                   body: JSONEncoder().encode(["recordId": key.recordID]), as: nil)
                guard let sealed = try? JSONDecoder().decode(Fetched.self, from: data).ciphertext,
                      let plain = try? key.open(sealed),
                      let record = try? JSONDecoder().decode(AccountRecord.self, from: plain) else { return .unknown }
                let found = PreviousAccount(name: record.content.displayName, handle: record.content.handle)
                // A record can outlive its words for a while. With no sign-in, or no answer, it is taken as good.
                if (try? await standing(of: key)) == "replaced" {
                    replaced = found
                    continue
                }
                return .found(found)
            } catch AccountError.notFound {
                continue
            } catch {
                return .unknown
            }
        }
        // The server answered for every set of words. With a sign-in still here this is never taken for a first install,
        // which would erase the saved words without saying so.
        return replaced != nil || accounts.accountID != nil ? .unusable(replaced) : .none
    }

    // MARK: Restore

    func restore(words: [String], progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content {
        try await restore(words: words, committing: { _ in }, progress: progress)
    }

    func restore(words: [String], committing: @MainActor @Sendable (_ sameAccount: Bool) -> Void,
                 progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content {
        guard let key = RecoveryKey(words: words) else { throw AccountError.invalidKey }
        progress(10)

        // Find and open the record. Nobody without the key can do either.
        struct Fetched: Decodable { var ciphertext: Data }
        let fetched: Data
        do {
            fetched = try await accounts.send("POST", "v1/recovery/fetch",
                                              body: JSONEncoder().encode(["recordId": key.recordID]), as: nil)
        } catch AccountError.notFound {
            throw AccountError.noAccountForKey
        }
        guard let sealed = try? JSONDecoder().decode(Fetched.self, from: fetched).ciphertext,
              let plain = try? key.open(sealed),
              let record = try? JSONDecoder().decode(AccountRecord.self, from: plain),
              let identity = try? IdentityKeyPair(bytes: record.identityKeyPair) else {
            throw AccountError.noAccountForKey
        }
        progress(40)

        // This phone becomes the account's device: same identity, new keys and a new sign-in secret.
        var device = try DeviceAccount.generate(identity: identity)
        let registration = device.registration

        struct Challenge: Decodable { var nonce: String }
        let challenge = try JSONDecoder().decode(
            Challenge.self, from: try await accounts.send("POST", "v1/recovery/challenge", body: Data("{}".utf8), as: nil))
        guard let nonce = Data(base64Encoded: challenge.nonce) else { throw AccountError.server(0) }

        // A linked device that becomes the main one gives up the entry it had.
        struct Previous: Encodable {
            var deviceNumber: Int
            var deviceSecret: Data
        }
        let held = try? accounts.savedAccount()
        let previous = held.flatMap { $0.accountID == record.accountID && $0.device != 1 ? Previous(deviceNumber: $0.device, deviceSecret: $0.registration.deviceSecret) : nil }

        // Signed with the identity key, over everything the request asks for. Matches the server.
        let message = Self.restoreMessage(nonce: nonce, recordID: key.recordID, accountID: record.accountID,
                                          registration: registration)
        let signature = identity.privateKey.generateSignature(message: message)

        struct Restore: Encodable {
            var recordId: Data
            var auth: Data
            var accountId: String
            var nonce: String
            var signature: Data
            var deviceSecret: Data
            var registrationId: UInt32
            var signedKey: UploadKey
            var lastResortKey: UploadKey
            var deliveryKey: Data
            var oneTimeKeys: [UploadKey]
            var postQuantumKeys: [UploadKey]
            var restore: Data
            var previous: Previous?
        }
        let body = try JSONEncoder().encode(Restore(
            recordId: key.recordID, auth: key.authSecret, accountId: record.accountID, nonce: challenge.nonce,
            signature: signature, deviceSecret: registration.deviceSecret,
            registrationId: registration.registrationId, signedKey: registration.signedKey,
            lastResortKey: registration.lastResortKey, deliveryKey: registration.deliveryKey,
            oneTimeKeys: registration.oneTimeKeys,
            postQuantumKeys: registration.postQuantumKeys, restore: key.restoreProof, previous: previous))
        await committing(accounts.accountID == record.accountID)
        do {
            _ = try await accounts.send("POST", "v1/recovery/restore", body: body, as: nil)
        } catch AccountError.server(403) {
            throw AccountError.restoreRefused
        }
        progress(75)

        // From here this phone is the account.
        device.accountID = record.accountID
        try accounts.store.save(JSONEncoder().encode(device))
        try store.save(key.entropy)
        let unremoved = change.account == record.accountID ? change.unremoved : nil
        try? set(RecoveryChange(account: record.previousKey == nil && unremoved == nil ? nil : record.accountID,
                                previous: record.previousKey, unremoved: unremoved))
        AppLog.info("recovery", "Account restored on this phone")
        progress(100)
        return record.content
    }

    /// The bytes the identity key signs. The server builds exactly the same.
    static func restoreMessage(nonce: Data, recordID: Data, accountID: String, registration: Registration) -> Data {
        var registrationBytes = withUnsafeBytes(of: registration.registrationId.bigEndian) { Data($0) }
        var message = Data("wpm-restore-v1".utf8)
        message += nonce
        message += recordID
        message += Data(accountID.utf8)
        message += Data(SHA256.hash(data: registration.deviceSecret))
        message += registrationBytes
        message += registration.signedKey.publicKey
        message += registration.lastResortKey.publicKey
        message += registration.deliveryKey
        registrationBytes.removeAll()
        return message
    }
}
