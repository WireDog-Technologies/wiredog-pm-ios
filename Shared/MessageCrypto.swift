import CryptoKit
import Foundation
import LibSignalClient

/// A person's public keys, as the server hands them out.
struct KeyBundle: Decodable {
    struct Key: Decodable {
        var keyId: UInt32
        var publicKey: Data
        var signature: Data?
    }

    struct Device: Decodable {
        var deviceNumber: UInt32
        var registrationId: UInt32
        var signedKey: Key
        var postQuantumKey: Key
        var oneTimeKey: Key?
    }

    var identityKey: Data
    var devices: [Device]
    /// What the public key list says about this account, or that it is too new to be in it yet.
    var transparency: TransparencyBundle?
}

struct TransparencyBundle: Decodable {
    var head: TransparencyHead?
    var siblings: [Data]?
    var pending: Bool?
}

/// The number two people compare to be sure nobody sits between them.
struct SafetyNumber {
    let fingerprint: Fingerprint

    /// Twelve groups of five digits.
    var digits: [String] {
        let all = fingerprint.displayable.formatted.filter(\.isNumber)
        return stride(from: 0, to: all.count, by: 5).map { start in
            let from = all.index(all.startIndex, offsetBy: start)
            let to = all.index(from, offsetBy: 5, limitedBy: all.endIndex) ?? all.endIndex
            return String(all[from..<to])
        }
    }

    /// What goes in the QR code the other phone scans.
    var qrPayload: String { fingerprint.scannable.encoding.base64EncodedString() }

    /// True if a scanned code is the other phone's view of the same pair of keys.
    func matches(_ scanned: String) -> Bool {
        guard let data = Data(base64Encoded: scanned) else { return false }
        return (try? fingerprint.scannable.compare(againstEncoding: data)) ?? false
    }
}

/// Starts sessions, encrypts and decrypts, using the encryption library.
final class MessageCrypto {
    private let store: ProtocolStore
    private let me: ProtocolAddress
    private let myID: String
    private let context = NullContext()

    /// A first message that is not read again.
    enum Repeat: Error {
        /// These exact bytes were read before: nothing to show and nothing to ask for.
        case alreadyRead
        /// A different message made with a first-message key already seen: the sender is asked to send it again.
        case refused
    }

    var snapshot: ProtocolSnapshot {
        get { store.snapshot }
        set { store.snapshot = newValue }
    }

    init(account: DeviceAccount, accountID: String, snapshot: ProtocolSnapshot,
         save: @escaping (ProtocolSnapshot) -> Void) throws {
        store = try ProtocolStore(account: account, accountID: accountID, snapshot: snapshot, save: save)
        me = try ProtocolAddress(name: accountID, deviceId: UInt32(account.device))
        myID = accountID
    }

    // MARK: Sealed sender

    /// What was inside a sealed message, once the outer layer is opened and the sender's certificate checked.
    struct Opened {
        var sender: String
        var device: UInt32
        var type: UInt8
        var body: Data
        /// The identity key the certificate says the sender has.
        var senderKey: Data
    }

    enum SealedSenderError: Error {
        case badCertificate
        case senderMismatch
    }

    /// Encrypts for one device and seals the sender's certificate inside, so only they learn who it is from.
    func sealedEncrypt(_ plaintext: Data, to accountID: String, device: UInt32,
                       certificate: SenderCertificate) throws -> Data {
        let address = try ProtocolAddress(name: accountID, deviceId: device)
        let message = try signalEncrypt(message: plaintext, for: address, localAddress: me,
                                        sessionStore: store, identityStore: store, context: context)
        let content = try UnidentifiedSenderMessageContent(message, from: certificate, contentHint: .default,
                                                           groupId: Data())
        return try sealedSenderEncrypt(content, for: address, identityStore: store, context: context)
    }

    /// Opens the outer layer and checks that the server's trust root vouches for the sender's certificate.
    func openSealed(_ data: Data, trustRoot: PublicKey, now: UInt64) throws -> Opened {
        let content = try UnidentifiedSenderMessageContent(message: data, identityStore: store, context: context)
        let certificate = content.senderCertificate
        guard certificate.validate(trustRoot: trustRoot, time: now) else { throw SealedSenderError.badCertificate }
        return Opened(sender: certificate.senderUuid.lowercased(), device: certificate.deviceId,
                      type: content.messageType.rawValue, body: content.contents,
                      senderKey: certificate.publicKey.serialize())
    }

    /// Before the inside is decrypted: it must come from the key the certificate names. Otherwise someone
    /// could put another person's certificate on their own message, and have it read as theirs.
    /// A first message carries the sender's key in the clear; a later one is checked against the key we know.
    func verify(_ opened: Opened) throws {
        let claimed: Data
        switch CiphertextMessage.MessageType(rawValue: opened.type) {
        case .preKey:
            claimed = try PreKeySignalMessage(bytes: opened.body).identityKey.serialize()
        case .whisper:
            guard let known = store.knownIdentity(of: opened.sender) else {
                throw SealedSenderError.senderMismatch
            }
            claimed = known
        default:
            throw SealedSenderError.senderMismatch
        }
        guard claimed == opened.senderKey else { throw SealedSenderError.senderMismatch }
    }

    // MARK: Delivery keys

    func deliveryKey(for accountID: String) -> Data? { snapshot.deliveryKeys?[accountID] }

    func setDeliveryKey(_ key: Data, for accountID: String) {
        guard snapshot.deliveryKeys?[accountID] != key else { return }
        var keys = snapshot.deliveryKeys ?? [:]
        keys[accountID] = key
        snapshot.deliveryKeys = keys
    }

    func forgetDeliveryKey(for accountID: String) {
        guard snapshot.deliveryKeys?[accountID] != nil else { return }
        snapshot.deliveryKeys?[accountID] = nil
    }

    // MARK: Safety numbers

    /// The number for a conversation. Both people get the same one, built from the two identity keys.
    /// Nil until we have seen their key, which is when the first message is sent or received.
    func safetyNumber(with accountID: String) -> SafetyNumber? {
        guard let remote = snapshot.identities[accountID],
              let remoteKey = try? IdentityKey(bytes: remote) else { return nil }
        let fingerprint = try? NumericFingerprintGenerator(iterations: 5200).create(
            version: 2, localIdentifier: Data(myID.utf8), localKey: store.localIdentity.publicKey,
            remoteIdentifier: Data(accountID.utf8), remoteKey: remoteKey.publicKey)
        return fingerprint.map(SafetyNumber.init)
    }

    /// A different identity key has been shown for this account, and refused.
    func identityChanged(for accountID: String) -> Bool {
        snapshot.pendingIdentities?[accountID] != nil
    }

    /// Forgets the conversation with this person but keeps their key, so the next message to them starts a new one with
    /// fresh keys. With no device given, all of theirs.
    func resetSession(with accountID: String, device: UInt32? = nil) {
        var next = snapshot
        if let device {
            next.sessions["\(accountID).\(device)"] = nil
        } else {
            next.sessions = next.sessions.filter { !$0.key.hasPrefix("\(accountID).") }
        }
        next.knownDevices[accountID] = nil
        snapshot = next
    }

    // MARK: Forgetting a key, only ever at the person's own request

    func isVerifiedByHand(_ accountID: String) -> Bool {
        guard let mark = snapshot.verifiedKeys?[accountID], let key = snapshot.identities[accountID] else { return false }
        return mark == Data(SHA256.hash(data: key))
    }

    /// Whether the public list stops sending to this account: it disagrees with the saved key, and the person has not
    /// compared that key themselves.
    func listBlocks(_ accountID: String) -> Bool {
        snapshot.identities[accountID] != nil && snapshot.transparency?.mismatched?.contains(accountID) == true
            && !isVerifiedByHand(accountID)
    }

    /// Confirmed by the public key list, or marked Verified by the person.
    func keyIsConfirmed(_ accountID: String) -> Bool {
        isVerifiedByHand(accountID) || snapshot.transparency?.verified[accountID] != nil
    }

    /// Marks the saved key as compared by the person, or takes that back. With no saved key there is nothing that was
    /// compared: nothing is recorded, and the answer says so.
    @discardableResult
    func setVerifiedByHand(_ verified: Bool, for accountID: String) -> Bool {
        var next = snapshot
        if verified {
            guard let key = next.identities[accountID] else { return false }
            var marks = next.verifiedKeys ?? [:]
            marks[accountID] = Data(SHA256.hash(data: key))
            next.verifiedKeys = marks
            next.deletedChats?.remove(accountID)
            next.transparency?.waiting?[accountID] = nil
        } else {
            next.verifiedKeys?[accountID] = nil
        }
        snapshot = next
        return true
    }

    /// For a contact shown as Verified from before marks were kept with keys. Only for a key this device already held
    /// then: one first seen since, or after a restore, was never compared.
    @discardableResult
    func adoptEarlierVerification(of accountID: String) -> Bool {
        if isVerifiedByHand(accountID) { return true }
        guard snapshot.newKeys?.contains(accountID) != true else { return false }
        return setVerifiedByHand(true, for: accountID)
    }

    /// The person deleted the chat with this account.
    func noteChatDeleted(_ accountID: String) {
        guard !keyIsConfirmed(accountID) else { return }
        snapshot.deletedChats = (snapshot.deletedChats ?? []).union([accountID])
    }

    /// The person is adding this account again. If they had deleted the chat and the key was never confirmed, everything
    /// held for the account goes, and the next key seen is the first.
    func startFreshIfDeleted(_ accountID: String) {
        guard snapshot.deletedChats?.contains(accountID) == true else { return }
        var next = snapshot
        next.deletedChats?.remove(accountID)
        if !keyIsConfirmed(accountID) {
            next.identities[accountID] = nil
            next.verifiedKeys?[accountID] = nil
            next.pendingIdentities?[accountID] = nil
            next.newKeys?.remove(accountID)
            next.sessions = next.sessions.filter { !$0.key.hasPrefix("\(accountID).") }
            next.knownDevices[accountID] = nil
            next.deliveryKeys?[accountID] = nil
            next.transparency?.waiting?[accountID] = nil
            next.transparency?.mismatched?.remove(accountID)
            next.transparency?.sentEpoch[accountID] = nil
            next.transparency?.sentAt?[accountID] = nil
            next.transparency?.alerts.removeAll { $0.accountID == accountID }
        }
        snapshot = next
    }

    // MARK: All or nothing

    /// Runs `body`; if it throws, keys and sessions are put back as they were. Warnings it raised are kept.
    func allOrNothing<T>(_ body: () throws -> T) throws -> T {
        let before = snapshot
        do {
            return try body()
        } catch {
            var back = before
            back.pendingIdentities = snapshot.pendingIdentities
            if let now = snapshot.transparency {
                var state = back.transparency ?? TransparencyState()
                state.alerts = now.alerts
                state.mismatched = now.mismatched
                back.transparency = state
            }
            snapshot = back
            throw error
        }
    }

    /// A session can exist and still be unusable: when both people start a conversation at the same
    /// moment the library archives one, and an unanswered first message goes stale after 30 days.
    /// Either way the answer is to fetch fresh keys and start again.
    func hasUsableSession(with accountID: String, device: UInt32) -> Bool {
        guard let data = snapshot.sessions["\(accountID).\(device)"],
              let record = try? SessionRecord(bytes: data) else { return false }
        return record.hasCurrentState(now: Date())
    }

    /// Sets up encryption with each of a person's devices from their published keys. A device we already have a working
    /// session with, and whose registration hasn't changed, is left alone (starting again would only replace a good
    /// session), and this phone's own device is never one to talk to.
    func startSessions(with accountID: String, from bundle: KeyBundle, keeping known: [DeviceInfo] = [], skipping own: UInt32? = nil) throws {
        try allOrNothing { try makeSessions(with: accountID, from: bundle, keeping: known, skipping: own) }
    }

    /// Refuses a bundle whose identity key is not the one this account must have, before anything is made from it.
    func checkIdentity(_ identity: Data, of accountID: String) throws {
        guard store.isTrusted(identity, for: accountID) else { throw SignalError.untrustedIdentity("a different identity key") }
    }

    private func makeSessions(with accountID: String, from bundle: KeyBundle, keeping known: [DeviceInfo], skipping own: UInt32?) throws {
        try checkIdentity(bundle.identityKey, of: accountID)
        let identity = try IdentityKey(bytes: bundle.identityKey)
        for device in bundle.devices {
            if device.deviceNumber == own { continue }
            if known.contains(where: { $0.deviceNumber == device.deviceNumber && $0.registrationId == device.registrationId }),
               hasUsableSession(with: accountID, device: device.deviceNumber) { continue }
            let signed = try PublicKey(device.signedKey.publicKey)
            let postQuantum = try KEMPublicKey(device.postQuantumKey.publicKey)
            let prekey: PreKeyBundle
            if let oneTime = device.oneTimeKey {
                prekey = try PreKeyBundle(
                    registrationId: device.registrationId, deviceId: device.deviceNumber,
                    prekeyId: oneTime.keyId, prekey: try PublicKey(oneTime.publicKey),
                    signedPrekeyId: device.signedKey.keyId, signedPrekey: signed,
                    signedPrekeySignature: device.signedKey.signature ?? Data(),
                    identity: identity,
                    kyberPrekeyId: device.postQuantumKey.keyId, kyberPrekey: postQuantum,
                    kyberPrekeySignature: device.postQuantumKey.signature ?? Data())
            } else {
                prekey = try PreKeyBundle(
                    registrationId: device.registrationId, deviceId: device.deviceNumber,
                    signedPrekeyId: device.signedKey.keyId, signedPrekey: signed,
                    signedPrekeySignature: device.signedKey.signature ?? Data(),
                    identity: identity,
                    kyberPrekeyId: device.postQuantumKey.keyId, kyberPrekey: postQuantum,
                    kyberPrekeySignature: device.postQuantumKey.signature ?? Data())
            }
            try processPreKeyBundle(prekey, for: ProtocolAddress(name: accountID, deviceId: device.deviceNumber),
                                    ourAddress: me, sessionStore: store, identityStore: store, context: context)
        }
    }

    func encrypt(_ plaintext: Data, to accountID: String, device: UInt32) throws -> (type: UInt8, body: Data) {
        let message = try signalEncrypt(message: plaintext,
                                        for: ProtocolAddress(name: accountID, deviceId: device),
                                        localAddress: me, sessionStore: store, identityStore: store,
                                        context: context)
        return (message.messageType.rawValue, message.serialize())
    }

    /// Reading a message is all or nothing too.
    func decrypt(type: UInt8, body: Data, from accountID: String, device: UInt32) throws -> Data {
        let first = CiphertextMessage.MessageType(rawValue: type) == .preKey
        let hash = first ? Data(SHA256.hash(data: body)) : nil
        store.refusedRepeat = false
        do {
            let plaintext = try allOrNothing { try read(type: type, body: body, from: accountID, device: device) }
            if let hash {
                let read = (snapshot.readFirstMessages ?? []) + [hash]
                snapshot.readFirstMessages = Array(read.suffix(ProtocolSnapshot.replayRecordLimit))
            }
            return plaintext
        } catch SignalError.duplicatedMessage(let detail) {
            throw SignalError.duplicatedMessage(detail)
        } catch {
            if let hash, snapshot.readFirstMessages?.contains(hash) == true { throw Repeat.alreadyRead }
            if store.refusedRepeat { throw Repeat.refused }
            throw error
        }
    }

    /// Whether this sender may be asked again now: at most once an hour.
    func mayAskAgain(_ accountID: String, now: Date = Date()) -> Bool {
        if let last = snapshot.askedAgain?[accountID], now.timeIntervalSince(last) < 3_600 { return false }
        var asked = (snapshot.askedAgain ?? [:]).filter { now.timeIntervalSince($0.value) < 3_600 }
        asked[accountID] = now
        snapshot.askedAgain = asked
        return true
    }

    private func read(type: UInt8, body: Data, from accountID: String, device: UInt32) throws -> Data {
        let address = try ProtocolAddress(name: accountID, deviceId: device)
        switch CiphertextMessage.MessageType(rawValue: type) {
        case .preKey:
            return try signalDecryptPreKey(message: PreKeySignalMessage(bytes: body), from: address,
                                           localAddress: me, sessionStore: store, identityStore: store,
                                           preKeyStore: store, signedPreKeyStore: store,
                                           kyberPreKeyStore: store, context: context)
        case .whisper:
            return try signalDecrypt(message: SignalMessage(bytes: body), from: address, to: me,
                                     sessionStore: store, identityStore: store, context: context)
        default:
            throw ProtocolStoreError.missingSession
        }
    }
}
