import CryptoKit
import LibSignalClient
import XCTest
@testable import WireDogMessenger

/// One identity key per account, never replaced: what the server hands out or delivers cannot add a device with a key of
/// its own, a first message is not read twice, and the public key list behaves. No server needed.
final class IdentityPinningTests: XCTestCase {
    private let testKey = PrivateKey.generate()

    override func setUp() { TransparencyTrust.override = testKey.publicKey }
    override func tearDown() { TransparencyTrust.override = nil; TransparencyTrust.serverOverride = nil }

    private final class Person {
        let id = UUID().uuidString.lowercased()
        let account: DeviceAccount
        var saved = ProtocolSnapshot()
        init(_ account: DeviceAccount = try! DeviceAccount.generate()) { self.account = account }
        func crypto(_ snapshot: ProtocolSnapshot? = nil) throws -> MessageCrypto {
            try MessageCrypto(account: account, accountID: id, snapshot: snapshot ?? saved) { self.saved = $0 }
        }
    }

    private func key(_ u: UploadKey) -> KeyBundle.Key { KeyBundle.Key(keyId: u.keyId, publicKey: u.publicKey, signature: u.signature) }
    private func entry(_ a: DeviceAccount, _ number: UInt32, oneTime: Bool = true) -> KeyBundle.Device {
        let r = a.registration
        return KeyBundle.Device(deviceNumber: number, registrationId: r.registrationId, signedKey: key(r.signedKey),
                                postQuantumKey: oneTime ? key(r.postQuantumKeys[0]) : key(r.lastResortKey), oneTimeKey: oneTime ? key(r.oneTimeKeys[0]) : nil)
    }
    private func bundle(_ identity: DeviceAccount, _ devices: [KeyBundle.Device]) -> KeyBundle {
        KeyBundle(identityKey: identity.registration.identityKey, devices: devices)
    }
    private func stranger(device: Int = 2) throws -> DeviceAccount {
        var account = try DeviceAccount.generate()
        account.deviceNumber = device
        return account
    }
    /// The parts that a refused bundle or message must leave exactly as they were.
    private func held(_ s: ProtocolSnapshot) -> [String] {
        [s.sessions.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.base64EncodedString())" }.joined(),
         s.identities.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.base64EncodedString())" }.joined(),
         s.knownDevices.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.map(\.deviceNumber))" }.joined()]
    }

    // MARK: A device with a key of its own

    func testADeviceWithAnotherKeyIsNotAddedToAContact() throws {
        let alice = Person(), bob = Person(), evil = try stranger()
        let crypto = try alice.crypto()
        try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1)]))
        let before = held(alice.saved), number = try XCTUnwrap(crypto.safetyNumber(with: bob.id)).digits
        XCTAssertThrowsError(try crypto.startSessions(with: bob.id, from: bundle(evil, [entry(bob.account, 1), entry(evil, 2)])))
        XCTAssertEqual(held(alice.saved), before)
        XCTAssertFalse(crypto.hasUsableSession(with: bob.id, device: 2))
        XCTAssertTrue(crypto.identityChanged(for: bob.id), "And it says so")
        XCTAssertEqual(crypto.safetyNumber(with: bob.id)?.digits, number)
        // The same key named, but the extra device signed by another: the signature fails and nothing changes.
        XCTAssertThrowsError(try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1), entry(evil, 2)])))
        XCTAssertEqual(held(alice.saved), before)
    }

    func testAMadeUpDeviceCannotWriteAsAContact() throws {
        let alice = Person(), bob = Person(), evil = try stranger()
        let crypto = try alice.crypto()
        try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1)]))
        let before = held(alice.saved)
        let other = try MessageCrypto(account: evil, accountID: bob.id, snapshot: ProtocolSnapshot()) { _ in }
        try other.startSessions(with: alice.id, from: bundle(alice.account, [entry(alice.account, 1)]))
        let message = try other.encrypt(Data("it's me, bob".utf8), to: alice.id, device: 1)
        XCTAssertThrowsError(try crypto.decrypt(type: message.type, body: message.body, from: bob.id, device: 2))
        XCTAssertEqual(held(alice.saved), before)
        XCTAssertTrue(crypto.identityChanged(for: bob.id))
    }

    /// Our own account is compared with this device's key, even when no other device was ever linked.
    func testAMadeUpDeviceOnOurOwnAccountIsRefusedBothWays() throws {
        let me = Person(), evil = try stranger()
        let crypto = try me.crypto()
        XCTAssertThrowsError(try crypto.startSessions(with: me.id, from: bundle(evil, [entry(evil, 2)]), skipping: 1))
        XCTAssertFalse(crypto.hasUsableSession(with: me.id, device: 2), "Nothing we send is copied to it")

        // (Built under another name, so its own check does not stop it from writing to us.)
        let other = try MessageCrypto(account: evil, accountID: UUID().uuidString.lowercased(), snapshot: ProtocolSnapshot()) { _ in }
        try other.startSessions(with: me.id, from: bundle(me.account, [entry(me.account, 1)]))
        let message = try other.encrypt(Data("from your iPad".utf8), to: me.id, device: 1)
        XCTAssertThrowsError(try crypto.decrypt(type: message.type, body: message.body, from: me.id, device: 2))
        XCTAssertTrue(me.saved.sessions.isEmpty)
        XCTAssertNil(me.saved.identities[me.id], "Our own key is never a saved one")
    }

    func testARealSecondDeviceIsAcceptedWithoutAWarning() throws {
        let alice = Person(), bob = Person()
        var tablet = try DeviceAccount.generateLinked(accountID: bob.id, identityKeyPair: bob.account.identityKeyPair, deliveryKey: Data(repeating: 1, count: 16))
        tablet.deviceNumber = 2
        let crypto = try alice.crypto()
        try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1)]))
        try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1), entry(tablet, 2)]))
        XCTAssertTrue(crypto.hasUsableSession(with: bob.id, device: 2))
        XCTAssertFalse(crypto.identityChanged(for: bob.id))
        XCTAssertEqual(alice.saved.identities.keys.sorted(), [bob.id], "One key for the account")
    }

    func testTheRightKeyWithAWrongSignatureLeavesEverythingAsItWas() throws {
        let alice = Person(), bob = Person(), evil = try stranger(device: 1)
        let crypto = try alice.crypto()
        XCTAssertThrowsError(try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1), entry(evil, 2)])))
        XCTAssertTrue(alice.saved.sessions.isEmpty, "The first device's session is undone too")
        XCTAssertNil(alice.saved.identities[bob.id])
    }

    // MARK: Saved data from before

    private func old(_ identities: [String: Data], sessions: [String] = []) -> ProtocolSnapshot {
        var s = ProtocolSnapshot()
        s.identities = identities
        for name in sessions { s.sessions[name] = Data([1]) }
        return s
    }

    func testSavedKeysMoveToOnePerAccount() throws {
        let me = Person(), k1 = Data([5, 1]), k2 = Data([5, 2])
        var start = old(["same.1": k1, "same.2": k1, "split.1": k1, "split.2": k2, "nomain.2": k2, "\(me.id).2": k2],
                        sessions: ["same.1", "same.2", "split.1", "split.2", "nomain.2"])
        start.knownDevices = ["split": [DeviceInfo(deviceNumber: 1, registrationId: 1)], "same": [DeviceInfo(deviceNumber: 1, registrationId: 1)]]
        _ = try me.crypto(start)
        let once = me.saved
        XCTAssertEqual(once.identities, ["same": k1, "split": k1])
        XCTAssertEqual(once.sessions.keys.sorted(), ["same.1", "same.2"], "Sessions made with another key, or with no main device, are dropped")
        XCTAssertNil(once.knownDevices["split"])
        XCTAssertNotNil(once.knownDevices["same"])
        XCTAssertEqual(once.keyNotices, ["split"], "Only two different keys are worth a warning")
        _ = try me.crypto()
        XCTAssertEqual(held(me.saved), held(once), "Running it again changes nothing")
    }

    func testWhatIsSentToAnotherDeviceStillCarriesTheOlderNames() throws {
        var s = old(["bob": Data([5, 1])])
        s.knownDevices["bob"] = [DeviceInfo(deviceNumber: 3, registrationId: 1)]
        let sent = ServerMessenger.withDeviceNames(s)
        XCTAssertEqual(Set(sent.identities.keys), ["bob", "bob.1", "bob.3"])
        let me = Person()
        _ = try me.crypto(sent)
        XCTAssertEqual(me.saved.identities, ["bob": Data([5, 1])])
        XCTAssertNil(me.saved.keyNotices)
    }

    // MARK: Forgetting a key

    func testOnlyDeletingAndAddingAgainForgetsAKeyThatWasNeverConfirmed() throws {
        let alice = Person(), bob = Person(), newBob = try stranger(device: 1)
        let crypto = try alice.crypto()
        let real = bundle(bob.account, [entry(bob.account, 1)]), other = bundle(newBob, [entry(newBob, 1)])
        try crypto.startSessions(with: bob.id, from: real)
        crypto.startFreshIfDeleted(bob.id)
        XCTAssertThrowsError(try crypto.startSessions(with: bob.id, from: other), "Adding without deleting changes nothing")
        crypto.noteChatDeleted(bob.id)
        XCTAssertThrowsError(try crypto.startSessions(with: bob.id, from: other), "Deleting alone changes nothing")
        crypto.startFreshIfDeleted(bob.id)
        XCTAssertNoThrow(try crypto.startSessions(with: bob.id, from: other))
    }

    func testAConfirmedKeyIsNeverForgotten() throws {
        for byHand in [true, false] {
            let alice = Person(), bob = Person(), newBob = try stranger(device: 1)
            let crypto = try alice.crypto()
            try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1)]))
            if byHand { crypto.setVerifiedByHand(true, for: bob.id) }
            else { crypto.updateTransparency { $0.verified[bob.id] = 1 } }
            crypto.noteChatDeleted(bob.id)
            crypto.startFreshIfDeleted(bob.id)
            XCTAssertThrowsError(try crypto.startSessions(with: bob.id, from: bundle(newBob, [entry(newBob, 1)])), byHand ? "by hand" : "by the list")
        }
    }

    func testAMarkNeedsASavedKeyAndVouchesOnlyForThatKey() throws {
        let alice = Person(), bob = Person()
        let crypto = try alice.crypto()
        XCTAssertFalse(crypto.setVerifiedByHand(true, for: bob.id), "Nothing to compare")
        XCTAssertNil(alice.saved.verifiedKeys)
        try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1)]))
        XCTAssertFalse(crypto.adoptEarlierVerification(of: bob.id), "A key first seen since is not marked from before")
        XCTAssertTrue(crypto.setVerifiedByHand(true, for: bob.id))
        XCTAssertTrue(crypto.isVerifiedByHand(bob.id))
        var other = crypto.snapshot
        other.identities[bob.id] = try DeviceAccount.generate().registration.identityKey
        crypto.snapshot = other
        XCTAssertFalse(crypto.isVerifiedByHand(bob.id), "The mark was for the other key")
    }

    // MARK: First messages read twice

    func testAFirstMessageIsNotReadAgainAndTheSessionKeepsWorking() throws {
        let alice = Person(), bob = Person()
        let a = try alice.crypto(), b = try bob.crypto()
        try a.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1, oneTime: false)]))
        let first = try a.encrypt(Data("once".utf8), to: bob.id, device: 1)
        let second = try a.encrypt(Data("sent before any reply".utf8), to: bob.id, device: 1)
        XCTAssertEqual(try b.decrypt(type: first.type, body: first.body, from: alice.id, device: 1), Data("once".utf8))
        XCTAssertThrowsError(try b.decrypt(type: first.type, body: first.body, from: alice.id, device: 1))

        b.resetSession(with: alice.id)
        XCTAssertThrowsError(try b.decrypt(type: first.type, body: first.body, from: alice.id, device: 1)) { error in
            guard case MessageCrypto.Repeat.alreadyRead = error else { return XCTFail("A replay: \(error)") }
        }
        XCTAssertThrowsError(try b.decrypt(type: second.type, body: second.body, from: alice.id, device: 1)) { error in
            guard case MessageCrypto.Repeat.refused = error else { return XCTFail("Never read, so ask again: \(error)") }
        }
        XCTAssertNil(bob.saved.sessions["\(alice.id).1"], "Neither started a session")

    }

    func testAReplayShowsNothingAndLeavesTheSessionWorking() throws {
        let alice = Person(), bob = Person()
        let a = try alice.crypto(), b = try bob.crypto()
        try a.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1, oneTime: false)]))
        let first = try a.encrypt(Data("once".utf8), to: bob.id, device: 1)
        _ = try b.decrypt(type: first.type, body: first.body, from: alice.id, device: 1)
        let reply = try b.encrypt(Data("hi".utf8), to: alice.id, device: 1)
        _ = try a.decrypt(type: reply.type, body: reply.body, from: bob.id, device: 1)
        let before = held(bob.saved)
        XCTAssertThrowsError(try b.decrypt(type: first.type, body: first.body, from: alice.id, device: 1))
        XCTAssertEqual(held(bob.saved), before)
        let next = try a.encrypt(Data("still works".utf8), to: bob.id, device: 1)
        XCTAssertEqual(try b.decrypt(type: next.type, body: next.body, from: alice.id, device: 1), Data("still works".utf8))
    }

    func testASenderIsAskedAgainAtMostOnceAnHour() throws {
        let crypto = try Person().crypto()
        let start = Date()
        XCTAssertTrue(crypto.mayAskAgain("bob", now: start))
        XCTAssertFalse(crypto.mayAskAgain("bob", now: start.addingTimeInterval(3_599)))
        XCTAssertTrue(crypto.mayAskAgain("carol", now: start))
        XCTAssertTrue(crypto.mayAskAgain("bob", now: start.addingTimeInterval(3_601)))
    }

    func testReplacedKeysAreKeptSixtyDays() throws {
        var account = try DeviceAccount.generate()
        let start = Date()
        _ = try account.rotateSignedKeys(now: start)
        _ = try account.rotateSignedKeys(now: start.addingTimeInterval(59 * 86_400))
        XCTAssertEqual(account.retiredSignedKeys?.count, 2)
        _ = try account.rotateSignedKeys(now: start.addingTimeInterval(61 * 86_400))
        XCTAssertEqual(account.retiredSignedKeys?.count, 2, "The first one is gone")
    }

    // MARK: Which key a build uses

    func testProdAndUnknownAddressesAlwaysHaveAKeyAndOnlyIntMayNot() throws {
        for address in ["https://wpmconnect.wiredogvpn.com", "http://127.0.0.1:3999", "https://somewhere.example", nil] {
            let url = address.flatMap(URL.init(string:))
            XCTAssertEqual(TransparencyTrust.keyText(for: url), TransparencyTrust.prodKey)
            XCTAssertNotNil(TransparencyTrust.decode(TransparencyTrust.keyText(for: url)), "The prod key is missing or can't be read")
        }
        let int = URL(string: "https://intwpmconnect.wiredogvpn.com")
        XCTAssertEqual(TransparencyTrust.keyText(for: int), TransparencyTrust.intKey)
        if !TransparencyTrust.intKey.isEmpty { XCTAssertNotNil(TransparencyTrust.decode(TransparencyTrust.intKey), "The int key can't be read") }
    }

    func testWithNoKeyNothingIsCheckedWarnedOrShown() throws {
        try XCTSkipUnless(TransparencyTrust.intKey.isEmpty, "int has a key now")
        TransparencyTrust.override = nil
        TransparencyTrust.serverOverride = URL(string: "https://intwpmconnect.wiredogvpn.com")
        let alice = Person(), bob = Person()
        let crypto = try alice.crypto()
        try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1)]))
        crypto.awaitKeyCheck(of: bob.id, now: .distantPast)
        XCTAssertNil(crypto.noteTransparency(proof(for: bob), from: bob.id))
        XCTAssertFalse(crypto.keyCheckLine(for: bob.id))
        XCTAssertNil(alice.saved.transparency)
    }

    // MARK: The list

    /// A genuine one-entry list for this person, signed with the test key.
    private func proof(for person: Person, identity: Data? = nil) -> TransparencyProof {
        let label = TransparencyCheck.label(for: person.id)
        var leaf = Data([0]); leaf.append(label); leaf.append(TransparencyCheck.value(for: identity ?? person.account.registration.identityKey))
        var head = TransparencyHead(epoch: 1, size: 1, root: Data(SHA256.hash(data: leaf)), previousRoot: Data(repeating: 0, count: 32), signature: Data())
        head.signature = Data(testKey.generateSignature(message: head.message))
        return TransparencyProof(head: head, siblings: [])
    }

    func testAValidProofForADifferentKeyIsAMismatchAndTheSavedKeyStays() throws {
        let alice = Person(), bob = Person(), other = try stranger(device: 1)
        let crypto = try alice.crypto()
        try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1)]))
        let saved = alice.saved.identities[bob.id]
        XCTAssertEqual(crypto.noteTransparency(proof(for: bob, identity: other.registration.identityKey), from: bob.id), .mismatch)
        XCTAssertEqual(alice.saved.identities[bob.id], saved)
        XCTAssertEqual(alice.saved.transparency?.status(for: bob.id), .mismatch)
        crypto.updateTransparency { $0.alerts = [] }
        XCTAssertEqual(alice.saved.transparency?.status(for: bob.id), .mismatch, "Dismissing the warning does not clear it")
        XCTAssertEqual(crypto.noteTransparency(proof(for: bob), from: bob.id), .verified(epoch: 1))
        XCTAssertEqual(alice.saved.transparency?.status(for: bob.id), .verified(epoch: 1))
    }

    func testTheLineComesAfterADayOnceAndClears() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func waiting() throws -> (Person, Person, MessageCrypto) {
            let alice = Person(), bob = Person()
            let crypto = try alice.crypto()
            try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1)]))
            crypto.awaitKeyCheck(of: bob.id, now: start)
            XCTAssertFalse(crypto.keyCheckLine(for: bob.id, now: start.addingTimeInterval(86_000)))
            XCTAssertTrue(crypto.keyCheckLine(for: bob.id, now: start.addingTimeInterval(86_401)))
            XCTAssertEqual(alice.saved.transparency?.status(for: bob.id) ?? .unverified, .unverified, "Not yet, whatever the server says")
            return (alice, bob, crypto)
        }
        var (alice, bob, crypto) = try waiting()
        crypto.updateTransparency { $0.waiting?[bob.id]?.dismissed = true }
        XCTAssertFalse(crypto.keyCheckLine(for: bob.id, now: start.addingTimeInterval(90_000)), "Not now")
        (alice, bob, crypto) = try waiting()
        crypto.setVerifiedByHand(true, for: bob.id)
        XCTAssertFalse(crypto.keyCheckLine(for: bob.id, now: start.addingTimeInterval(90_000)))
        (alice, bob, crypto) = try waiting()
        _ = crypto.noteTransparency(proof(for: bob), from: bob.id)
        XCTAssertFalse(crypto.keyCheckLine(for: bob.id, now: start.addingTimeInterval(90_000)))
        _ = alice
    }

    func testAKeyKnownFromBeforeIsNeverAskedAbout() throws {
        let alice = Person(), bob = Person()
        var start = ProtocolSnapshot()
        start.identities = [bob.id: bob.account.registration.identityKey]
        let crypto = try alice.crypto(start)
        try crypto.startSessions(with: bob.id, from: bundle(bob.account, [entry(bob.account, 1)]))
        crypto.awaitKeyCheck(of: bob.id)
        XCTAssertNil(alice.saved.transparency?.waiting?[bob.id])
    }

    func testAskingAgainIsSpreadOutAndAFewAtATime() throws {
        let crypto = try Person().crypto()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        crypto.updateTransparency { state in
            state.waiting = Dictionary(uniqueKeysWithValues: (0..<12).map { ("c\($0)", .init(since: start, next: start.addingTimeInterval(Double($0)))) })
        }
        let now = start.addingTimeInterval(100)
        XCTAssertEqual(crypto.dueKeyChecks(now: now).count, TransparencyState.roundLimit)
        XCTAssertEqual(crypto.dueKeyChecks(now: now).count, TransparencyState.roundLimit)
        XCTAssertEqual(crypto.dueKeyChecks(now: now).count, 2)
        XCTAssertTrue(crypto.dueKeyChecks(now: now).isEmpty)
        for tries in 0...2 {
            let base: TimeInterval = [600, 3_600, 86_400][tries]
            let delays = (0..<20).map { _ in TransparencyState.delay(after: tries) }
            XCTAssertTrue(delays.allSatisfy { $0 >= base && $0 <= base * 1.5 })
            XCTAssertGreaterThan(Set(delays).count, 1)
        }
    }

    // MARK: The recovery record

    private func content(_ contacts: [AccountRecord.Contact]) -> AccountRecord.Content {
        AccountRecord.Content(displayName: "Me", handle: "me.bcdf1234", contacts: contacts,
            settings: AccountRecord.Settings(readReceipts: true, typingIndicators: true, defaultTimer: "off",
                                             hideInSwitcher: false, appLock: false, maximumPrivacy: false))
    }

    func testTheRecordKeepsContactsKeysAndStillSavesWhenTooBig() throws {
        let recovery = RecoveryKey.generate()
        func people(_ n: Int) -> [AccountRecord.Contact] {
            (0..<n).map { _ in AccountRecord.Contact(accountID: UUID().uuidString.lowercased(), name: "Some Person", nickname: nil, tone: .amber, age: .overAYear,
                                                    identityKey: Data((0..<33).map { _ in UInt8.random(in: 0...255) })) }
        }
        func opened(_ sealed: Data) throws -> AccountRecord { try JSONDecoder().decode(AccountRecord.self, from: try recovery.open(sealed)) }
        let few = people(3)
        let small = try ServerRecovery.sealedRecord(recovery, accountID: "me", identityKeyPair: Data([1]), content: content(few))
        XCTAssertEqual(try opened(small).content.contacts.map(\.identityKey), few.map(\.identityKey))
        // Room for them without their keys, not with them.
        let many = people(800)
        let big = try ServerRecovery.sealedRecord(recovery, accountID: "me", identityKeyPair: Data([1]), content: content(many))
        XCTAssertLessThanOrEqual(big.count, ServerRecovery.maxRecordBytes)
        XCTAssertEqual(try opened(big).content.contacts.count, 800)
        XCTAssertTrue(try opened(big).content.contacts.allSatisfy { $0.identityKey == nil })
    }

    func testARecordFromBeforeStillOpens() throws {
        let written = try JSONEncoder().encode(AccountRecord.Contact(accountID: "a", name: "N", nickname: nil, tone: .amber, age: .overAYear))
        XCTAssertNil(try JSONDecoder().decode(AccountRecord.Contact.self, from: written).identityKey)
    }
}
