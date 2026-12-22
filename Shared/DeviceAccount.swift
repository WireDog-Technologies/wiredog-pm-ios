import Foundation
import LibSignalClient
import Security

/// A public key as the server receives it.
struct UploadKey: Codable, Equatable {
    var keyId: UInt32
    var publicKey: Data
    var signature: Data? = nil
}

/// The body of `POST /v1/accounts`. `Data` is sent as base64.
struct Registration: Codable, Equatable {
    var identityKey: Data
    var deliveryKey: Data
    var deviceSecret: Data
    var registrationId: UInt32
    var signedKey: UploadKey
    var lastResortKey: UploadKey
    var oneTimeKeys: [UploadKey]
    var postQuantumKeys: [UploadKey]
}

/// An old signed or last-resort key, kept a while so a message already on its way can still be read.
struct RetiredKey: Codable, Equatable {
    var record: Data
    var retiredAt: Date
}

/// This phone's account. It holds private keys, so it lives only in the Keychain.
struct DeviceAccount: Codable {
    /// Nil until the server has accepted the registration.
    var accountID: String?
    /// Which of the account's devices this is. Nil is the phone the account was made on (device 1); a linked iPad, Mac or
    /// second phone has the number the server gave it.
    var deviceNumber: Int? = nil
    var device: Int { deviceNumber ?? 1 }
    var registration: Registration
    // Serialized private halves, needed to read what others send.
    var identityKeyPair: Data
    var signedPreKey: Data
    var lastResortKey: Data
    var preKeys: [Data]
    var postQuantumPreKeys: [Data]
    /// Replaced keys, kept for `keepRetired`. Optional so accounts saved before rotation existed still load.
    var retiredSignedKeys: [RetiredKey]? = nil
    var retiredLastResortKeys: [RetiredKey]? = nil
    /// When the signed and last-resort keys were last made. Nil on older accounts, which are due at once.
    var keysRotatedAt: Date? = nil

    /// The signed and last-resort keys are replaced this often, so a key that leaks stops helping soon.
    static let rotateEvery: TimeInterval = 14 * 24 * 60 * 60
    /// Replaced keys are kept this long, longer than a message waits on the server.
    static let keepRetired: TimeInterval = 60 * 24 * 60 * 60

    static let oneTimeKeyCount = 20

    /// A batch of one-time keys: the public halves to upload, and the private records to keep.
    struct KeyBatch {
        var classic: [(upload: UploadKey, record: Data)]
        var postQuantum: [(upload: UploadKey, record: Data)]
    }

    private static func makePostQuantumKey(identity: IdentityKeyPair, id: UInt32,
                                           now: UInt64) throws -> (upload: UploadKey, record: Data) {
        let pair = KEMKeyPair.generate()
        let publicKey = pair.publicKey.serialize()
        let signature = identity.privateKey.generateSignature(message: publicKey)
        let record = try KyberPreKeyRecord(id: id, timestamp: now, keyPair: pair, signature: signature)
        return (UploadKey(keyId: id, publicKey: publicKey, signature: signature), record.serialize())
    }

    /// `count` of each kind, numbered from the given starting numbers.
    static func makeOneTimeKeys(identity: IdentityKeyPair, classicStart: UInt32, postQuantumStart: UInt32,
                                count: Int) throws -> KeyBatch {
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        let postQuantum = try (0..<UInt32(count)).map {
            try makePostQuantumKey(identity: identity, id: postQuantumStart + $0, now: now)
        }
        let classic = try (0..<UInt32(count)).map { offset -> (upload: UploadKey, record: Data) in
            let id = classicStart + offset
            let privateKey = PrivateKey.generate()
            let record = try PreKeyRecord(id: id, publicKey: privateKey.publicKey, privateKey: privateKey)
            return (UploadKey(keyId: id, publicKey: privateKey.publicKey.serialize()), record.serialize())
        }
        return KeyBatch(classic: classic, postQuantum: postQuantum)
    }

    /// A new account has a new identity. A restored one keeps its own, so contacts see no change.
    static func generate(identity existing: IdentityKeyPair? = nil) throws -> DeviceAccount {
        let identity = existing ?? IdentityKeyPair.generate()
        let now = UInt64(Date().timeIntervalSince1970 * 1000)

        let signedPrivate = PrivateKey.generate()
        let signedPublic = signedPrivate.publicKey.serialize()
        let signedSignature = identity.privateKey.generateSignature(message: signedPublic)
        let signedRecord = try SignedPreKeyRecord(id: 1, timestamp: now, privateKey: signedPrivate,
                                                  signature: signedSignature)

        let lastResort = try makePostQuantumKey(identity: identity, id: 1, now: now)
        // Post-quantum one-time keys start after the last-resort key's number.
        let batch = try makeOneTimeKeys(identity: identity, classicStart: 1, postQuantumStart: 2, count: oneTimeKeyCount)

        let registration = Registration(
            identityKey: identity.publicKey.serialize(),
            deliveryKey: randomBytes(16),
            deviceSecret: randomBytes(32),
            registrationId: UInt32.random(in: 1...16383),
            signedKey: UploadKey(keyId: 1, publicKey: signedPublic, signature: signedSignature),
            lastResortKey: lastResort.upload,
            oneTimeKeys: batch.classic.map(\.upload),
            postQuantumKeys: batch.postQuantum.map(\.upload))

        return DeviceAccount(accountID: nil, registration: registration,
                             identityKeyPair: identity.serialize(),
                             signedPreKey: signedRecord.serialize(),
                             lastResortKey: lastResort.record,
                             preKeys: batch.classic.map(\.record),
                             postQuantumPreKeys: batch.postQuantum.map(\.record),
                             keysRotatedAt: Date())
    }

    /// A new device for an account that already exists. It keeps the account's identity key and delivery key (they belong to
    /// the account), and makes keys of its own, which no other device ever sees.
    static func generateLinked(accountID: String, identityKeyPair: Data, deliveryKey: Data) throws -> DeviceAccount {
        var account = try generate(identity: try IdentityKeyPair(bytes: identityKeyPair))
        account.accountID = accountID
        account.registration.deliveryKey = deliveryKey
        return account
    }

    func rotationDue(now: Date = Date()) -> Bool {
        guard let made = keysRotatedAt else { return true }
        return now.timeIntervalSince(made) >= Self.rotateEvery
    }

    /// Makes a new signed key and a new last-resort key. The old ones are kept, still able to read
    /// what was sent to them, until `keepRetired` has passed. Returns the public halves, for the server.
    /// Numbers only go up, and are never one that was ever used, so a number is never taken for another key.
    mutating func rotateSignedKeys(now: Date = Date(), usedPostQuantum: Set<UInt32> = [])
        throws -> (signed: UploadKey, lastResort: UploadKey) {
        let identity = try IdentityKeyPair(bytes: identityKeyPair)
        let stamp = UInt64(now.timeIntervalSince1970 * 1000)

        // Forget what is too old, then retire what is current.
        let cutoff = now.addingTimeInterval(-Self.keepRetired)
        var retiredSigned = (retiredSignedKeys ?? []).filter { $0.retiredAt > cutoff }
        var retiredLastResort = (retiredLastResortKeys ?? []).filter { $0.retiredAt > cutoff }
        let oldSigned = try SignedPreKeyRecord(bytes: signedPreKey)
        let oldLastResort = try KyberPreKeyRecord(bytes: lastResortKey)
        retiredSigned.append(RetiredKey(record: signedPreKey, retiredAt: now))
        retiredLastResort.append(RetiredKey(record: lastResortKey, retiredAt: now))

        let signedIDs = try retiredSigned.map { try SignedPreKeyRecord(bytes: $0.record).id } + [oldSigned.id]
        let newSignedID = signedIDs.max()! + 1
        let signedPrivate = PrivateKey.generate()
        let signedPublic = signedPrivate.publicKey.serialize()
        let signedSignature = identity.privateKey.generateSignature(message: signedPublic)
        let signedRecord = try SignedPreKeyRecord(id: newSignedID, timestamp: stamp, privateKey: signedPrivate,
                                                  signature: signedSignature)

        let postQuantumIDs = try postQuantumPreKeys.map { try KyberPreKeyRecord(bytes: $0).id }
            + retiredLastResort.map { try KyberPreKeyRecord(bytes: $0.record).id }
            + [oldLastResort.id] + Array(usedPostQuantum)
        let lastResort = try Self.makePostQuantumKey(identity: identity, id: postQuantumIDs.max()! + 1, now: stamp)

        signedPreKey = signedRecord.serialize()
        lastResortKey = lastResort.record
        retiredSignedKeys = retiredSigned
        retiredLastResortKeys = retiredLastResort
        keysRotatedAt = now
        registration.signedKey = UploadKey(keyId: newSignedID, publicKey: signedPublic, signature: signedSignature)
        registration.lastResortKey = lastResort.upload
        return (registration.signedKey, lastResort.upload)
    }

    /// Adds a fresh batch of one-time keys. Keys that have been used can't be used again, so they are no
    /// longer kept, but their numbers are never given out twice: a repeated number would be taken for a used key.
    /// Returns the public halves, for the server.
    mutating func addOneTimeKeys(count: Int, used: (classic: Set<UInt32>, postQuantum: Set<UInt32>)) throws
        -> (classic: [UploadKey], postQuantum: [UploadKey]) {
        let identity = try IdentityKeyPair(bytes: identityKeyPair)
        let classicRecords = try preKeys.map { try PreKeyRecord(bytes: $0) }
        let postQuantumRecords = try postQuantumPreKeys.map { try KyberPreKeyRecord(bytes: $0) }
        let lastResortID = try KyberPreKeyRecord(bytes: lastResortKey).id

        let nextClassic = (classicRecords.map(\.id) + used.classic).max().map { $0 + 1 } ?? 1
        let nextPostQuantum = (postQuantumRecords.map(\.id) + used.postQuantum + [lastResortID]).max()! + 1
        let batch = try Self.makeOneTimeKeys(identity: identity, classicStart: nextClassic,
                                             postQuantumStart: nextPostQuantum, count: count)

        preKeys = zip(preKeys, classicRecords).filter { !used.classic.contains($0.1.id) }.map(\.0)
            + batch.classic.map(\.record)
        postQuantumPreKeys = zip(postQuantumPreKeys, postQuantumRecords).filter { !used.postQuantum.contains($0.1.id) }
            .map(\.0) + batch.postQuantum.map(\.record)
        return (batch.classic.map(\.upload), batch.postQuantum.map(\.upload))
    }

    /// `SystemRandomNumberGenerator` is cryptographically secure on Apple platforms.
    private static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}

/// Where the account is kept.
protocol SecretStore {
    func load() throws -> Data?
    func save(_ data: Data) throws
    func delete() throws
}

/// Stays on this device: not in backups, not synced.
struct KeychainStore: SecretStore {
    var service = "com.wiredog.messenger.account"

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "device"]
    }

    func load() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        var result: AnyObject?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AccountError.keychain(status) }
        return result as? Data
    }

    func save(_ data: Data) throws {
        let values: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AccountError.keychain(status) }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AccountError.keychain(status) }
    }
}
