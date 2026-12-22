import Foundation
import LibSignalClient

struct DeviceInfo: Codable, Equatable {
    var deviceNumber: UInt32
    var registrationId: UInt32
}

/// What the encryption library needs to remember between launches.
struct ProtocolSnapshot: Codable {
    /// Keyed by "accountID.deviceNumber".
    var sessions: [String: Data] = [:]
    /// The identity key of each person, keyed by account ID: one per account, whatever the device, and never replaced.
    /// (Older saved state keyed it by "accountID.deviceNumber"; it is moved over when loaded.)
    var identities: [String: Data] = [:]
    var usedPreKeys: Set<UInt32> = []
    var usedPostQuantumKeys: Set<UInt32> = []
    /// The devices each person had when we last looked.
    var knownDevices: [String: [DeviceInfo]] = [:]
    /// A different identity key that someone's messages or keys showed, which has not been trusted yet.
    /// Optional so files saved before this existed still load.
    var pendingIdentities: [String: Data]? = nil
    /// The key each contact gave us for sending to them without signing in. Optional so older files still load.
    var deliveryKeys: [String: Data]? = nil
    /// What was learned from the public key list. Optional so older files still load.
    var transparency: TransparencyState? = nil
    /// Accounts whose key this version saved for the first time. Only these are asked about again.
    var newKeys: Set<String>? = nil
    /// Keys the person marked Verified by hand, as account ID to a hash of the key compared. A mark counts only while
    /// that is still the saved key, and such a key is never forgotten.
    var verifiedKeys: [String: Data]? = nil
    /// Chats the person deleted whose key was never confirmed: adding the contact again starts fresh.
    var deletedChats: Set<String>? = nil
    /// Contacts whose saved keys disagreed when moved over, waiting to be warned about.
    var keyNotices: Set<String>? = nil
    /// Each use of the reusable key, as "keyID.signedKeyID.baseKey", so a repeat is refused.
    var reusableKeyUses: [String]? = nil
    /// Hashes of first messages already read, so one delivered again is simply ignored.
    var readFirstMessages: [Data]? = nil
    /// When each sender was last asked to send a refused message again.
    var askedAgain: [String: Date]? = nil

    static let replayRecordLimit = 2_000
}

enum ProtocolStoreError: Error {
    case missingKey(UInt32)
    case missingSession
    /// Something tried to replace a saved identity key.
    case identityReplaced
    /// The reusable key was used a second time for the same first message.
    case repeatedFirstMessage
}

/// Holds this phone's keys and sessions for the encryption library.
final class ProtocolStore: IdentityKeyStore, PreKeyStore, SignedPreKeyStore, KyberPreKeyStore, SessionStore {
    private let identityPair: IdentityKeyPair
    private let registrationID: UInt32
    private var preKeys: [UInt32: PreKeyRecord] = [:]
    private var signedPreKeys: [UInt32: SignedPreKeyRecord] = [:]
    private var postQuantumKeys: [UInt32: KyberPreKeyRecord] = [:]
    /// The last-resort key and the ones it replaced: all are kept for good, never used up.
    private var lastResortIDs: Set<UInt32> = []
    private let save: (ProtocolSnapshot) -> Void
    private let accountID: String
    /// Set when the reusable key was just refused: the library may not pass our own error back.
    var refusedRepeat = false

    var snapshot: ProtocolSnapshot { didSet { save(snapshot) } }

    init(account: DeviceAccount, accountID: String, snapshot: ProtocolSnapshot,
         save: @escaping (ProtocolSnapshot) -> Void) throws {
        self.accountID = accountID
        identityPair = try IdentityKeyPair(bytes: account.identityKeyPair)
        registrationID = account.registration.registrationId
        self.snapshot = snapshot
        self.save = save

        for data in account.preKeys {
            let record = try PreKeyRecord(bytes: data)
            if !snapshot.usedPreKeys.contains(record.id) { preKeys[record.id] = record }
        }
        let signed = try SignedPreKeyRecord(bytes: account.signedPreKey)
        signedPreKeys[signed.id] = signed

        for retired in account.retiredSignedKeys ?? [] {
            let record = try SignedPreKeyRecord(bytes: retired.record)
            signedPreKeys[record.id] = record
        }
        for data in [account.lastResortKey] + (account.retiredLastResortKeys ?? []).map(\.record) {
            let record = try KyberPreKeyRecord(bytes: data)
            lastResortIDs.insert(record.id)
            postQuantumKeys[record.id] = record
        }
        for data in account.postQuantumPreKeys {
            let record = try KyberPreKeyRecord(bytes: data)
            if !snapshot.usedPostQuantumKeys.contains(record.id) { postQuantumKeys[record.id] = record }
        }
        moveIdentitiesToAccounts()
        // The record of a reusable key's uses lasts as long as that key does.
        if let uses = self.snapshot.reusableKeyUses {
            let kept = uses.filter { use in use.split(separator: ".").first.flatMap { UInt32($0) }.map(lastResortIDs.contains) ?? false }
            if kept.count != uses.count { self.snapshot.reusableKeyUses = kept }
        }
    }

    /// Older saved state kept a key for each device. One per account now. Runs on every load and does nothing once done.
    private func moveIdentitiesToAccounts() {
        let old = snapshot.identities.filter { $0.key.contains(".") }
        let oldPending = snapshot.pendingIdentities?.keys.filter { $0.contains(".") } ?? []
        guard !old.isEmpty || !oldPending.isEmpty else { return }
        var next = snapshot
        var byAccount: [String: [UInt32: Data]] = [:]
        for (key, identity) in old {
            next.identities[key] = nil
            let parts = key.split(separator: ".")
            guard parts.count == 2, let device = UInt32(parts[1]) else { continue }
            byAccount[String(parts[0]), default: [:]][device] = identity
        }
        for key in oldPending { next.pendingIdentities?[key] = nil }
        for (account, keys) in byAccount where account != accountID && next.identities[account] == nil {
            let differ = Set(keys.values).count > 1
            if let first = keys[1] { next.identities[account] = first }
            // Two different keys, or none for the main device: what was made with the others is dropped.
            if differ || keys[1] == nil {
                next.sessions = next.sessions.filter { !$0.key.hasPrefix("\(account).") }
                next.knownDevices[account] = nil
            }
            if differ && keys[1] != nil { next.keyNotices = (next.keyNotices ?? []).union([account]) }
        }
        snapshot = next
    }

    static func key(_ address: ProtocolAddress) -> String { "\(address.name).\(address.deviceId)" }

    // MARK: Identity

    var localIdentity: IdentityKeyPair { identityPair }

    func identityKeyPair(context: StoreContext) throws -> IdentityKeyPair { identityPair }

    func localRegistrationId(context: StoreContext) throws -> UInt32 { registrationID }

    /// A saved key is never overwritten: an attempt throws, so the library stops too. Our own account is never saved:
    /// this device's own key is what it is compared with.
    func saveIdentity(_ identity: IdentityKey, for address: ProtocolAddress,
                      context: StoreContext) throws -> IdentityChange {
        let new = identity.serialize()
        if address.name == accountID {
            guard new == identityPair.identityKey.serialize() else { throw ProtocolStoreError.identityReplaced }
        } else if let old = snapshot.identities[address.name] {
            guard old == new else { throw ProtocolStoreError.identityReplaced }
        } else {
            var next = snapshot
            next.identities[address.name] = new
            next.newKeys = (next.newKeys ?? []).union([address.name])
            snapshot = next
        }
        return .newOrUnchanged
    }

    /// The first key seen for an account is trusted, for all of its devices. A different one is refused.
    func isTrustedIdentity(_ identity: IdentityKey, for address: ProtocolAddress, direction: Direction,
                           context: StoreContext) throws -> Bool {
        isTrusted(identity.serialize(), for: address.name)
    }

    func isTrusted(_ identity: Data, for account: String) -> Bool {
        guard let known = knownIdentity(of: account) else { return true }
        if known == identity { return true }
        var pending = snapshot.pendingIdentities ?? [:]
        pending[account] = identity
        snapshot.pendingIdentities = pending
        return false
    }

    /// The key an account must have: this device's own for our account, otherwise the one saved.
    func knownIdentity(of account: String) -> Data? {
        account == accountID ? identityPair.identityKey.serialize() : snapshot.identities[account]
    }

    func identity(for address: ProtocolAddress, context: StoreContext) throws -> IdentityKey? {
        try knownIdentity(of: address.name).map { try IdentityKey(bytes: $0) }
    }

    // MARK: One-time and signed keys

    func loadPreKey(id: UInt32, context: StoreContext) throws -> PreKeyRecord {
        guard let record = preKeys[id] else { throw ProtocolStoreError.missingKey(id) }
        return record
    }

    func storePreKey(_ record: PreKeyRecord, id: UInt32, context: StoreContext) throws {
        preKeys[id] = record
    }

    /// A one-time key is used once.
    func removePreKey(id: UInt32, context: StoreContext) throws {
        preKeys[id] = nil
        snapshot.usedPreKeys.insert(id)
    }

    func loadSignedPreKey(id: UInt32, context: StoreContext) throws -> SignedPreKeyRecord {
        guard let record = signedPreKeys[id] else { throw ProtocolStoreError.missingKey(id) }
        return record
    }

    func storeSignedPreKey(_ record: SignedPreKeyRecord, id: UInt32, context: StoreContext) throws {
        signedPreKeys[id] = record
    }

    func loadKyberPreKey(id: UInt32, context: StoreContext) throws -> KyberPreKeyRecord {
        guard let record = postQuantumKeys[id] else { throw ProtocolStoreError.missingKey(id) }
        return record
    }

    func storeKyberPreKey(_ record: KyberPreKeyRecord, id: UInt32, context: StoreContext) throws {
        postQuantumKeys[id] = record
    }

    /// One-time post-quantum keys are used once. The last-resort key stays.
    func markKyberPreKeyUsed(id: UInt32, signedPreKeyId: UInt32, baseKey: PublicKey,
                             context: StoreContext) throws {
        if lastResortIDs.contains(id) {
            let use = "\(id).\(signedPreKeyId).\(baseKey.serialize().base64EncodedString())"
            var uses = snapshot.reusableKeyUses ?? []
            if uses.contains(use) {
                refusedRepeat = true
                throw ProtocolStoreError.repeatedFirstMessage
            }
            uses.append(use)
            snapshot.reusableKeyUses = Array(uses.suffix(ProtocolSnapshot.replayRecordLimit))
            return
        }
        postQuantumKeys[id] = nil
        snapshot.usedPostQuantumKeys.insert(id)
    }

    // MARK: Sessions

    func loadSession(for address: ProtocolAddress, context: StoreContext) throws -> SessionRecord? {
        try snapshot.sessions[Self.key(address)].map { try SessionRecord(bytes: $0) }
    }

    func loadExistingSessions(for addresses: [ProtocolAddress], context: StoreContext) throws -> [SessionRecord] {
        try addresses.map { address in
            guard let record = try loadSession(for: address, context: context) else {
                throw ProtocolStoreError.missingSession
            }
            return record
        }
    }

    func storeSession(_ record: SessionRecord, for address: ProtocolAddress, context: StoreContext) throws {
        snapshot.sessions[Self.key(address)] = record.serialize()
    }
}
