import LibSignalClient
import XCTest
@testable import WireDogMessenger

final class MessageCryptoTests: XCTestCase {
    private struct Person {
        var id = UUID().uuidString.lowercased()
        var account = try! DeviceAccount.generate()
        var saved = ProtocolSnapshot()

        /// What the server would hand out for this person's first device.
        func bundle(_ index: Int = 0) -> KeyBundle {
            let registration = account.registration
            func key(_ upload: UploadKey) -> KeyBundle.Key {
                KeyBundle.Key(keyId: upload.keyId, publicKey: upload.publicKey, signature: upload.signature)
            }
            return KeyBundle(identityKey: registration.identityKey, devices: [
                KeyBundle.Device(deviceNumber: 1, registrationId: registration.registrationId,
                                 signedKey: key(registration.signedKey),
                                 postQuantumKey: key(registration.postQuantumKeys[index]),
                                 oneTimeKey: key(registration.oneTimeKeys[index])),
            ])
        }

        func crypto(_ snapshot: ProtocolSnapshot = ProtocolSnapshot(), save: @escaping (ProtocolSnapshot) -> Void = { _ in }) throws -> MessageCrypto {
            try MessageCrypto(account: account, accountID: id, snapshot: snapshot, save: save)
        }
    }

    func testTwoPeopleCanTalkAndSurviveARestart() throws {
        var alice = Person()
        var bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        var bobCrypto = try bob.crypto { bob.saved = $0 }

        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let first = try aliceCrypto.encrypt(Data("hello".utf8), to: bob.id, device: 1)
        XCTAssertEqual(first.type, 3, "The first message carries the keys that start the session")
        XCTAssertEqual(try bobCrypto.decrypt(type: first.type, body: first.body, from: alice.id, device: 1),
                       Data("hello".utf8))

        // The keys Bob used are spent.
        XCTAssertEqual(bob.saved.usedPreKeys, [bob.account.registration.oneTimeKeys[0].keyId])
        XCTAssertEqual(bob.saved.usedPostQuantumKeys, [bob.account.registration.postQuantumKeys[0].keyId])

        let reply = try bobCrypto.encrypt(Data("hi back".utf8), to: alice.id, device: 1)
        XCTAssertEqual(try aliceCrypto.decrypt(type: reply.type, body: reply.body, from: bob.id, device: 1),
                       Data("hi back".utf8))

        // Bob's app is closed and reopened: he starts from what was saved.
        bobCrypto = try bob.crypto(bob.saved) { bob.saved = $0 }
        let later = try aliceCrypto.encrypt(Data("still there?".utf8), to: bob.id, device: 1)
        XCTAssertEqual(try bobCrypto.decrypt(type: later.type, body: later.body, from: alice.id, device: 1),
                       Data("still there?".utf8))
    }

    /// Either side can write first after the app has been closed and reopened.
    func testBothSidesCanSendAfterARestart() throws {
        var alice = Person()
        var bob = Person()
        var aliceCrypto = try alice.crypto { alice.saved = $0 }
        var bobCrypto = try bob.crypto { bob.saved = $0 }

        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let first = try aliceCrypto.encrypt(Data("one".utf8), to: bob.id, device: 1)
        _ = try bobCrypto.decrypt(type: first.type, body: first.body, from: alice.id, device: 1)
        let reply = try bobCrypto.encrypt(Data("two".utf8), to: alice.id, device: 1)
        _ = try aliceCrypto.decrypt(type: reply.type, body: reply.body, from: bob.id, device: 1)

        // Both apps are closed and opened again.
        aliceCrypto = try alice.crypto(alice.saved) { alice.saved = $0 }
        bobCrypto = try bob.crypto(bob.saved) { bob.saved = $0 }

        let fromAlice = try aliceCrypto.encrypt(Data("three".utf8), to: bob.id, device: 1)
        XCTAssertEqual(try bobCrypto.decrypt(type: fromAlice.type, body: fromAlice.body, from: alice.id, device: 1),
                       Data("three".utf8))
        let fromBob = try bobCrypto.encrypt(Data("four".utf8), to: alice.id, device: 1)
        XCTAssertEqual(try aliceCrypto.decrypt(type: fromBob.type, body: fromBob.body, from: bob.id, device: 1),
                       Data("four".utf8))
    }

    /// Both start a conversation with the other at the same moment, then carry on.
    func testCrossedStartsStillWork() throws {
        var alice = Person()
        var bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        let bobCrypto = try bob.crypto { bob.saved = $0 }
        // Each fetched the other's keys and wrote first.
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        try bobCrypto.startSessions(with: alice.id, from: alice.bundle())
        let a1 = try aliceCrypto.encrypt(Data("a1".utf8), to: bob.id, device: 1)
        let b1 = try bobCrypto.encrypt(Data("b1".utf8), to: alice.id, device: 1)
        XCTAssertEqual(try bobCrypto.decrypt(type: a1.type, body: a1.body, from: alice.id, device: 1), Data("a1".utf8))
        XCTAssertEqual(try aliceCrypto.decrypt(type: b1.type, body: b1.body, from: bob.id, device: 1), Data("b1".utf8))
        // And both can still write.
        let a2 = try aliceCrypto.encrypt(Data("a2".utf8), to: bob.id, device: 1)
        let b2 = try bobCrypto.encrypt(Data("b2".utf8), to: alice.id, device: 1)
        XCTAssertEqual(try bobCrypto.decrypt(type: a2.type, body: a2.body, from: alice.id, device: 1), Data("a2".utf8))
        XCTAssertEqual(try aliceCrypto.decrypt(type: b2.type, body: b2.body, from: bob.id, device: 1), Data("b2".utf8))
    }

    /// The library archives a session when both people start at once. The app then starts a new one.
    func testAnArchivedSessionIsReplacedByFetchingKeysAgain() throws {
        var bob = Person()
        let alice = Person()
        let aliceCrypto = try alice.crypto()
        let bobCrypto = try bob.crypto { bob.saved = $0 }

        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        XCTAssertTrue(aliceCrypto.hasUsableSession(with: bob.id, device: 1))
        let first = try aliceCrypto.encrypt(Data("one".utf8), to: bob.id, device: 1)
        _ = try bobCrypto.decrypt(type: first.type, body: first.body, from: alice.id, device: 1)

        // Her session ends up archived, with nothing current.
        var snapshot = aliceCrypto.snapshot
        let record = try SessionRecord(bytes: snapshot.sessions["\(bob.id).1"]!)
        try record.archiveCurrentState()
        snapshot.sessions["\(bob.id).1"] = record.serialize()
        aliceCrypto.snapshot = snapshot
        XCTAssertFalse(aliceCrypto.hasUsableSession(with: bob.id, device: 1))
        XCTAssertThrowsError(try aliceCrypto.encrypt(Data("two".utf8), to: bob.id, device: 1))

        // Fresh keys from Bob (the next one-time key) give her a working session again.
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle(1))
        XCTAssertTrue(aliceCrypto.hasUsableSession(with: bob.id, device: 1))
        let again = try aliceCrypto.encrypt(Data("two".utf8), to: bob.id, device: 1)
        XCTAssertEqual(try bobCrypto.decrypt(type: again.type, body: again.body, from: alice.id, device: 1),
                       Data("two".utf8))
    }

    // MARK: Safety numbers

    /// Alice and Bob have exchanged a message, so each has seen the other's key.
    private func talking() throws -> (alice: Person, bob: Person, aliceCrypto: MessageCrypto, bobCrypto: MessageCrypto) {
        var alice = Person(), bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        let bobCrypto = try bob.crypto { bob.saved = $0 }
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let first = try aliceCrypto.encrypt(Data("hi".utf8), to: bob.id, device: 1)
        _ = try bobCrypto.decrypt(type: first.type, body: first.body, from: alice.id, device: 1)
        return (alice, bob, aliceCrypto, bobCrypto)
    }

    func testBothPeopleSeeTheSameSafetyNumber() throws {
        let (alice, bob, aliceCrypto, bobCrypto) = try talking()
        let seenByAlice = try XCTUnwrap(aliceCrypto.safetyNumber(with: bob.id))
        let seenByBob = try XCTUnwrap(bobCrypto.safetyNumber(with: alice.id))

        XCTAssertEqual(seenByAlice.digits, seenByBob.digits, "The two phones agree")
        XCTAssertEqual(seenByAlice.digits.count, 12)
        XCTAssertTrue(seenByAlice.digits.allSatisfy { $0.count == 5 && $0.allSatisfy(\.isNumber) })
        XCTAssertTrue(seenByAlice.matches(seenByBob.qrPayload), "Scanning the other phone's code matches")
        XCTAssertTrue(seenByBob.matches(seenByAlice.qrPayload))
        XCTAssertFalse(seenByAlice.matches("not a code"))
        XCTAssertFalse(seenByAlice.matches(Data(repeating: 1, count: 40).base64EncodedString()))
    }

    func testADifferentPairHasADifferentNumber() throws {
        let (alice, bob, aliceCrypto, _) = try talking()
        var carol = Person()
        let carolCrypto = try carol.crypto { carol.saved = $0 }
        try aliceCrypto.startSessions(with: carol.id, from: carol.bundle())
        let withBob = try XCTUnwrap(aliceCrypto.safetyNumber(with: bob.id))
        let withCarol = try XCTUnwrap(aliceCrypto.safetyNumber(with: carol.id))
        XCTAssertNotEqual(withBob.digits, withCarol.digits)
        XCTAssertFalse(withBob.matches(withCarol.qrPayload), "A code for someone else doesn't verify")
        _ = (alice, carolCrypto)
    }

    func testThereIsNoNumberBeforeTheKeysHaveBeenSeen() throws {
        let alice = Person(), bob = Person()
        XCTAssertNil(try alice.crypto().safetyNumber(with: bob.id))
    }

    func testAChangedKeyIsRefusedAndTheKnownOneStays() throws {
        let (_, bob, aliceCrypto, _) = try talking()
        let before = try XCTUnwrap(aliceCrypto.safetyNumber(with: bob.id)).digits
        XCTAssertFalse(aliceCrypto.identityChanged(for: bob.id))

        // The same account now shows a different identity key.
        var impostor = Person()
        impostor.id = bob.id
        XCTAssertThrowsError(try aliceCrypto.startSessions(with: bob.id, from: impostor.bundle())) { error in
            guard case SignalError.untrustedIdentity = error else { return XCTFail("Wrong error: \(error)") }
        }
        XCTAssertTrue(aliceCrypto.identityChanged(for: bob.id))
        XCTAssertEqual(try XCTUnwrap(aliceCrypto.safetyNumber(with: bob.id)).digits, before, "Still the number she knew")
        XCTAssertTrue(aliceCrypto.hasUsableSession(with: bob.id, device: 1), "The real conversation carries on")
    }

    func testAChangedKeyOnAnIncomingMessageIsRefusedToo() throws {
        let (alice, bob, aliceCrypto, _) = try talking()
        var impostor = Person()
        impostor.id = bob.id
        let impostorCrypto = try impostor.crypto()
        try impostorCrypto.startSessions(with: alice.id, from: alice.bundle(1))
        let message = try impostorCrypto.encrypt(Data("it's me".utf8), to: alice.id, device: 1)
        XCTAssertThrowsError(try aliceCrypto.decrypt(type: message.type, body: message.body, from: bob.id, device: 1))
        XCTAssertTrue(aliceCrypto.identityChanged(for: bob.id))
    }

    func testStateSavedBeforeKeyChangesExistedStillLoads() throws {
        let old = #"{"sessions":{},"identities":{},"usedPreKeys":[],"usedPostQuantumKeys":[],"knownDevices":{}}"#
        let snapshot = try JSONDecoder().decode(ProtocolSnapshot.self, from: Data(old.utf8))
        XCTAssertNil(snapshot.pendingIdentities)
    }

    // MARK: One-time keys

    func testTopUpAddsFreshKeysAndNeverReusesANumber() throws {
        var account = try DeviceAccount.generate()
        let lastResort = account.lastResortKey
        let usedClassic: Set<UInt32> = [1, 2, 3, 20]
        let usedPostQuantum: Set<UInt32> = [2, 3, 21]

        let added = try account.addOneTimeKeys(count: 20, used: (usedClassic, usedPostQuantum))
        XCTAssertEqual(added.classic.count, 20)
        XCTAssertEqual(added.postQuantum.count, 20)
        // Numbers carry on after the highest ever used, including used ones that are gone from storage.
        XCTAssertEqual(added.classic.map(\.keyId), Array(21...40))
        XCTAssertEqual(added.postQuantum.map(\.keyId), Array(22...41))

        // Used keys are no longer kept; the rest and the new ones are.
        let classicIDs = try account.preKeys.map { try PreKeyRecord(bytes: $0).id }
        let postQuantumIDs = try account.postQuantumPreKeys.map { try KyberPreKeyRecord(bytes: $0).id }
        XCTAssertEqual(classicIDs.count, 20 - 4 + 20)
        XCTAssertEqual(postQuantumIDs.count, 20 - 3 + 20)
        XCTAssertTrue(Set(classicIDs).isDisjoint(with: usedClassic))
        XCTAssertTrue(Set(postQuantumIDs).isDisjoint(with: usedPostQuantum))
        XCTAssertEqual(Set(classicIDs).count, classicIDs.count, "No number twice")
        XCTAssertEqual(account.lastResortKey, lastResort, "The last-resort key is never touched")

        // Asking again, with the new ones now used too, still never repeats a number.
        let again = try account.addOneTimeKeys(count: 5, used: (usedClassic.union(21...40), usedPostQuantum.union(22...41)))
        XCTAssertEqual(again.classic.map(\.keyId), Array(41...45))
        XCTAssertEqual(again.postQuantum.map(\.keyId), Array(42...46))
    }

    func testNewPostQuantumKeysAreSignedByTheIdentity() throws {
        var account = try DeviceAccount.generate()
        let identity = try IdentityKeyPair(bytes: account.identityKeyPair)
        let added = try account.addOneTimeKeys(count: 3, used: ([], []))
        for key in added.postQuantum {
            XCTAssertEqual(key.publicKey.count, 1569)
            XCTAssertTrue(try identity.publicKey.verifySignature(message: key.publicKey, signature: try XCTUnwrap(key.signature)))
        }
        XCTAssertTrue(added.classic.allSatisfy { $0.publicKey.count == 33 && $0.signature == nil })
    }

    // MARK: Sealed sender

    /// A trust root and the server key it vouches for, as the server has them.
    private struct Authority {
        let root = PrivateKey.generate()
        let serverKey = PrivateKey.generate()
        var certificate: ServerCertificate { try! ServerCertificate(keyId: 1, publicKey: serverKey.publicKey, trustRoot: root) }

        /// What the server would issue to this person's phone.
        func certificate(for person: Person, id: String? = nil, key: PublicKey? = nil,
                         expires: Date = Date().addingTimeInterval(86_400)) throws -> SenderCertificate {
            let identity = try IdentityKeyPair(bytes: person.account.identityKeyPair)
            return try SenderCertificate(
                sender: SealedSenderAddress(e164: nil, uuidString: id ?? person.id, deviceId: 1),
                publicKey: key ?? identity.publicKey,
                expiration: UInt64(expires.timeIntervalSince1970 * 1000),
                signerCertificate: certificate, signerKey: serverKey)
        }
    }

    private func nowMillis(_ date: Date = Date()) -> UInt64 { UInt64(date.timeIntervalSince1970 * 1000) }

    func testASealedMessageHidesTheSenderFromEveryoneButTheRecipient() throws {
        let authority = Authority()
        var alice = Person(), bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        let bobCrypto = try bob.crypto { bob.saved = $0 }
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())

        let sealed = try aliceCrypto.sealedEncrypt(Data("hello".utf8), to: bob.id, device: 1,
                                                   certificate: try authority.certificate(for: alice))
        XCTAssertNil(sealed.range(of: Data(alice.id.utf8)), "The sender's ID is not in the stored message")
        XCTAssertNil(sealed.range(of: Data("hello".utf8)))
        XCTAssertNotEqual(sealed.first, UInt8(ascii: "{"))

        let opened = try bobCrypto.openSealed(sealed, trustRoot: authority.root.publicKey, now: nowMillis())
        XCTAssertEqual(opened.sender, alice.id)
        XCTAssertEqual(opened.device, 1)
        try bobCrypto.verify(opened)
        XCTAssertEqual(try bobCrypto.decrypt(type: opened.type, body: opened.body, from: opened.sender, device: opened.device),
                       Data("hello".utf8))

        // A reply on the established session is sealed and checked the same way.
        let replyCert = try authority.certificate(for: bob)
        let reply = try bobCrypto.sealedEncrypt(Data("hi back".utf8), to: alice.id, device: 1, certificate: replyCert)
        let openedReply = try aliceCrypto.openSealed(reply, trustRoot: authority.root.publicKey, now: nowMillis())
        try aliceCrypto.verify(openedReply)
        XCTAssertEqual(openedReply.type, CiphertextMessage.MessageType.whisper.rawValue)
        XCTAssertEqual(try aliceCrypto.decrypt(type: openedReply.type, body: openedReply.body, from: openedReply.sender, device: 1),
                       Data("hi back".utf8))
    }

    func testACertificateFromAnotherAuthorityIsNotBelieved() throws {
        var alice = Person(), bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        let bobCrypto = try bob.crypto { bob.saved = $0 }
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let forger = Authority(), real = Authority()
        let sealed = try aliceCrypto.sealedEncrypt(Data("x".utf8), to: bob.id, device: 1,
                                                   certificate: try forger.certificate(for: alice))
        XCTAssertThrowsError(try bobCrypto.openSealed(sealed, trustRoot: real.root.publicKey, now: nowMillis())) {
            XCTAssertEqual($0 as? MessageCrypto.SealedSenderError, .badCertificate)
        }
    }

    func testAnExpiredCertificateIsNotBelieved() throws {
        let authority = Authority()
        var alice = Person(), bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        let bobCrypto = try bob.crypto { bob.saved = $0 }
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let sealed = try aliceCrypto.sealedEncrypt(Data("x".utf8), to: bob.id, device: 1,
                                                   certificate: try authority.certificate(for: alice, expires: Date().addingTimeInterval(3_600)))
        XCTAssertNoThrow(try bobCrypto.openSealed(sealed, trustRoot: authority.root.publicKey, now: nowMillis()))
        XCTAssertThrowsError(try bobCrypto.openSealed(sealed, trustRoot: authority.root.publicKey,
                                                      now: nowMillis(Date().addingTimeInterval(7_200))))
    }

    func testSomeoneCannotSendUnderAnotherPersonsCertificate() throws {
        let authority = Authority()
        var alice = Person(), mallory = Person(), bob = Person()
        let malloryCrypto = try mallory.crypto { mallory.saved = $0 }
        let bobCrypto = try bob.crypto { bob.saved = $0 }
        try malloryCrypto.startSessions(with: bob.id, from: bob.bundle())
        // Mallory has Alice's real certificate (say, from an earlier message to her) and sends it with her own message.
        let sealed = try malloryCrypto.sealedEncrypt(Data("I am alice".utf8), to: bob.id, device: 1,
                                                     certificate: try authority.certificate(for: alice))
        // The library refuses it as it opens: the certificate's key is not the key that sealed the message.
        XCTAssertThrowsError(try bobCrypto.openSealed(sealed, trustRoot: authority.root.publicKey, now: nowMillis()))
        XCTAssertTrue(bob.saved.sessions.isEmpty, "Nothing was set up under Alice's name")
        XCTAssertNil(bobCrypto.snapshot.identities[alice.id])
        _ = alice.id
    }

    func testAContactWhoReinstalledIsStillCaughtAsANewSafetyNumber() throws {
        let authority = Authority()
        var alice = Person(), bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        let bobCrypto = try bob.crypto { bob.saved = $0 }
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let first = try aliceCrypto.sealedEncrypt(Data("one".utf8), to: bob.id, device: 1,
                                                  certificate: try authority.certificate(for: alice))
        let opened = try bobCrypto.openSealed(first, trustRoot: authority.root.publicKey, now: nowMillis())
        try bobCrypto.verify(opened)
        _ = try bobCrypto.decrypt(type: opened.type, body: opened.body, from: opened.sender, device: 1)

        // The same account ID, on a phone with a different identity.
        var reinstalled = Person()
        reinstalled.id = alice.id
        let newCrypto = try reinstalled.crypto { reinstalled.saved = $0 }
        try newCrypto.startSessions(with: bob.id, from: bob.bundle(1))
        let second = try newCrypto.sealedEncrypt(Data("two".utf8), to: bob.id, device: 1,
                                                 certificate: try authority.certificate(for: reinstalled))
        let openedSecond = try bobCrypto.openSealed(second, trustRoot: authority.root.publicKey, now: nowMillis())
        try bobCrypto.verify(openedSecond)
        XCTAssertThrowsError(try bobCrypto.decrypt(type: openedSecond.type, body: openedSecond.body, from: openedSecond.sender, device: 1)) {
            guard case SignalError.untrustedIdentity = $0 else { return XCTFail("Expected untrustedIdentity, got \($0)") }
        }
    }

    func testDeliveryKeysAreRememberedAndForgotten() throws {
        var alice = Person()
        let crypto = try alice.crypto { alice.saved = $0 }
        XCTAssertNil(crypto.deliveryKey(for: "bob"))
        crypto.setDeliveryKey(Data(repeating: 7, count: 16), for: "bob")
        XCTAssertEqual(crypto.deliveryKey(for: "bob"), Data(repeating: 7, count: 16))
        XCTAssertEqual(alice.saved.deliveryKeys?["bob"], Data(repeating: 7, count: 16), "Saved with the rest of the state")
        crypto.setDeliveryKey(Data(repeating: 9, count: 16), for: "bob")
        XCTAssertEqual(crypto.deliveryKey(for: "bob"), Data(repeating: 9, count: 16), "A newer key replaces it")
        crypto.forgetDeliveryKey(for: "bob")
        XCTAssertNil(crypto.deliveryKey(for: "bob"))
    }

    func testEveryMessageCarriesTheSendersDeliveryKey() throws {
        var payload = Payload(kind: .text, text: "hi")
        payload.deliveryKey = Data(repeating: 1, count: 16)
        let back = try JSONDecoder().decode(Payload.self, from: JSONEncoder().encode(payload))
        XCTAssertEqual(back.deliveryKey, Data(repeating: 1, count: 16))
        // And a message from before this existed still reads.
        let old = try JSONDecoder().decode(Payload.self, from: Data(#"{"kind":"text","text":"hi"}"#.utf8))
        XCTAssertNil(old.deliveryKey)
    }

    func testTheBundledTrustRootIsAValidKey() {
        XCTAssertEqual(SealedSenderTrust.root.serialize().count, 33)
    }

    // MARK: Rotating the signed and last-resort keys

    func testRotationMakesNewKeysAndKeepsTheOldOnesForAWhile() throws {
        var account = try DeviceAccount.generate()
        let identity = try IdentityKeyPair(bytes: account.identityKeyPair)
        let oldSigned = try SignedPreKeyRecord(bytes: account.signedPreKey)
        let oldLastResort = try KyberPreKeyRecord(bytes: account.lastResortKey)
        let now = Date()

        let rotated = try account.rotateSignedKeys(now: now)
        XCTAssertEqual(rotated.signed.keyId, oldSigned.id + 1)
        XCTAssertGreaterThan(rotated.lastResort.keyId, account.postQuantumPreKeys.map { try! KyberPreKeyRecord(bytes: $0).id }.max()!,
                             "Above every one-time number, so no number is reused")
        XCTAssertTrue(try identity.publicKey.verifySignature(message: rotated.signed.publicKey, signature: XCTUnwrap(rotated.signed.signature)))
        XCTAssertTrue(try identity.publicKey.verifySignature(message: rotated.lastResort.publicKey, signature: XCTUnwrap(rotated.lastResort.signature)))
        XCTAssertEqual(rotated.lastResort.publicKey.count, 1569)
        XCTAssertEqual(account.registration.signedKey, rotated.signed)
        XCTAssertEqual(account.keysRotatedAt, now)
        XCTAssertEqual(account.retiredSignedKeys?.count, 1)
        XCTAssertEqual(try SignedPreKeyRecord(bytes: account.retiredSignedKeys![0].record).id, oldSigned.id)
        XCTAssertEqual(try KyberPreKeyRecord(bytes: account.retiredLastResortKeys![0].record).id, oldLastResort.id)

        // Rotating again carries on upward, and the oldest is forgotten once it is past the keeping time.
        let later = now.addingTimeInterval(DeviceAccount.keepRetired + 1)
        let second = try account.rotateSignedKeys(now: later)
        XCTAssertEqual(second.signed.keyId, rotated.signed.keyId + 1)
        XCTAssertGreaterThan(second.lastResort.keyId, rotated.lastResort.keyId)
        XCTAssertEqual(account.retiredSignedKeys?.count, 1, "The first was dropped; the one just replaced is kept")
        XCTAssertEqual(try SignedPreKeyRecord(bytes: account.retiredSignedKeys![0].record).id, rotated.signed.keyId)
    }

    func testRotationNeverReusesANumberThatWasUsed() throws {
        var account = try DeviceAccount.generate()
        let rotated = try account.rotateSignedKeys(usedPostQuantum: [500])
        XCTAssertEqual(rotated.lastResort.keyId, 501)
        // And one-time keys added afterwards go above the new last-resort key.
        let added = try account.addOneTimeKeys(count: 2, used: ([], [500]))
        XCTAssertEqual(added.postQuantum.map(\.keyId), [502, 503])
    }

    func testRotationIsDueAfterTwoWeeks() throws {
        var account = try DeviceAccount.generate()
        let start = Date()
        XCTAssertFalse(account.rotationDue(now: start.addingTimeInterval(13 * 24 * 3600)))
        XCTAssertTrue(account.rotationDue(now: start.addingTimeInterval(15 * 24 * 3600)))
        account.keysRotatedAt = nil
        XCTAssertTrue(account.rotationDue(), "An account from before rotation existed is due at once")
        _ = try account.rotateSignedKeys(now: start)
        XCTAssertFalse(account.rotationDue(now: start.addingTimeInterval(24 * 3600)))
    }

    func testAnOldAccountWithoutRotationFieldsStillLoads() throws {
        let account = try DeviceAccount.generate()
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(account)) as! [String: Any]
        for key in ["retiredSignedKeys", "retiredLastResortKeys", "keysRotatedAt"] { json[key] = nil }
        let old = try JSONSerialization.data(withJSONObject: json)
        let loaded = try JSONDecoder().decode(DeviceAccount.self, from: old)
        XCTAssertNil(loaded.keysRotatedAt)
        XCTAssertTrue(loaded.rotationDue())
    }

    func testAMessageToAnOldSignedKeyStillArrivesAfterRotation() throws {
        var alice = Person(), bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        // Alice fetched Bob's keys, then Bob's phone rotated before her first message reached him.
        let oldBundle = bob.bundle()
        let rotated = try bob.account.rotateSignedKeys()
        XCTAssertNotEqual(rotated.signed.keyId, oldBundle.devices[0].signedKey.keyId)
        let bobCrypto = try bob.crypto(bob.saved) { bob.saved = $0 }

        try aliceCrypto.startSessions(with: bob.id, from: oldBundle)
        let message = try aliceCrypto.encrypt(Data("sent before the rotation".utf8), to: bob.id, device: 1)
        XCTAssertEqual(try bobCrypto.decrypt(type: message.type, body: message.body, from: alice.id, device: 1),
                       Data("sent before the rotation".utf8))
    }

    func testAMessageToAnOldLastResortKeyStillArrivesAndTheKeyIsNeverUsedUp() throws {
        var alice = Person(), carol = Person(), bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        let carolCrypto = try carol.crypto { carol.saved = $0 }
        let registration = bob.account.registration
        func bundle(signed: UploadKey, resort: UploadKey) -> KeyBundle {
            func key(_ upload: UploadKey) -> KeyBundle.Key { KeyBundle.Key(keyId: upload.keyId, publicKey: upload.publicKey, signature: upload.signature) }
            return KeyBundle(identityKey: registration.identityKey, devices: [
                KeyBundle.Device(deviceNumber: 1, registrationId: registration.registrationId,
                                 signedKey: key(signed), postQuantumKey: key(resort), oneTimeKey: nil)])
        }
        // Two people got the last-resort key (no one-time keys left), then Bob's phone rotated.
        let oldBundle = bundle(signed: registration.signedKey, resort: registration.lastResortKey)
        _ = try bob.account.rotateSignedKeys()
        let bobCrypto = try bob.crypto(bob.saved) { bob.saved = $0 }
        for (sender, crypto) in [(alice.id, aliceCrypto), (carol.id, carolCrypto)] {
            try crypto.startSessions(with: bob.id, from: oldBundle)
            let message = try crypto.encrypt(Data("hi".utf8), to: bob.id, device: 1)
            XCTAssertEqual(try bobCrypto.decrypt(type: message.type, body: message.body, from: sender, device: 1), Data("hi".utf8))
        }
        XCTAssertTrue(bob.saved.usedPostQuantumKeys.isEmpty, "The last-resort key is not recorded as used")
    }

    func testAConversationCanStartWithATopUpKey() throws {
        var alice = Person(), bob = Person()
        var bobCrypto = try bob.crypto { bob.saved = $0 }
        let aliceCrypto = try alice.crypto { alice.saved = $0 }

        // Bob's original keys are used up; he tops up.
        bob.saved.usedPreKeys = Set(bob.account.registration.oneTimeKeys.map(\.keyId))
        bob.saved.usedPostQuantumKeys = Set(bob.account.registration.postQuantumKeys.map(\.keyId))
        let added = try bob.account.addOneTimeKeys(count: 20, used: (bob.saved.usedPreKeys, bob.saved.usedPostQuantumKeys))
        bobCrypto = try bob.crypto(bob.saved) { bob.saved = $0 }

        // Alice gets one of the new keys from the server.
        func key(_ upload: UploadKey) -> KeyBundle.Key { KeyBundle.Key(keyId: upload.keyId, publicKey: upload.publicKey, signature: upload.signature) }
        let registration = bob.account.registration
        let bundle = KeyBundle(identityKey: registration.identityKey, devices: [
            KeyBundle.Device(deviceNumber: 1, registrationId: registration.registrationId,
                             signedKey: key(registration.signedKey), postQuantumKey: key(added.postQuantum[0]),
                             oneTimeKey: key(added.classic[0])),
        ])
        try aliceCrypto.startSessions(with: bob.id, from: bundle)
        let message = try aliceCrypto.encrypt(Data("with a new key".utf8), to: bob.id, device: 1)
        XCTAssertEqual(try bobCrypto.decrypt(type: message.type, body: message.body, from: alice.id, device: 1),
                       Data("with a new key".utf8))
        XCTAssertTrue(bob.saved.usedPreKeys.contains(added.classic[0].keyId), "The new key is spent")
        XCTAssertTrue(bob.saved.usedPostQuantumKeys.contains(added.postQuantum[0].keyId))
        _ = alice
    }

    func testTopUpIsWantedWhenEitherKindRunsLow() {
        XCTAssertTrue(KeyTopUp.needsMore(oneTime: 9, postQuantum: 50))
        XCTAssertTrue(KeyTopUp.needsMore(oneTime: 50, postQuantum: 0))
        XCTAssertFalse(KeyTopUp.needsMore(oneTime: 10, postQuantum: 10))
        XCTAssertFalse(KeyTopUp.needsMore(oneTime: 20, postQuantum: 20))
    }

    func testAMessageIsNotReadableByAnyoneElse() throws {
        let alice = Person(), bob = Person(), mallory = Person()
        let aliceCrypto = try alice.crypto()
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let sealed = try aliceCrypto.encrypt(Data("secret".utf8), to: bob.id, device: 1)
        XCTAssertFalse(sealed.body.contains(Data("secret".utf8)))
        XCTAssertThrowsError(try mallory.crypto().decrypt(type: sealed.type, body: sealed.body,
                                                          from: alice.id, device: 1))
    }

    func testAKeyIsUsedOnlyOnce() throws {
        let alice = Person(), bob = Person()
        let bobCrypto = try bob.crypto()
        let aliceCrypto = try alice.crypto()
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let message = try aliceCrypto.encrypt(Data("once".utf8), to: bob.id, device: 1)
        _ = try bobCrypto.decrypt(type: message.type, body: message.body, from: alice.id, device: 1)
        // Replaying the same first message must fail: its one-time key is gone.
        XCTAssertThrowsError(try bobCrypto.decrypt(type: message.type, body: message.body, from: alice.id, device: 1))
    }

    func testWireFormatsRoundTrip() throws {
        let payload = Payload(kind: .request, name: "PurpleCow", text: "Hi")
        XCTAssertEqual(try JSONDecoder().decode(Payload.self, from: JSONEncoder().encode(payload)), payload)
    }
}

@MainActor
private final class FakeMessenger: Messenger {
    var isLive: Bool { true }
    var socketConnected: Bool { false }
    func wakeups() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    var sent: [(Payload, String)] = []
    var waiting: [Incoming] = []
    var receiveError: Error?
    var sendError: Error?
    var receives = 0

    func send(_ payload: Payload, to accountID: String) async throws {
        if let sendError { throw sendError }
        sent.append((payload, accountID))
    }

    func receive() async throws -> [Incoming] {
        receives += 1
        if let receiveError { throw receiveError }
        defer { waiting = [] }
        return waiting
    }

    func reset() {}
    func safetyNumber(with accountID: String) -> SafetyNumber? { nil }
    var sessionsReset: [String] = []
    func resetSession(with accountID: String, device: UInt32?) { sessionsReset.append(accountID) }
    var verifiedKeys: [String: Bool] = [:]
    var deletedChats: [String: Bool] = [:]
    var startedFresh: [String] = []
    func setKeyVerified(_ verified: Bool, for accountID: String) -> Bool { verifiedKeys[accountID] = verified; return true }
    func noteChatDeleted(_ accountID: String, verified: Bool) { deletedChats[accountID] = verified }
    func startFreshIfDeleted(_ accountID: String) { startedFresh.append(accountID) }
    var keyChecks = 0
    var me: MessengerIdentity?
    func deliveryKey(for accountID: String) -> Data? { nil }
    /// Read in advance, as the notification extension does.
    var preRead: [Incoming] = []
    func takeWaiting() -> [Incoming] { defer { preRead = [] }; return preRead }
    func maintainKeys() async { keyChecks += 1 }
    var pushTokens: [(token: Data?, sandbox: Bool)] = []
    func setPushToken(_ token: Data?, sandbox: Bool) async throws { pushTokens.append((token, sandbox)) }
}

/// A server that refuses this device's sign-in without saying why, until the saved account is replaced.
private final class RefusingAccounts: AccountService {
    var forgotten = 0, deletes = 0
    var answer = AccountError.unauthorized
    private var refusing: Bool { forgotten == 0 }
    var accountID: String? { forgotten == 0 ? "old" : "new" }
    func claim(handle: String) async throws { if refusing { throw AccountError.unauthorized } }
    func deleteAccount() async throws { deletes += 1 }
    func checkSignIn() async throws { if refusing { throw answer } }
    func forget() { forgotten += 1 }
}

/// A Recovery Key on the device. Its restore is for the same account, and loses the server's answer while `lost`.
private final class SetupRecovery: RecoveryService {
    let noRecord: Result<Bool, Error>
    var hasKey = true
    var lost = true
    var failure = AccountError.unreachable
    var sameAccount = true
    var deletes = 0
    init(_ noRecord: Result<Bool, Error>) { self.noRecord = noRecord }
    func words() -> [String]? { nil }
    func createKey(_ content: AccountRecord.Content) async throws -> [String] { [] }
    func rotateKey(_ content: AccountRecord.Content) async throws -> [String] { [] }
    func update(_ content: AccountRecord.Content) async throws {}
    func delete() async { deletes += 1 }
    func hasNoRecord() async throws -> Bool { try noRecord.get() }
    func forgetKey() { hasKey = false }
    func restore(words: [String], progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content {
        throw AccountError.unreachable
    }
    func restore(words: [String], committing: @MainActor @Sendable (_ sameAccount: Bool) -> Void,
                 progress: @Sendable (Int) -> Void) async throws -> AccountRecord.Content {
        await committing(sameAccount)
        if lost { throw failure }
        return AccountRecord.Content(
            displayName: "Me", handle: "me.bcdf1234", contacts: [],
            settings: AccountRecord.Settings(readReceipts: true, typingIndicators: true, defaultTimer: "off",
                                             hideInSwitcher: false, appLock: false, maximumPrivacy: false))
    }
}

private final class DirectoryKey: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

private final class MemoryArchive: Archive {
    var data: ArchiveData?
    func load() -> ArchiveData? { data }
    func save(_ data: ArchiveData) { self.data = data }
    func clear() { data = nil }
}

@MainActor
final class MessageFlowTests: XCTestCase {
    private let friend = UUID().uuidString.lowercased()

    private final class Clock {
        var date = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private func makeModel(_ messenger: FakeMessenger, _ archive: Archive, clock: Clock = Clock(),
                           reports: ReportService = LocalReports(),
                           recovery: RecoveryService = LocalRecovery(), accounts: AccountService = LocalAccounts(),
                           defaults: UserDefaults? = nil) -> AppModel {
        let suite = "flow-\(UUID().uuidString)"
        return AppModel(backend: UnconnectedBackend(), accounts: accounts, messenger: messenger, archive: archive,
                        recovery: recovery, reports: reports, defaults: defaults ?? UserDefaults(suiteName: suite)!,
                        now: { clock.date })
    }

    func testRequestsBecomeChatsAndSurviveARestart() async throws {
        let messenger = FakeMessenger()
        let archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        XCTAssertTrue(model.chats.isEmpty && model.requests.isEmpty, "Nothing is invented")

        // Someone writes to us.
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Hello"))]
        await model.checkInbox()
        XCTAssertEqual(model.requests.count, 1)
        XCTAssertEqual(model.requests[0].firstMessage, "Hello")
        XCTAssertEqual(model.requests[0].accountID, friend)

        // We say yes, and they are told.
        model.accept(model.requests[0])
        await Task.yield()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.last?.0.kind, .accept)
        XCTAssertEqual(messenger.sent.last?.1, friend)
        XCTAssertTrue(model.requests.isEmpty)
        XCTAssertEqual(model.chats.count, 1)

        // They write, we answer.
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Are you there?"))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].unread, 1)
        XCTAssertEqual(model.chats[0].preview, "Are you there?")
        model.send("Yes", to: model.chats[0].id)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.last?.0.kind, .text)
        XCTAssertEqual(messenger.sent.last?.0.text, "Yes")

        // Muting is kept too.
        model.update(model.chats[0].id) { $0.muted = true; $0.pinned = true }

        // The app is closed and opened again.
        let reopened = makeModel(messenger, archive)
        XCTAssertEqual(reopened.chats.count, 1)
        XCTAssertTrue(reopened.chats[0].muted && reopened.chats[0].pinned)
        XCTAssertEqual(reopened.chats[0].messages.count, 3)
        XCTAssertEqual(reopened.chats[0].contact?.accountID, friend)
    }

    func testAMessageShowsWhenItWasSentNotWhenItArrived() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "Maplefox", text: "Hi"))]
        await model.checkInbox()
        model.accept(model.requests[0])

        let sent = Date().addingTimeInterval(-120)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Late one", at: sent.timeIntervalSince1970,
                                                                     id: UUID().uuidString))]
        await model.checkInbox()
        let shown = try XCTUnwrap(model.chats[0].messages.last { $0.body == .text("Late one") })
        if Calendar.current.isDate(sent, inSameDayAs: Date()) {
            XCTAssertEqual(shown.time, sent.formatted(date: .omitted, time: .shortened), "The time it was sent")
        }
        XCTAssertGreaterThan(try XCTUnwrap(shown.sentAt), sent.addingTimeInterval(60), "It is still placed, and its edit window counted, from arrival")
    }

    func testTheShownTimeIsNeverLaterThanArrivalAndOlderAppsShowArrival() {
        let arrival = Date()
        let arrived = arrival.formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(AppModel.timeLabel(sent: nil, arrival: arrival), arrived, "No send time: as before")
        XCTAssertEqual(AppModel.timeLabel(sent: arrival.addingTimeInterval(3_600).timeIntervalSince1970, arrival: arrival), arrived,
                       "A sender's clock ahead of ours")
        XCTAssertEqual(AppModel.timeLabel(sent: .infinity, arrival: arrival), arrived)
        XCTAssertEqual(AppModel.timeLabel(sent: .nan, arrival: arrival), arrived)
        XCTAssertEqual(AppModel.timeLabel(sent: -5, arrival: arrival), arrived)
        let days = arrival.addingTimeInterval(-3 * 86_400)
        XCTAssertNotEqual(AppModel.timeLabel(sent: days.timeIntervalSince1970, arrival: arrival), arrived, "An earlier day names the day")
    }

    func testOnlyTextGetsASendTimeWhenSent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(Payload(kind: .text, text: "Hi").withSendTime(now).at, 1_800_000_000)
        XCTAssertEqual(Payload(kind: .text, text: "Hi", at: 5).withSendTime(now).at, 5, "One already stamped keeps its time")
        XCTAssertNil(Payload(kind: .delivered).withSendTime(now).at)
        XCTAssertNil(Payload(kind: .request, text: "Hi").withSendTime(now).at)
    }

    func testAnEmptyChatWithYourOwnAccountComesBackAsMyNotes() async throws {
        let messenger = FakeMessenger()
        messenger.me = MessengerIdentity(accountID: friend, deliveryKey: Data(repeating: 1, count: 32))
        let archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        // What a restore from an older record made: an ordinary empty chat with this person's own account.
        model.chats = [Chat(kind: .direct(Contact(accountID: friend, name: "My Notes", nickname: "", tone: .pine, age: .overAYear)),
                            title: "My Notes", tone: .pine, disappearing: .off)]
        XCTAssertFalse(model.chats[0].isNotes)
        _ = model.openNotes()
        XCTAssertEqual(model.chats.count, 1)
        XCTAssertTrue(model.chats[0].isNotes, "It shows the pencil, like My Notes")
    }

    func testOurRequestStartsAChatWhenTheyAccept() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let person = HandleLookup(name: "Maplefox", tone: .amber, age: .underAYear, accountID: friend)

        try await model.sendRequest(to: person, handle: "maplefox.bcdf1234", text: "Hi")
        XCTAssertEqual(messenger.sent.last?.0.kind, .request)
        XCTAssertTrue(model.chats.isEmpty, "No chat until they say yes")

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .accept, name: "Maplefox"))]
        await model.checkInbox()
        XCTAssertEqual(model.chats.count, 1)
        XCTAssertEqual(model.chats[0].contact?.accountID, friend)
        // What we first wrote is the first thing in the chat.
        XCTAssertEqual(model.chats[0].messages.count, 1)
        XCTAssertEqual(model.chats[0].messages[0].body, .text("Hi"))
        XCTAssertTrue(model.chats[0].messages[0].outgoing)
    }

    func testDeletingAChatRemovesItForGood() async {
        let messenger = FakeMessenger()
        let archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Hi"))]
        await model.checkInbox()
        model.accept(model.requests[0])
        XCTAssertEqual(model.chats.count, 1)

        model.deleteChat(model.chats[0].id)
        XCTAssertTrue(model.chats.isEmpty)
        XCTAssertTrue(makeModel(messenger, archive).chats.isEmpty, "Still gone after a restart")
    }

    private func startedRequest(_ model: AppModel) async throws {
        let person = HandleLookup(name: "Maplefox", tone: .amber, age: .underAYear, accountID: friend)
        try await model.sendRequest(to: person, handle: "maplefox.bcdf1234", text: "Hi")
    }

    func testAMessageThatBeatsTheAcceptanceStillShows() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        try await startedRequest(model)
        // Their first message arrives, and their "yes" is late.
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Sure, hi"))]
        await model.checkInbox()
        XCTAssertEqual(model.chats.count, 1)
        XCTAssertEqual(model.chats[0].preview, "Sure, hi")
        XCTAssertEqual(model.chats[0].messages.map(\.body), [.text("Hi"), .text("Sure, hi")])
        XCTAssertTrue(model.sentRequests.isEmpty)
        // The late "yes" changes nothing.
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .accept, name: "Maplefox"))]
        await model.checkInbox()
        XCTAssertEqual(model.chats.count, 1)
    }

    func testAskingAgainAfterDeletingTheChatIsNotLost() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Hi"))]
        await model.checkInbox()
        model.accept(model.requests[0])
        try await Task.sleep(for: .milliseconds(100))
        messenger.sent = []

        // They deleted their copy and ask again: it carries on here, and they are told yes.
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "It's me again"))]
        await model.checkInbox()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chats.count, 1)
        XCTAssertTrue(model.requests.isEmpty)
        XCTAssertEqual(model.chats[0].preview, "It's me again")
        XCTAssertEqual(messenger.sent.last?.0.kind, .accept)
    }

    func testRequestsThatCrossAreAYesBothWays() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        try await startedRequest(model)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "Maplefox", text: "Hello!"))]
        await model.checkInbox()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chats.count, 1)
        XCTAssertTrue(model.requests.isEmpty && model.sentRequests.isEmpty)
        XCTAssertEqual(messenger.sent.last?.0.kind, .accept)
    }

    func testOnlyAFreshTypingNoticeShows() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Hi"))]
        await model.checkInbox()
        model.accept(model.requests[0])

        let old = Date().timeIntervalSince1970 - 600
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .typing, at: old))]
        await model.checkInbox()
        XCTAssertFalse(model.chats[0].typing, "A notice that waited in the inbox is ignored")

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .typing, at: Date().timeIntervalSince1970))]
        await model.checkInbox()
        XCTAssertTrue(model.chats[0].typing)

        // A message ends it.
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "done"))]
        await model.checkInbox()
        XCTAssertFalse(model.chats[0].typing)

        // Turned off: nothing shows and nothing is sent.
        model.typingIndicators = false
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .typing, at: Date().timeIntervalSince1970))]
        await model.checkInbox()
        XCTAssertFalse(model.chats[0].typing)
        messenger.sent = []
        model.userIsTyping(in: model.chats[0].id)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(messenger.sent.filter { $0.0.kind == .typing }.isEmpty)
    }

    func testTheBubbleGoesWhenTheyStop() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Hi"))]
        await model.checkInbox()
        model.accept(model.requests[0])
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .typing, at: Date().timeIntervalSince1970))]
        await model.checkInbox()
        XCTAssertTrue(model.chats[0].typing)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .typingStopped))]
        await model.checkInbox()
        XCTAssertFalse(model.chats[0].typing)
    }

    func testTypingIsSentAtMostEveryFewSeconds() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Hi"))]
        await model.checkInbox()
        model.accept(model.requests[0])
        try await Task.sleep(for: .milliseconds(100))
        messenger.sent = []
        for _ in 0..<10 { model.userIsTyping(in: model.chats[0].id) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.filter { $0.0.kind == .typing }.count, 1)
    }

    /// A chat with the friend, opened by their request and our acceptance.
    private func chatWithFriend(_ model: AppModel, _ messenger: FakeMessenger) async throws -> Chat.ID {
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Hi"))]
        await model.checkInbox()
        model.accept(model.requests[0])
        try await Task.sleep(for: .milliseconds(100))
        messenger.sent = []
        return model.chats[0].id
    }

    func testAMessageGoesFromSendingToSent() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        model.send("Hello", to: chatID)
        XCTAssertEqual(model.chats[0].messages.last?.status, .sending, "Not one check until the server has it")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chats[0].messages.last?.status, .sent)
        XCTAssertNotNil(messenger.sent.last?.0.id, "The message carries an id for the receipts")
    }

    func testDeliveredAndReadMoveItForwardAndNeverBack() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        model.send("Hello", to: chatID)
        try await Task.sleep(for: .milliseconds(100))
        let id = messenger.sent.last!.0.id!

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .delivered, ids: [id]))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].messages.last?.status, .delivered)

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .read, ids: [id]))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].messages.last?.status, .read)

        // A late "delivered" can't undo "read".
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .delivered, ids: [id]))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].messages.last?.status, .read)
    }

    func testReceivingTellsThemItArrived() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        _ = try await chatWithFriend(model, messenger)
        let theirs = UUID().uuidString
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Hey", id: theirs))]
        await model.checkInbox()
        try await Task.sleep(for: .milliseconds(100))
        let kinds = messenger.sent.map { $0.0.kind }
        XCTAssertTrue(kinds.contains(.delivered))
        XCTAssertFalse(kinds.contains(.read), "Not read while the chat is closed")
        XCTAssertEqual(messenger.sent.first { $0.0.kind == .delivered }?.0.ids, [theirs])
    }

    func testOpeningTheChatSendsReadNotices() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        let theirs = UUID().uuidString
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Hey", id: theirs))]
        await model.checkInbox()
        messenger.sent = []

        model.markRead(chatID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.first { $0.0.kind == .read }?.0.ids, [theirs])
        // Once is enough.
        messenger.sent = []
        model.markRead(chatID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(messenger.sent.filter { $0.0.kind == .read }.isEmpty)
    }

    func testAMessageThatArrivesInAnOpenChatIsReadAtOnce() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        model.openChatID = chatID
        let theirs = UUID().uuidString
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Hey", id: theirs))]
        await model.checkInbox()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chats[0].unread, 0)
        XCTAssertEqual(messenger.sent.first { $0.0.kind == .read }?.0.ids, [theirs])
    }

    func testNoReadNoticesWhenReadReceiptsAreOff() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        model.readReceipts = false
        model.openChatID = chatID
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Hey", id: UUID().uuidString))]
        await model.checkInbox()
        model.markRead(chatID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(messenger.sent.filter { $0.0.kind == .read }.isEmpty)
        XCTAssertFalse(messenger.sent.filter { $0.0.kind == .delivered }.isEmpty, "Delivery notices can't be turned off")
    }

    func testTheFirstMessageIsReadOnceTheyAccept() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        try await startedRequest(model)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .accept, name: "Maplefox"))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].messages[0].status, .read)
    }

    // MARK: Disappearing messages

    func testAMessageGoesWhenItsTimeIsUp() async throws {
        let messenger = FakeMessenger(), clock = Clock()
        let model = makeModel(messenger, MemoryArchive(), clock: clock)
        let chatID = try await chatWithFriend(model, messenger)
        model.setTimer(.seconds30, for: chatID)
        model.send("secret", to: chatID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.last?.0.expires, 30, "The timer travels with the message")

        clock.date.addTimeInterval(29)
        model.removeExpired()
        XCTAssertTrue(model.chats[0].messages.contains { $0.body == .text("secret") })

        clock.date.addTimeInterval(2)
        model.removeExpired()
        XCTAssertFalse(model.chats[0].messages.contains { $0.body == .text("secret") })
        XCTAssertNotEqual(model.chats[0].preview, "secret", "The chat list doesn't keep it")
        XCTAssertTrue(model.chats[0].messages.contains { if case .notice = $0.body { return true }; return false },
                      "The note about the timer stays")
    }

    func testTheirMessageStartsItsClockWhenSeen() async throws {
        let messenger = FakeMessenger(), clock = Clock()
        let model = makeModel(messenger, MemoryArchive(), clock: clock)
        let chatID = try await chatWithFriend(model, messenger)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "gone soon", id: UUID().uuidString, expires: 30))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].disappearing, .seconds30, "The chat takes their setting")

        // Unread, so the clock hasn't started: an hour later it is still there.
        clock.date.addTimeInterval(3600)
        model.removeExpired()
        XCTAssertTrue(model.chats[0].messages.contains { $0.body == .text("gone soon") })

        // Opened: now it counts down.
        model.markRead(chatID)
        clock.date.addTimeInterval(31)
        model.removeExpired()
        XCTAssertFalse(model.chats[0].messages.contains { $0.body == .text("gone soon") })
    }

    func testAMessageInAnOpenChatStartsAtOnce() async throws {
        let messenger = FakeMessenger(), clock = Clock()
        let model = makeModel(messenger, MemoryArchive(), clock: clock)
        let chatID = try await chatWithFriend(model, messenger)
        model.openChatID = chatID
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "now", id: UUID().uuidString, expires: 30))]
        await model.checkInbox()
        clock.date.addTimeInterval(31)
        model.removeExpired()
        XCTAssertFalse(model.chats[0].messages.contains { $0.body == .text("now") })
    }

    func testChangingTheTimerIsSharedAndNoted() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)

        model.setTimer(.hour, for: chatID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chats[0].disappearing, .hour)
        XCTAssertEqual(messenger.sent.last?.0.kind, .timer)
        XCTAssertEqual(messenger.sent.last?.0.expires, 3600)
        XCTAssertEqual(model.chats[0].messages.last?.body, .notice("You set disappearing messages to 1 hour"))

        // They change it back.
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .timer, expires: 0))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].disappearing, .off)
        XCTAssertEqual(model.chats[0].messages.last?.body, .notice("QuietRiver turned off disappearing messages"))

        // Nothing is said when nothing changes.
        let count = model.chats[0].messages.count
        model.setTimer(.off, for: chatID)
        XCTAssertEqual(model.chats[0].messages.count, count)
    }

    func testCountdownsSurviveClosingTheApp() async throws {
        let messenger = FakeMessenger(), clock = Clock(), archive = MemoryArchive()
        let model = makeModel(messenger, archive, clock: clock)
        let chatID = try await chatWithFriend(model, messenger)
        model.setTimer(.seconds30, for: chatID)
        model.send("later", to: chatID)
        try await Task.sleep(for: .milliseconds(100))

        // Opened again within the time: still there.
        clock.date.addTimeInterval(10)
        XCTAssertTrue(makeModel(messenger, archive, clock: clock).chats[0].messages.contains { $0.body == .text("later") })
        // Opened after the time: it went while the app was closed.
        clock.date.addTimeInterval(60)
        let reopened = makeModel(messenger, archive, clock: clock)
        XCTAssertFalse(reopened.chats[0].messages.contains { $0.body == .text("later") })
        XCTAssertEqual(reopened.chats[0].disappearing, .seconds30)
    }

    func testADeviceSignedOutOnPurposeErasesItsChats() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        model.finishOnboarding()
        _ = try await chatWithFriend(model, messenger)
        // Another phone took the account over with the Recovery Key.
        messenger.receiveError = AccountError.signedOut
        await model.checkInbox()
        XCTAssertEqual(model.phase, .signedOut)
        XCTAssertNil(archive.data, "Its chats are erased")
    }

    // MARK: A refused sign-in

    func testAPlainRefusalKeepsEverythingThroughARestartAndOffersWaysOutAfterADay() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive(), clock = Clock()
        let defaults = UserDefaults(suiteName: "refused-\(UUID().uuidString)")!
        let model = makeModel(messenger, archive, clock: clock, defaults: defaults)
        model.finishOnboarding()
        _ = try await chatWithFriend(model, messenger)
        let messages = model.chats[0].messages.count

        messenger.receiveError = AccountError.unauthorized
        await model.checkInbox()
        XCTAssertEqual(model.phase, .main)
        XCTAssertTrue(model.signInRefused)
        XCTAssertFalse(model.signInStuck)
        XCTAssertEqual(model.chats[0].messages.count, messages)
        XCTAssertNotNil(archive.data)

        let reopened = makeModel(messenger, archive, clock: clock, defaults: defaults)
        // The test backend starts on setup; the app itself would open on the chats.
        reopened.phase = .main
        XCTAssertTrue(reopened.signInRefused, "Still known after a restart")
        XCTAssertEqual(reopened.chats.first?.messages.count, messages)

        clock.date.addTimeInterval(AppModel.stuckAfter + 1)
        await reopened.checkInbox()
        XCTAssertTrue(reopened.signInStuck)
        XCTAssertEqual(reopened.phase, .main)

        // Sign-in works again: the line goes by itself.
        messenger.receiveError = nil
        clock.date.addTimeInterval(AppModel.longestSignInPause + 1)
        await reopened.checkInbox()
        XCTAssertFalse(reopened.signInRefused)
        XCTAssertFalse(reopened.signInStuck)
    }

    func testThePausesBetweenTriesGrow() async {
        let messenger = FakeMessenger(), clock = Clock()
        let model = makeModel(messenger, MemoryArchive(), clock: clock)
        model.finishOnboarding()
        messenger.receiveError = AccountError.unauthorized
        for _ in 0..<600 {
            await model.checkInbox()
            clock.date.addTimeInterval(1)
        }
        XCTAssertLessThan(messenger.receives, 10, "Not once a second")
        XCTAssertGreaterThan(messenger.receives, 5, "It keeps trying")
    }

    func testAnythingButAClearSignedOutIsAPlainRefusal() {
        let accounts = ServerAccounts(baseURL: URL(string: "http://127.0.0.1:1")!, store: DirectoryKey())
        XCTAssertEqual(accounts.error(for: 401, Data(#"{"error":"signed_out"}"#.utf8)), .signedOut)
        // An older server, an empty answer, a proxy's page.
        for answer in [#"{"error":"unauthorized"}"#, "", "<html>signed_out</html>", #"{"code":"signed_out"}"#] {
            XCTAssertEqual(accounts.error(for: 401, Data(answer.utf8)), .unauthorized, answer)
        }
    }

    func testTextWaitsAndSendsItselfOnceWhenSignInWorksAgain() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive(), clock = Clock()
        let defaults = UserDefaults(suiteName: "waiting-\(UUID().uuidString)")!
        let model = makeModel(messenger, archive, clock: clock, defaults: defaults)
        model.finishOnboarding()
        let chat = try await chatWithFriend(model, messenger)
        messenger.receiveError = AccountError.unauthorized
        messenger.sendError = AccountError.unauthorized
        await model.checkInbox()
        model.send("first", to: chat)
        model.send("second", to: chat)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chat(chat)?.messages.suffix(2).map(\.status), [.sending, .sending])
        XCTAssertNil(archive.data?.forBackup().waiting)

        // Closed and opened again, still waiting. Then the server is well.
        let reopened = makeModel(messenger, archive, clock: clock, defaults: defaults)
        messenger.receiveError = nil
        messenger.sendError = nil
        messenger.sent = []
        clock.date.addTimeInterval(AppModel.longestSignInPause + 1)
        await reopened.checkInbox()
        await reopened.checkInbox()
        try await Task.sleep(for: .milliseconds(200))
        await reopened.checkInbox()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.filter { $0.0.kind == .text }.compactMap(\.0.text), ["first", "second"])
        XCTAssertEqual(reopened.chats.first?.messages.suffix(2).map(\.status), [.sent, .sent])
        XCTAssertNil(archive.data?.waiting)
    }

    func testAGroupTextWaitsForTheMembersItDidNotReach() async throws {
        let messenger = FakeMessenger()
        messenger.me = MessengerIdentity(accountID: UUID().uuidString.lowercased(), deliveryKey: Data(repeating: 1, count: 16))
        let model = makeModel(messenger, MemoryArchive())
        model.finishOnboarding()
        let direct = try await chatWithFriend(model, messenger)
        let contact = try XCTUnwrap(model.chat(direct)?.contact)
        let group = model.createGroup(name: "Trip", members: [contact])
        let groupID = try XCTUnwrap(model.chat(group)?.groupID)
        let reference = try XCTUnwrap(model.groups[groupID]?.state.reference)
        messenger.waiting = [Incoming(from: contact.accountID!, payload: Payload(kind: .groupAccept, group: reference))]
        await model.checkInbox()
        try await Task.sleep(for: .milliseconds(100))

        messenger.sendError = AccountError.unauthorized
        model.send("meet at nine", to: group)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chat(group)?.messages.last?.status, .sending)

        messenger.sendError = nil
        messenger.sent = []
        await model.checkInbox()
        try await Task.sleep(for: .milliseconds(200))
        await model.checkInbox()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.filter { $0.0.text == "meet at nine" }.count, 1)
        XCTAssertEqual(model.chat(group)?.messages.last?.status, .sent)
    }

    func testResettingTheHandleDuringARefusalKeepsTheAccount() async throws {
        let messenger = FakeMessenger(), accounts = RefusingAccounts()
        let model = makeModel(messenger, MemoryArchive(), accounts: accounts)
        model.finishOnboarding()
        _ = try await chatWithFriend(model, messenger)
        let handle = model.profile.handle
        do {
            try await model.replaceHandle()
            XCTFail("Should have been refused")
        } catch {
            XCTAssertEqual(error as? AccountError, .unauthorized)
        }
        XCTAssertEqual(accounts.forgotten, 0)
        XCTAssertEqual(model.profile.handle, handle)
        XCTAssertEqual(model.phase, .main)
        XCTAssertFalse(model.chats.isEmpty)
    }

    func testARefusedDeleteRemovesNothing() async throws {
        let messenger = FakeMessenger(), accounts = RefusingAccounts(), archive = MemoryArchive()
        let recovery = LocalRecovery(key: .generate())
        let model = makeModel(messenger, archive, recovery: recovery, accounts: accounts)
        model.finishOnboarding()
        _ = try await chatWithFriend(model, messenger)
        do {
            try await model.resetAccount()
            XCTFail("Should have been refused")
        } catch {
            XCTAssertEqual(error as? AccountError, .unauthorized)
        }
        XCTAssertTrue(recovery.hasKey)
        XCTAssertEqual(accounts.deletes, 0)
        XCTAssertEqual(model.chats.count, 1)
        XCTAssertNotNil(archive.data)
    }

    func testSetupReplacesASavedAccountOnlyWhenNothingCanBeLost() async throws {
        // A record is still there for the saved key: kept.
        var accounts = RefusingAccounts(), recovery = SetupRecovery(.success(false))
        var model = makeModel(FakeMessenger(), MemoryArchive(), recovery: recovery, accounts: accounts)
        do { try await model.claimHandle(); XCTFail("Kept") } catch { XCTAssertEqual(error as? AccountError, .unauthorized) }
        XCTAssertEqual(accounts.forgotten, 0)

        // The server can't be asked: kept, and "try again".
        accounts = RefusingAccounts()
        recovery = SetupRecovery(.failure(AccountError.server(500)))
        model = makeModel(FakeMessenger(), MemoryArchive(), recovery: recovery, accounts: accounts)
        do { try await model.claimHandle(); XCTFail("Kept") } catch { XCTAssertEqual(error as? AccountError, .unreachable) }
        XCTAssertEqual(accounts.forgotten, 0)

        // No record: replaced, and the old key leaves the device.
        accounts = RefusingAccounts()
        recovery = SetupRecovery(.success(true))
        model = makeModel(FakeMessenger(), MemoryArchive(), recovery: recovery, accounts: accounts)
        try await model.claimHandle()
        XCTAssertEqual(accounts.forgotten, 1)
        XCTAssertFalse(recovery.hasKey)
    }

    func testARestoreWhoseAnswerWasLostCannotEraseTheDevice() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive()
        let recovery = SetupRecovery(.success(false))
        let model = makeModel(messenger, archive, recovery: recovery)
        model.finishOnboarding()
        _ = try await chatWithFriend(model, messenger)
        do { try await model.restoreAccount(words: []) { _ in }; XCTFail("The answer is lost") } catch {}
        messenger.receiveError = AccountError.signedOut
        await model.checkInbox()
        XCTAssertEqual(model.phase, .main)
        XCTAssertEqual(model.chats.count, 1)

        // Trying again works, and after that a real sign-out erases as before.
        recovery.lost = false
        try await model.restoreAccount(words: []) { _ in }
        XCTAssertEqual(model.chats.count, 1, "The same account: its chats stay")
        await model.checkInbox()
        XCTAssertEqual(model.phase, .signedOut)
    }

    /// An app holding one chat, whose first restore of its own account lost the server's answer.
    private func afterALostRestore(_ messenger: FakeMessenger, _ recovery: SetupRecovery, accounts: AccountService = LocalAccounts(),
                                   defaults: UserDefaults) async throws -> AppModel {
        let model = makeModel(messenger, MemoryArchive(), recovery: recovery, accounts: accounts, defaults: defaults)
        model.finishOnboarding()
        _ = try await chatWithFriend(model, messenger)
        do { try await model.restoreAccount(words: []) { _ in }; XCTFail("The answer is lost") } catch {}
        XCTAssertTrue(defaults.bool(forKey: "restorePending"))
        return model
    }

    private func newDefaults() -> UserDefaults { UserDefaults(suiteName: "pending-\(UUID().uuidString)")! }

    func testASignInThatWorksShowsTheRestoreDidNotHappen() async throws {
        let messenger = FakeMessenger(), defaults = newDefaults()
        let model = try await afterALostRestore(messenger, SetupRecovery(.success(false)), defaults: defaults)
        await model.checkInbox()
        XCTAssertFalse(defaults.bool(forKey: "restorePending"))
        messenger.receiveError = AccountError.signedOut
        await model.checkInbox()
        XCTAssertEqual(model.phase, .signedOut, "A lost or removed device clears itself again")
    }

    func testAClearRefusalOfTheFirstAttemptLeavesNoFlag() async throws {
        for refusal in [AccountError.restoreRefused, .rateLimited(retryAfter: 5), .server(400)] {
            let defaults = newDefaults(), recovery = SetupRecovery(.success(false))
            recovery.failure = refusal
            let model = makeModel(FakeMessenger(), MemoryArchive(), recovery: recovery, defaults: defaults)
            model.finishOnboarding()
            do { try await model.restoreAccount(words: []) { _ in }; XCTFail("Refused") } catch {}
            XCTAssertFalse(defaults.bool(forKey: "restorePending"), "\(refusal)")
        }
        for unclear in [AccountError.server(500), .server(408), .unreachable] {
            let defaults = newDefaults(), recovery = SetupRecovery(.success(false))
            recovery.failure = unclear
            let model = makeModel(FakeMessenger(), MemoryArchive(), recovery: recovery, defaults: defaults)
            model.finishOnboarding()
            do { try await model.restoreAccount(words: []) { _ in }; XCTFail("No answer") } catch {}
            XCTAssertTrue(defaults.bool(forKey: "restorePending"), "\(unclear)")
        }
    }

    func testADifferentAccountOnTheDeviceEndsTheFlag() async throws {
        // Setup: a restore fails, then a new account is made.
        var defaults = newDefaults()
        let accounts = RefusingAccounts(), lost = SetupRecovery(.success(true))
        let setup = makeModel(FakeMessenger(), MemoryArchive(), recovery: lost, accounts: accounts, defaults: defaults)
        do { try await setup.restoreAccount(words: []) { _ in }; XCTFail("The answer is lost") } catch {}
        XCTAssertTrue(defaults.bool(forKey: "restorePending"))
        try await setup.claimHandle()
        XCTAssertFalse(defaults.bool(forKey: "restorePending"))

        // In the app: another account is restored.
        defaults = newDefaults()
        let recovery = SetupRecovery(.success(false))
        let model = try await afterALostRestore(FakeMessenger(), recovery, defaults: defaults)
        recovery.lost = false
        recovery.sameAccount = false
        try await model.restoreAccount(words: []) { _ in }
        XCTAssertFalse(defaults.bool(forKey: "restorePending"))
    }

    func testARefusedSecondAttemptStillProtectsTheChats() async throws {
        let messenger = FakeMessenger(), defaults = newDefaults(), recovery = SetupRecovery(.success(false))
        // The first attempt moved the account and its reply was lost. The second is refused.
        let model = try await afterALostRestore(messenger, recovery, defaults: defaults)
        recovery.failure = .restoreRefused
        do { try await model.restoreAccount(words: []) { _ in }; XCTFail("Refused") } catch {}
        XCTAssertTrue(defaults.bool(forKey: "restorePending"))
        messenger.receiveError = AccountError.signedOut
        await model.checkInbox()
        XCTAssertEqual(model.phase, .main)
        XCTAssertEqual(model.chats.count, 1)
    }

    func testDeletingWhileARestoreIsUnfinishedSaysNothingWasDeleted() async throws {
        let messenger = FakeMessenger(), accounts = RefusingAccounts(), recovery = SetupRecovery(.success(false))
        accounts.answer = .signedOut
        let model = try await afterALostRestore(messenger, recovery, accounts: accounts, defaults: newDefaults())
        do {
            try await model.resetAccount()
            XCTFail("The person has to be told")
        } catch {
            XCTAssertEqual(error as? AccountError, .unauthorized)
        }
        XCTAssertEqual(model.chats.count, 1)
        XCTAssertEqual(recovery.deletes, 0)
        XCTAssertEqual(accounts.deletes, 0)
    }

    func testStartingANewAccountClearsOnlyThisDevice() async throws {
        let messenger = FakeMessenger(), accounts = RefusingAccounts(), archive = MemoryArchive()
        let recovery = SetupRecovery(.success(false))
        let model = makeModel(messenger, archive, recovery: recovery, accounts: accounts)
        model.finishOnboarding()
        _ = try await chatWithFriend(model, messenger)
        model.startNewAccount()
        XCTAssertEqual(model.chats.count, 1, "Only offered while sign-in is refused")

        messenger.receiveError = AccountError.unauthorized
        await model.checkInbox()
        model.startNewAccount()
        XCTAssertEqual(model.phase, .onboarding)
        XCTAssertTrue(model.chats.isEmpty)
        XCTAssertFalse(model.signInRefused)
        XCTAssertFalse(recovery.hasKey)
        XCTAssertEqual(recovery.deletes, 0, "The record on the server is left alone")
        XCTAssertEqual(accounts.deletes, 0)
    }

    // MARK: Blocking

    func testBlockingRemovesTheChatAndDropsEverythingFromThem() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        _ = try await chatWithFriend(model, messenger)
        model.block(chat: model.chats[0].id)
        XCTAssertTrue(model.chats.isEmpty)
        XCTAssertTrue(model.isBlocked(friend))
        XCTAssertEqual(model.blockedPeople.first?.name, "QuietRiver")

        // Everything they send is dropped, and nothing is sent back that could tell them.
        messenger.sent = []
        messenger.waiting = [
            Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Please?")),
            Incoming(from: friend, payload: Payload(kind: .text, text: "Hello?", id: UUID().uuidString)),
            Incoming(from: friend, payload: Payload(kind: .typing, at: Date().timeIntervalSince1970)),
            Incoming(from: friend, payload: Payload(kind: .timer, expires: 30)),
        ]
        await model.checkInbox()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.requests.isEmpty && model.chats.isEmpty)
        XCTAssertTrue(messenger.sent.isEmpty, "No receipt, no acceptance, nothing")
    }

    func testABlockSurvivesClosingTheAppAndUnblockingLetsThemBackIn() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        _ = try await chatWithFriend(model, messenger)
        model.block(chat: model.chats[0].id)

        let reopened = makeModel(messenger, archive)
        XCTAssertTrue(reopened.isBlocked(friend))
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Hi"))]
        await reopened.checkInbox()
        XCTAssertTrue(reopened.requests.isEmpty, "Still blocked after a restart")

        reopened.unblock(friend)
        XCTAssertFalse(reopened.isBlocked(friend))
        XCTAssertEqual(reopened.chats.count, 1, "Unblocked: they are back in the chat list, so they can be written to")
        XCTAssertEqual(reopened.chats[0].contact?.accountID, friend)
    }

    func testAChatLeftOpenIsNotBeingReadWhileTheAppIsAway() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        model.openChatID = chatID
        model.appIsActive = false
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "While you were away", id: UUID().uuidString))]
        await model.checkInbox()
        let arrived = try XCTUnwrap(model.chat(chatID)?.messages.last)
        XCTAssertEqual(arrived.status, .delivered, "Not read: nobody was looking")
        // Back in front, with the chat still open: now it is read.
        model.appIsActive = true
        model.markRead(chatID)
        XCTAssertEqual(model.chat(chatID)?.messages.last?.status, .read)
        // And with the app in front, a message that arrives in the open chat is read at once, as before.
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Now", id: UUID().uuidString))]
        await model.checkInbox()
        XCTAssertEqual(model.chat(chatID)?.messages.last?.status, .read)
    }

    func testTheCallHistorySurvivesClosingTheApp() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        let chatID = try await chatWithFriend(model, messenger)
        let accountID = try XCTUnwrap(model.chat(chatID)?.contact?.accountID)
        model.recordCall(CallRecord(name: "Friend", tone: .violet, direction: .missed, isVideo: false, time: "9:41 AM", accountID: accountID))
        model.recordCall(CallRecord(name: "Friend", tone: .violet, direction: .outgoing, isVideo: true, time: "9:50 AM", accountID: accountID,
                                    duration: 125))
        XCTAssertEqual(model.calls.count, 2)

        // Opened again: the same calls, newest first, with what they were.
        let reopened = makeModel(messenger, archive)
        XCTAssertEqual(reopened.calls.count, 2)
        XCTAssertEqual(reopened.calls.map(\.direction), [.outgoing, .missed])
        XCTAssertEqual(reopened.calls.first?.duration, 125)
        XCTAssertEqual(reopened.calls.first?.isVideo, true)
        XCTAssertEqual(reopened.calls.first?.accountID, accountID)
    }

    func testTheCallHistoryKeepsTheLastHundred() async throws {
        let model = makeModel(FakeMessenger(), MemoryArchive())
        for index in 0..<(AppModel.callHistoryLimit + 20) {
            model.recordCall(CallRecord(name: "Call \(index)", tone: .violet, direction: .incoming, isVideo: false, time: ""))
        }
        XCTAssertEqual(model.calls.count, AppModel.callHistoryLimit)
        XCTAssertEqual(model.calls.first?.name, "Call \(AppModel.callHistoryLimit + 19)", "Newest first")
    }

    func testDeletingAllMessagesEmptiesTheChatButKeepsIt() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        model.send("one", to: chatID)
        model.send("two", to: chatID)
        XCTAssertFalse(model.chat(chatID)!.messages.isEmpty)
        model.deleteAllMessages(in: chatID)
        XCTAssertNotNil(model.chat(chatID), "The chat stays")
        XCTAssertTrue(model.chat(chatID)!.messages.isEmpty)
        XCTAssertEqual(model.chat(chatID)!.preview, "")
    }

    func testUnblockingBringsTheChatBackEmpty() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        _ = try await chatWithFriend(model, messenger)
        model.block(chat: model.chats[0].id)
        XCTAssertTrue(model.chats.isEmpty)

        model.unblock(friend)
        XCTAssertFalse(model.isBlocked(friend))
        XCTAssertEqual(model.chats.count, 1, "Without the chat there is no way to reach them again")
        XCTAssertEqual(model.chats[0].contact?.accountID, friend)
        XCTAssertTrue(model.chats[0].messages.isEmpty, "What was said before is gone")
        // Unblocking twice doesn't make a second chat.
        model.unblock(friend)
        XCTAssertEqual(model.chats.count, 1)
    }

    func testBlockingARequestRemovesItAndBlocksThem() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "Stranger", text: "Buy now"))]
        await model.checkInbox()
        model.block(model.requests[0])
        XCTAssertTrue(model.requests.isEmpty)
        XCTAssertTrue(model.isBlocked(friend))
    }

    func testRecordsMadeBeforeBlockingStillOpen() throws {
        let old = #"{"displayName":"A","handle":"a.bcdf1234","contacts":[],"settings":{"readReceipts":true,"typingIndicators":true,"defaultTimer":"off","hideInSwitcher":false,"appLock":false,"maximumPrivacy":false}}"#
        let content = try JSONDecoder().decode(AccountRecord.Content.self, from: Data(old.utf8))
        XCTAssertNil(content.blocked)
    }

    // MARK: Reporting

    func testAReportCarriesOnlyWhatWasChosen() async throws {
        let messenger = FakeMessenger(), reports = LocalReports()
        let model = makeModel(messenger, MemoryArchive(), reports: reports)
        let chatID = try await chatWithFriend(model, messenger)
        for index in 1...7 {
            messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "msg \(index)", id: UUID().uuidString))]
            await model.checkInbox()
        }
        model.send("my own words", to: chatID)

        try await model.report(chat: chatID, reason: .scam, note: "Wants gift cards", includeMessages: true, alsoBlock: false)
        let report = try XCTUnwrap(reports.sent.last)
        XCTAssertEqual(report.accountID, friend)
        XCTAssertEqual(report.reason, .scam)
        XCTAssertEqual(Array(report.messages.suffix(3)), ["Them: msg 6", "Them: msg 7", "You: my own words"], "Both sides, oldest first, labelled")
        XCTAssertLessThanOrEqual(report.messages.count, 20)
        XCTAssertFalse(model.isBlocked(friend), "Reported only")

        try await model.report(chat: chatID, reason: .spam, note: "", includeMessages: false, alsoBlock: true)
        XCTAssertEqual(reports.sent.last?.messages, [], "Messages are left out when the box is off")
        XCTAssertTrue(model.isBlocked(friend))
        XCTAssertTrue(model.chats.isEmpty)
    }

    func testAReportThatFailsChangesNothing() async throws {
        let messenger = FakeMessenger(), reports = LocalReports()
        let model = makeModel(messenger, MemoryArchive(), reports: reports)
        let chatID = try await chatWithFriend(model, messenger)
        reports.failure = AccountError.unreachable
        do {
            try await model.report(chat: chatID, reason: .spam, note: "", includeMessages: true, alsoBlock: true)
            XCTFail("Should have failed")
        } catch {}
        XCTAssertFalse(model.isBlocked(friend))
        XCTAssertEqual(model.chats.count, 1, "The chat, and so the evidence, is still there to try again")
    }

    func testReportingARequestSendsItsMessageAndBlocks() async throws {
        let messenger = FakeMessenger(), reports = LocalReports()
        let model = makeModel(messenger, MemoryArchive(), reports: reports)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "Stranger", text: "Send money"))]
        await model.checkInbox()
        try await model.report(request: model.requests[0], reason: .scam, note: "", includeMessages: true)
        XCTAssertEqual(reports.sent.last?.messages, ["Them: Send money"])
        XCTAssertTrue(model.requests.isEmpty)
        XCTAssertTrue(model.isBlocked(friend))
    }

    // MARK: Deleting messages

    private func sentMessage(_ model: AppModel, _ messenger: FakeMessenger, in chatID: Chat.ID, _ text: String = "oops") async throws -> Message.ID {
        model.send(text, to: chatID)
        try await Task.sleep(for: .milliseconds(100))
        return model.chat(chatID)!.messages.last!.id
    }

    func testDeleteForEveryoneAsksTheirPhoneAndLeavesANote() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        let id = try await sentMessage(model, messenger, in: chatID)
        messenger.sent = []

        try await model.deleteForEveryone(id, in: chatID)
        XCTAssertEqual(messenger.sent.last?.0.kind, .delete)
        XCTAssertEqual(messenger.sent.last?.0.ids, [id.uuidString])
        XCTAssertEqual(model.chats[0].messages.last?.body, .deleted)
        XCTAssertEqual(model.chats[0].preview, "This message was deleted")
    }

    func testDeleteForEveryoneIsOnlyForYourOwnRecentMessages() async throws {
        let messenger = FakeMessenger(), clock = Clock()
        let model = makeModel(messenger, MemoryArchive(), clock: clock)
        let chatID = try await chatWithFriend(model, messenger)
        let id = try await sentMessage(model, messenger, in: chatID)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "theirs", id: UUID().uuidString))]
        await model.checkInbox()

        let mine = model.chats[0].messages.first { $0.id == id }!
        let theirs = model.chats[0].messages.last!
        XCTAssertTrue(model.canDeleteForEveryone(mine))
        XCTAssertFalse(model.canDeleteForEveryone(theirs), "Only your own")
        clock.date.addTimeInterval(24 * 3600 - 60)
        XCTAssertTrue(model.canDeleteForEveryone(mine))
        clock.date.addTimeInterval(120)
        XCTAssertFalse(model.canDeleteForEveryone(mine), "Not after 24 hours")
    }

    func testAFailedDeleteForEveryoneLeavesTheMessageAlone() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        let id = try await sentMessage(model, messenger, in: chatID, "still here")
        messenger.sendError = AccountError.unreachable
        do {
            try await model.deleteForEveryone(id, in: chatID)
            XCTFail("Should have failed")
        } catch {}
        XCTAssertEqual(model.chats[0].messages.last?.body, .text("still here"), "It must not look deleted when it isn't")
    }

    func testTheirDeleteNoticeRemovesOnlyTheirOwnMessages() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        let mine = try await sentMessage(model, messenger, in: chatID, "mine")
        let theirID = UUID().uuidString
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "take this back", id: theirID))]
        await model.checkInbox()

        // They ask to delete their message and, trying their luck, ours too.
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .delete, ids: [theirID, mine.uuidString]))]
        await model.checkInbox()
        let messages = model.chats[0].messages
        XCTAssertEqual(messages.first { $0.id == UUID(uuidString: theirID) }?.body, .deleted)
        XCTAssertEqual(messages.first { $0.id == mine }?.body, .text("mine"), "Nobody can delete your messages")
    }

    func testDeleteForMeRemovesItHereAndTellsNobody() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "first", id: UUID().uuidString))]
        await model.checkInbox()
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "second", id: UUID().uuidString))]
        await model.checkInbox()
        messenger.sent = []

        model.deleteForMe(model.chats[0].messages.last!.id, in: chatID)
        XCTAssertFalse(model.chats[0].messages.contains { $0.body == .text("second") })
        XCTAssertEqual(model.chats[0].preview, "first")
        XCTAssertTrue(messenger.sent.isEmpty)
    }

    func testADeletedNoteSurvivesClosingTheApp() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        let chatID = try await chatWithFriend(model, messenger)
        let id = try await sentMessage(model, messenger, in: chatID)
        try await model.deleteForEveryone(id, in: chatID)
        let reopened = makeModel(messenger, archive)
        XCTAssertEqual(reopened.chats[0].messages.last?.body, .deleted)
        XCTAssertTrue(reopened.chats[0].messages.last?.outgoing ?? false)
    }

    // MARK: Reactions

    /// A chat in which the friend has said one thing.
    private func chatWithTheirMessage(_ model: AppModel, _ messenger: FakeMessenger, _ text: String = "Original text")
        async throws -> (chat: Chat.ID, theirs: Message.ID) {
        let chatID = try await chatWithFriend(model, messenger)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: text, id: UUID().uuidString))]
        await model.checkInbox()
        return (chatID, model.chat(chatID)!.messages.last!.id)
    }

    func testReactingShowsSendsAndTogglesOff() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let (chatID, theirs) = try await chatWithTheirMessage(model, messenger)
        messenger.sent = []

        model.react("👍", to: theirs, in: chatID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chats[0].messages.last?.reactions, [Message.Reaction(emoji: "👍", mine: true)])
        XCTAssertEqual(model.chats[0].messages.last?.reactionLabel, "👍")
        XCTAssertEqual(messenger.sent.last?.0.kind, .react)
        XCTAssertEqual(messenger.sent.last?.0.text, "👍")
        XCTAssertEqual(messenger.sent.last?.0.id, theirs.uuidString)

        // A different one replaces it.
        model.react("❤️", to: theirs, in: chatID)
        XCTAssertEqual(model.chats[0].messages.last?.reactions.map(\.emoji), ["❤️"])

        // The same one again takes it away, and says so.
        model.react("❤️", to: theirs, in: chatID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.chats[0].messages.last?.reactions.isEmpty ?? false)
        XCTAssertEqual(messenger.sent.last?.0.text, "", "An empty reaction takes it back")
    }

    func testTheirReactionIsShownAndReplacedNotPiledUp() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        let mine = try await sentMessage(model, messenger, in: chatID, "hello")

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .react, text: "😂", id: mine.uuidString))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].messages.last?.reactions, [Message.Reaction(emoji: "😂", mine: false)])

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .react, text: "🙏", id: mine.uuidString))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].messages.last?.reactions.map(\.emoji), ["🙏"], "Their last one replaces the first")

        // Both of you the same: counted together.
        model.react("🙏", to: mine, in: chatID)
        XCTAssertEqual(model.chats[0].messages.last?.reactionLabel, "🙏 2")

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .react, text: "", id: mine.uuidString))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].messages.last?.reactions.map(\.mine), [true], "An empty one takes theirs away")
    }

    func testReactionsToNothingAreIgnored() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        let mine = try await sentMessage(model, messenger, in: chatID, "hello")
        try await model.deleteForEveryone(mine, in: chatID)
        messenger.waiting = [
            Incoming(from: friend, payload: Payload(kind: .react, text: "👍", id: UUID().uuidString)),
            Incoming(from: friend, payload: Payload(kind: .react, text: "👍", id: mine.uuidString)),
            Incoming(from: friend, payload: Payload(kind: .react, text: String(repeating: "x", count: 50), id: mine.uuidString)),
        ]
        await model.checkInbox()
        XCTAssertTrue(model.chats[0].messages.allSatisfy { $0.reactions.isEmpty })
    }

    // MARK: Replies

    func testAReplyCarriesAShortCopyOfWhatItAnswers() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let long = String(repeating: "a", count: 300)
        let (chatID, theirs) = try await chatWithTheirMessage(model, messenger, long)
        messenger.sent = []

        model.send("My answer", to: chatID, replyingTo: theirs)
        try await Task.sleep(for: .milliseconds(100))
        let reply = try XCTUnwrap(model.chats[0].messages.last)
        XCTAssertEqual(reply.quote?.author, "QuietRiver")
        XCTAssertEqual(reply.quote?.text.count, 140, "Only a short piece goes along")
        let payload = try XCTUnwrap(messenger.sent.last?.0)
        XCTAssertEqual(payload.quoteID, theirs.uuidString)
        XCTAssertEqual(payload.quoteMine, false)
        XCTAssertEqual(payload.quoteText?.count, 140)

        // Answering your own message.
        model.send("And another thing", to: chatID, replyingTo: reply.id)
        XCTAssertEqual(model.chats[0].messages.last?.quote?.author, "You")
    }

    func testTheirReplyShowsWhoWroteWhatTheyAnswered() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        let mine = try await sentMessage(model, messenger, in: chatID, "my question")

        // They answer my message: from their side that is not theirs.
        messenger.waiting = [Incoming(from: friend, payload: Payload(
            kind: .text, text: "my answer", id: UUID().uuidString, quoteID: mine.uuidString, quoteText: "my question", quoteMine: false))]
        await model.checkInbox()
        // The quote also says which message it answers, so a tap on it can go there.
        XCTAssertEqual(model.chats[0].messages.last?.quote, Message.Quote(author: "You", text: "my question", id: mine))

        // They answer themselves.
        let earlier = UUID()
        messenger.waiting = [Incoming(from: friend, payload: Payload(
            kind: .text, text: "also", id: UUID().uuidString, quoteID: earlier.uuidString, quoteText: "earlier", quoteMine: true))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].messages.last?.quote, Message.Quote(author: "QuietRiver", text: "earlier", id: earlier))
    }

    // MARK: Editing

    func testEditingSendsFirstThenChangesAndMarksIt() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        let id = try await sentMessage(model, messenger, in: chatID, "I'll be ther")
        messenger.sent = []

        try await model.edit(id, to: "I'll be there", in: chatID)
        XCTAssertEqual(messenger.sent.last?.0.kind, .edit)
        XCTAssertEqual(messenger.sent.last?.0.text, "I'll be there")
        XCTAssertEqual(messenger.sent.last?.0.id, id.uuidString)
        let message = try XCTUnwrap(model.chats[0].messages.last)
        XCTAssertEqual(message.body, .text("I'll be there"))
        XCTAssertTrue(message.edited)
        XCTAssertEqual(message.editCount, 1)
        XCTAssertEqual(model.chats[0].preview, "I'll be there")
    }

    func testEditingHasLimits() async throws {
        let messenger = FakeMessenger(), clock = Clock()
        let model = makeModel(messenger, MemoryArchive(), clock: clock)
        let chatID = try await chatWithFriend(model, messenger)
        let id = try await sentMessage(model, messenger, in: chatID, "v0")

        // Ten edits, then no more.
        for version in 1...10 { try await model.edit(id, to: "v\(version)", in: chatID) }
        XCTAssertFalse(model.canEdit(model.chats[0].messages.last!))
        try await model.edit(id, to: "v11", in: chatID)
        XCTAssertEqual(model.chats[0].messages.last?.body, .text("v10"))

        // Nothing empty, nothing unchanged, nothing after 24 hours.
        let fresh = try await sentMessage(model, messenger, in: chatID, "fresh")
        try await model.edit(fresh, to: "   ", in: chatID)
        XCTAssertEqual(model.chats[0].messages.last?.body, .text("fresh"))
        clock.date.addTimeInterval(24 * 3600 + 60)
        XCTAssertFalse(model.canEdit(model.chats[0].messages.last!), "Not after 24 hours")
    }

    func testOnlyYourOwnMessagesCanBeEdited() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let (chatID, theirs) = try await chatWithTheirMessage(model, messenger)
        XCTAssertFalse(model.canEdit(model.chats[0].messages.first { $0.id == theirs }!))
        messenger.sent = []
        try await model.edit(theirs, to: "tampered", in: chatID)
        XCTAssertTrue(messenger.sent.isEmpty)
    }

    func testAnEditThatCannotBeSentChangesNothing() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        let id = try await sentMessage(model, messenger, in: chatID, "original")
        messenger.sendError = AccountError.unreachable
        do {
            try await model.edit(id, to: "changed", in: chatID)
            XCTFail("Should have failed")
        } catch {}
        XCTAssertEqual(model.chats[0].messages.last?.body, .text("original"))
        XCTAssertFalse(model.chats[0].messages.last?.edited ?? true)
    }

    func testTheirEditChangesTheirMessageOnly() async throws {
        let messenger = FakeMessenger(), clock = Clock()
        let model = makeModel(messenger, MemoryArchive(), clock: clock)
        let chatID = try await chatWithFriend(model, messenger)
        let mine = try await sentMessage(model, messenger, in: chatID, "mine")
        let theirID = UUID().uuidString
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "thier message", id: theirID))]
        await model.checkInbox()

        messenger.waiting = [
            Incoming(from: friend, payload: Payload(kind: .edit, text: "their message", id: theirID)),
            Incoming(from: friend, payload: Payload(kind: .edit, text: "tampered", id: mine.uuidString)),
        ]
        await model.checkInbox()
        let theirs = try XCTUnwrap(model.chats[0].messages.first { $0.id == UUID(uuidString: theirID) })
        XCTAssertEqual(theirs.body, .text("their message"))
        XCTAssertTrue(theirs.edited)
        XCTAssertEqual(model.chats[0].messages.first { $0.id == mine }?.body, .text("mine"), "Nobody can edit your messages")
        XCTAssertEqual(model.chats[0].preview, "their message")

        // After 24 hours an edit, or a delete, is refused.
        clock.date.addTimeInterval(24 * 3600 + 60)
        messenger.waiting = [
            Incoming(from: friend, payload: Payload(kind: .edit, text: "much later", id: theirID)),
            Incoming(from: friend, payload: Payload(kind: .delete, ids: [theirID])),
        ]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].messages.first { $0.id == UUID(uuidString: theirID) }?.body, .text("their message"))
    }

    func testRepliesReactionsAndEditsSurviveClosingTheApp() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        let (chatID, theirs) = try await chatWithTheirMessage(model, messenger, "question")
        model.send("answer", to: chatID, replyingTo: theirs)
        try await Task.sleep(for: .milliseconds(100))
        let answer = model.chats[0].messages.last!.id
        try await model.edit(answer, to: "better answer", in: chatID)
        model.react("🙏", to: theirs, in: chatID)

        let reopened = makeModel(messenger, archive)
        let messages = reopened.chats[0].messages
        XCTAssertEqual(messages.first { $0.id == answer }?.quote, Message.Quote(author: "QuietRiver", text: "question", id: theirs))
        XCTAssertEqual(messages.first { $0.id == answer }?.edited, true)
        XCTAssertEqual(messages.first { $0.id == answer }?.editCount, 1)
        XCTAssertEqual(messages.first { $0.id == theirs }?.reactions, [Message.Reaction(emoji: "🙏", mine: true)])
    }

    // MARK: Safety numbers in the app

    func testAChangedKeyIsFlaggedOnceAndVerifyingClearsTheFlag() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        model.setVerified(true, for: chatID)
        XCTAssertEqual(model.chats[0].contact?.verified, true)

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .identityChanged))]
        await model.checkInbox()
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .identityChanged))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].contact?.safetyNumberChanged, true)
        XCTAssertEqual(model.chats[0].contact?.verified, false, "No longer verified")
        XCTAssertEqual(model.chats[0].messages.filter { $0.body == .safetyNumberChanged }.count, 1, "Said once")

        model.setVerified(true, for: chatID)
        XCTAssertEqual(messenger.verifiedKeys[friend], true, "Remembered, so the key is never forgotten")
        XCTAssertEqual(model.chats[0].contact?.safetyNumberChanged, false)
    }

    func testARefusedRepeatIsSaidAndAskedForWithoutStartingOver() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await befriendForUnreadableTests(model, messenger)
        messenger.sent = []
        let before = model.chats[0].messages.count

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .repeatRefused))]
        await model.checkInbox()
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertTrue(messenger.sessionsReset.isEmpty, "The conversation is left as it is")
        XCTAssertEqual(messenger.sent.filter { $0.0.kind == .retryRequest }.map(\.1), [friend])
        XCTAssertEqual(model.chats[0].messages.count, before + 1)
        guard case .notice(let note) = model.chats[0].messages.last?.body else { return XCTFail("No note") }
        XCTAssertTrue(note.contains("couldn't be opened"))
    }

    func testDeletingAChatSaysWhetherItsKeyWasVerifiedByHand() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        model.setVerified(true, for: chatID)
        model.deleteChat(chatID)
        XCTAssertEqual(messenger.deletedChats[friend], true)
    }

    func testASendRefusedForAChangedKeyFlagsTheChat() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let chatID = try await chatWithFriend(model, messenger)
        messenger.sendError = AccountError.safetyNumberChanged
        model.send("hello?", to: chatID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chats[0].messages.first { $0.body == .text("hello?") }?.status, .failed)
        XCTAssertEqual(model.chats[0].contact?.safetyNumberChanged, true)
        XCTAssertTrue(model.chats[0].messages.contains { $0.body == .safetyNumberChanged }, "The chat says why")
    }

    func testVerifiedStaysVerifiedAfterClosingTheApp() async throws {
        let messenger = FakeMessenger(), archive = MemoryArchive()
        let model = makeModel(messenger, archive)
        let chatID = try await chatWithFriend(model, messenger)
        model.setVerified(true, for: chatID)
        XCTAssertEqual(makeModel(messenger, archive).chats[0].contact?.verified, true)
    }

    // MARK: Display name

    private func chatWith(_ other: String, _ model: AppModel, _ messenger: FakeMessenger, name: String) async {
        messenger.waiting = [Incoming(from: other, payload: Payload(kind: .request, name: name, text: "Hi"))]
        await model.checkInbox()
        model.accept(model.requests.first { $0.accountID == other }!)
    }

    func testChangingYourNameTellsThePeopleWhoKnowYou() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let second = UUID().uuidString.lowercased(), blocked = UUID().uuidString.lowercased(), asked = UUID().uuidString.lowercased()
        await chatWith(friend, model, messenger, name: "QuietRiver")
        await chatWith(second, model, messenger, name: "MapleFox")
        await chatWith(blocked, model, messenger, name: "BraveEagle")
        model.block(chat: model.chats.first { $0.contact?.accountID == blocked }!.id)
        // Someone we only sent a request to is not told.
        try await model.sendRequest(to: HandleLookup(name: "Pending", tone: .amber, age: .new, accountID: asked),
                                    handle: "pending.bcdf1234", text: "Hi")
        model.finishOnboarding()
        try await Task.sleep(for: .milliseconds(100))
        messenger.sent = []

        model.profile.displayName = "Brand New"
        try await Task.sleep(for: .milliseconds(150))
        let notices = messenger.sent.filter { $0.0.kind == .profile }
        XCTAssertEqual(Set(notices.map { $0.1 }), [friend, second], "Chats yes, blocked and pending no")
        XCTAssertTrue(notices.allSatisfy { $0.0.name == "Brand New" })
    }

    func testNothingIsSentWhenTheNameDidNotChange() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await chatWith(friend, model, messenger, name: "QuietRiver")
        model.finishOnboarding()
        try await Task.sleep(for: .milliseconds(100))
        messenger.sent = []
        model.profile.displayName = model.profile.displayName
        model.resetHandle()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(messenger.sent.filter { $0.0.kind == .profile }.isEmpty)
    }

    func testTheirNewNameReachesYouButYourNicknameStays() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await chatWith(friend, model, messenger, name: "QuietRiver")
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .profile, name: "  Calm Lake "))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].contact?.name, "Calm Lake")
        XCTAssertEqual(model.chats[0].title, "Calm Lake")
        XCTAssertEqual(model.chats[0].shownName, "Calm Lake")

        model.updateContact(in: model.chats[0].id) { $0.nickname = "Mom" }
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .profile, name: "Deep River"))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].contact?.name, "Deep River")
        XCTAssertEqual(model.chats[0].shownName, "Mom", "Your own label for them wins")
    }

    func testBadNamesAreIgnored() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await chatWith(friend, model, messenger, name: "QuietRiver")
        for bad in ["", "   ", String(repeating: "x", count: 41), "\u{200B}\u{202E}"] {
            messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .profile, name: bad))]
            await model.checkInbox()
        }
        XCTAssertEqual(model.chats[0].contact?.name, "QuietRiver")
    }

    func testANewNameReachesSomeoneWhoseChatYouDeleted() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await chatWith(friend, model, messenger, name: "QuietRiver")
        model.deleteChat(model.chats[0].id)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .profile, name: "Calm Lake"))]
        await model.checkInbox()
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "hello again", id: UUID().uuidString))]
        await model.checkInbox()
        XCTAssertEqual(model.chats[0].contact?.name, "Calm Lake", "The chat that reopens has the new name")
    }

    // MARK: Notifications

    func testOnlyMessagesAPersonWantsAnAlertForAreMarkedUrgent() {
        let urgent: [Payload.Kind] = [.request, .accept, .text, .edit, .react]
        let quiet: [Payload.Kind] = [.typing, .typingStopped, .delivered, .read, .timer, .delete, .profile, .identityChanged]
        XCTAssertTrue(urgent.allSatisfy(\.notifies))
        XCTAssertTrue(quiet.allSatisfy { !$0.notifies })
    }

    func testTheSendBodyCarriesTheUrgentFlag() throws {
        for urgent in [true, false] {
            let body = ServerMessenger.sendBody(to: "abc", copies: [["deviceNumber": 1, "envelope": "AA=="]], urgent: urgent)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["urgent"] as? Bool, urgent)
            XCTAssertEqual(json["accountId"] as? String, "abc")
        }
    }

    private func readyModel(_ messenger: FakeMessenger) -> AppModel {
        let model = makeModel(messenger, MemoryArchive())
        model.finishOnboarding()
        model.pushSandbox = true
        return model
    }

    func testThePushTokenIsSentOnceAndAgainWhenItChanges() async throws {
        let messenger = FakeMessenger()
        let model = readyModel(messenger)
        let first = Data(repeating: 1, count: 32), second = Data(repeating: 2, count: 32)
        model.pushTokenArrived(first)
        try await Task.sleep(for: .milliseconds(100))
        model.pushTokenArrived(first)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.pushTokens.count, 1, "The same token is not sent twice")
        XCTAssertEqual(messenger.pushTokens[0].token, first)
        XCTAssertTrue(messenger.pushTokens[0].sandbox)
        model.pushTokenArrived(second)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.pushTokens.map(\.token), [first, second])
    }

    func testNoTokenIsSentBeforeSetupIsDone() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        model.pushTokenArrived(Data(repeating: 1, count: 32))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(messenger.pushTokens.isEmpty)
    }

    func testMaximumPrivacyTakesTheTokenOffTheServerAndStopsApplePush() async throws {
        let messenger = FakeMessenger()
        let model = readyModel(messenger)
        var registered = 0, unregistered = 0
        model.registerForPush = { registered += 1 }
        model.unregisterFromPush = { unregistered += 1 }
        model.pushTokenArrived(Data(repeating: 1, count: 32))
        try await Task.sleep(for: .milliseconds(100))

        model.maximumPrivacy = true
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(unregistered, 1)
        XCTAssertNil(messenger.pushTokens.last?.token, "The server is told to forget the token")
        // While it is on, a token that arrives is not sent.
        let before = messenger.pushTokens.count
        model.pushTokenArrived(Data(repeating: 3, count: 32))
        model.startPush()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.pushTokens.count, before)
        XCTAssertEqual(registered, 0)

        // Turning it off asks Apple again, and the token goes back.
        model.maximumPrivacy = false
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(registered, 1)
        XCTAssertEqual(messenger.pushTokens.last?.token, Data(repeating: 3, count: 32))
    }

    func testOpeningTheAppAsksAppleForAToken() async throws {
        let messenger = FakeMessenger()
        let model = readyModel(messenger)
        var registered = 0
        model.registerForPush = { registered += 1 }
        model.startPush()
        XCTAssertEqual(registered, 1)
    }

    // MARK: What outsiders send

    func testAContactCannotCrashOrSpoofTheAppWithAHostileMessage() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        model.finishOnboarding()
        await chatWith(friend, model, messenger, name: "QuietRiver")
        let hostile: [Payload] = [
            Payload(kind: .timer, expires: 1e300), Payload(kind: .timer, expires: .nan), Payload(kind: .timer, expires: .infinity),
            Payload(kind: .timer, expires: -5), Payload(kind: .text, text: "x", id: UUID().uuidString, expires: .greatestFiniteMagnitude),
            Payload(kind: .profile, name: "\u{202E}Evil\u{200B}"), Payload(kind: .profile, name: String(repeating: "N", count: 10_000)),
            Payload(kind: .react, text: String(repeating: "👍", count: 100), id: UUID().uuidString),
            Payload(kind: .delivered, ids: (0..<5_000).map { _ in UUID().uuidString }),
            Payload(kind: .read, ids: ["", "x", "../../..", String(repeating: "9", count: 100_000)]),
            Payload(kind: .text, text: String(repeating: "\u{0}\u{202E}😀", count: 50_000), id: "not-a-uuid"),
            Payload(kind: .edit, text: String(repeating: "e", count: 100_000), id: UUID().uuidString),
            Payload(kind: .delete, ids: [String(repeating: "z", count: 1_000_000)]),
            Payload(kind: .typing, at: .infinity), Payload(kind: .typing, at: .nan),
        ]
        for payload in hostile {
            messenger.waiting = [Incoming(from: friend, payload: payload)]
            await model.checkInbox()
        }
        XCTAssertEqual(model.chats.count, 1, "Still there, and still working")
        // The chat's timer is a real, bounded value.
        XCTAssertLessThanOrEqual(model.chats[0].disappearing.seconds ?? 0, DisappearingTimer.longest)
        _ = model.chats[0].disappearing.label
        _ = model.chats[0].disappearing.stored
        // The name the contact set is plain.
        XCTAssertNotEqual(model.chats[0].contact?.name, String(repeating: "N", count: 10_000))
        XCTAssertFalse(model.chats[0].contact?.name.contains("\u{202E}") ?? true)
        // And an ordinary message afterwards still arrives.
        let id = UUID().uuidString
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "all good", id: id))]
        await model.checkInbox()
        XCTAssertTrue(model.chats[0].messages.contains { $0.id.uuidString == id })
    }

    func testARequestFromAStrangerShowsAPlainNameAndPlainText() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        model.finishOnboarding()
        let stranger = UUID().uuidString.lowercased()
        messenger.waiting = [Incoming(from: stranger, payload: Payload(kind: .request, name: "\u{202E}Bank\u{200B} Support", text: "click\u{0} here\u{202E}"))]
        await model.checkInbox()
        XCTAssertEqual(model.requests.first?.name, "Bank Support")
        XCTAssertEqual(model.requests.first?.firstMessage, "click here")
        // No usable name: still shown, with a plain stand-in.
        let second = UUID().uuidString.lowercased()
        messenger.waiting = [Incoming(from: second, payload: Payload(kind: .request, name: "\u{200B}\u{202E}", text: "hi"))]
        await model.checkInbox()
        XCTAssertEqual(model.requests.first { $0.accountID == second }?.name, "Someone")
    }

    func testMessagesOverTheLimitAreNotSent() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        model.finishOnboarding()
        await chatWith(friend, model, messenger, name: "QuietRiver")
        try await Task.sleep(for: .milliseconds(100))
        messenger.sent = []
        let before = model.chats[0].messages.count
        model.send(String(repeating: "a", count: 2_049), to: model.chats[0].id)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(messenger.sent.filter { $0.0.kind == .text }.isEmpty)
        XCTAssertEqual(model.chats[0].messages.count, before)
        model.send(String(repeating: "a", count: 2_048), to: model.chats[0].id)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.filter { $0.0.kind == .text }.count, 1)

        let person = HandleLookup(name: "Pending", tone: .amber, age: .new, accountID: UUID().uuidString.lowercased())
        do {
            try await model.sendRequest(to: person, handle: "pending.bcdf1234", text: String(repeating: "a", count: 2_049))
            XCTFail("A request over the limit should be refused")
        } catch AccountError.messageTooLong {}
        let sentID = model.chats[0].messages[0].id
        _ = sentID
    }

    // MARK: Messages that never arrived

    func testAMessageThatNeverArrivedIsOfferedAgainAfterFortyFiveDays() async throws {
        let messenger = FakeMessenger(), clock = Clock()
        let model = makeModel(messenger, MemoryArchive(), clock: clock)
        model.finishOnboarding()
        await chatWith(friend, model, messenger, name: "QuietRiver")
        let chatID = model.chats[0].id
        model.send("Are you there?", to: chatID)
        try await Task.sleep(for: .milliseconds(100))
        let message = try XCTUnwrap(model.chats[0].messages.last { $0.outgoing })
        XCTAssertEqual(message.status, .sent)
        XCTAssertFalse(model.needsResend(message), "Not yet: it is still waiting for them")

        clock.date.addTimeInterval(44 * 86_400)
        XCTAssertFalse(model.needsResend(message))
        clock.date.addTimeInterval(3 * 86_400)
        XCTAssertTrue(model.neverArrived(message))
        XCTAssertTrue(model.needsResend(message))

        messenger.sent = []
        model.resend(message.id, in: chatID)
        try await Task.sleep(for: .milliseconds(100))
        let again = try XCTUnwrap(messenger.sent.first { $0.0.kind == .text })
        XCTAssertEqual(again.0.id, message.id.uuidString, "The same message, not a new one")
        XCTAssertEqual(again.0.text, "Are you there?")
        let after = try XCTUnwrap(model.chats[0].messages.first { $0.id == message.id })
        XCTAssertEqual(after.status, .sent)
        XCTAssertFalse(model.needsResend(after), "The 45 days start over")
    }

    func testADeliveredMessageIsNeverOfferedAgain() async throws {
        let messenger = FakeMessenger(), clock = Clock()
        let model = makeModel(messenger, MemoryArchive(), clock: clock)
        model.finishOnboarding()
        await chatWith(friend, model, messenger, name: "QuietRiver")
        let chatID = model.chats[0].id
        model.send("Hi", to: chatID)
        try await Task.sleep(for: .milliseconds(100))
        let id = try XCTUnwrap(model.chats[0].messages.last { $0.outgoing }?.id)
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .delivered, ids: [id.uuidString]))]
        await model.checkInbox()
        clock.date.addTimeInterval(90 * 86_400)
        XCTAssertFalse(model.needsResend(try XCTUnwrap(model.chats[0].messages.first { $0.id == id })))
    }

    func testAFailedMessageCanBeSentAgain() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        model.finishOnboarding()
        await chatWith(friend, model, messenger, name: "QuietRiver")
        let chatID = model.chats[0].id
        messenger.sendError = AccountError.unreachable
        model.send("Won't go", to: chatID)
        try await Task.sleep(for: .milliseconds(100))
        let failed = try XCTUnwrap(model.chats[0].messages.last { $0.outgoing })
        XCTAssertEqual(failed.status, .failed)
        XCTAssertTrue(model.needsResend(failed))
        messenger.sendError = nil
        model.resend(failed.id, in: chatID)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.chats[0].messages.first { $0.id == failed.id }?.status, .sent)
    }

    func testAMessageSentAgainIsShownOnceAndStillConfirmed() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        model.finishOnboarding()
        await chatWith(friend, model, messenger, name: "QuietRiver")
        let id = UUID().uuidString
        for _ in 0..<2 {
            messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Once only", id: id))]
            await model.checkInbox()
        }
        XCTAssertEqual(model.chats[0].messages.filter { $0.id.uuidString == id }.count, 1)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.filter { $0.0.kind == .delivered && ($0.0.ids ?? []).contains(id) }.count, 2,
                       "Told twice, so the sender's message is marked delivered even if the first notice was lost")
    }

    // MARK: Messages read while the app was closed

    func testMessagesReadWhileClosedShowWithoutAskingTheServer() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        model.finishOnboarding()
        await chatWith(friend, model, messenger, name: "QuietRiver")
        messenger.sent = []
        let id = UUID().uuidString
        messenger.preRead = [Incoming(from: friend, payload: Payload(kind: .text, text: "while you were out", id: id))]
        // Nothing is waiting on the server: the message is already on the phone.
        messenger.waiting = []

        model.applyWaiting()
        XCTAssertEqual(model.chats[0].preview, "while you were out")
        XCTAssertEqual(model.chats[0].unread, 1)
        // Doing it again adds nothing, and the sender is told it arrived.
        model.applyWaiting()
        XCTAssertEqual(model.chats[0].messages.filter { $0.id.uuidString == id }.count, 1)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(messenger.sent.filter { $0.0.kind == .delivered }.count, 1)
    }

    func testNothingHappensBeforeSetupIsDone() {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        messenger.preRead = [Incoming(from: friend, payload: Payload(kind: .text, text: "x", id: UUID().uuidString))]
        model.applyWaiting()
        XCTAssertEqual(messenger.preRead.count, 1, "Left for later")
    }

    // MARK: Names for alerts

    func testTheAlertNameListFollowsTheChats() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/directory.json")
        let store = NotificationDirectoryStore(file: file, vault: LocalVault(keyStore: DirectoryKey()))
        model.directoryStore = store
        let second = UUID().uuidString.lowercased(), blocked = UUID().uuidString.lowercased(), asker = UUID().uuidString.lowercased()
        await chatWith(friend, model, messenger, name: "QuietRiver")
        await chatWith(second, model, messenger, name: "MapleFox")
        await chatWith(blocked, model, messenger, name: "BraveEagle")
        model.block(chat: model.chats.first { $0.contact?.accountID == blocked }!.id)
        messenger.waiting = [Incoming(from: asker, payload: Payload(kind: .request, name: "Stranger", text: "Hi"))]
        await model.checkInbox()
        model.updateContact(in: model.chats.first { $0.contact?.accountID == friend }!.id) { $0.nickname = "Mom" }

        let directory = store.load()
        XCTAssertEqual(directory.names[friend], "Mom", "The name you gave them, as in the chat list")
        XCTAssertTrue(directory.known.isSuperset(of: [friend, second]))
        XCTAssertEqual(directory.names[second], "MapleFox")
        XCTAssertEqual(directory.requesters, [asker])
        XCTAssertEqual(directory.blocked, [blocked])
    }

    func testMutedChatsAreListedForTheExtension() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await chatWith(friend, model, messenger, name: "QuietRiver")
        let second = UUID().uuidString.lowercased()
        await chatWith(second, model, messenger, name: "MapleFox")
        XCTAssertEqual(model.notificationDirectory.muted, [])
        model.update(model.chats.first { $0.contact?.accountID == second }!.id) { $0.muted = true }
        XCTAssertEqual(model.notificationDirectory.muted, [second])
        model.notificationPreview = .none
        XCTAssertEqual(model.notificationDirectory.muted, [second], "Still known with plain alerts, so it can stay quiet")
    }

    func testWithPlainAlertsNoNamesAreShared() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        let store = NotificationDirectoryStore(file: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/d.json"),
                                               vault: LocalVault(keyStore: DirectoryKey()))
        model.directoryStore = store
        await chatWith(friend, model, messenger, name: "QuietRiver")
        XCTAssertFalse(store.load().names.isEmpty)
        model.notificationPreview = .none
        model.profile.displayName = "Changed"  // any change that saves again
        await chatWith(UUID().uuidString.lowercased(), model, messenger, name: "MapleFox")
        let plain = store.load()
        XCTAssertTrue(plain.names.isEmpty, "No names are kept for the extension")
        XCTAssertTrue(plain.known.contains(friend), "It still knows who you chat with, to say delivered")
    }

    func testThePreviewSettingIsRememberedAndShared() {
        let messenger = FakeMessenger()
        let suite = "preview-\(UUID().uuidString)"
        let shared = UserDefaults(suiteName: suite)!
        let defaults = UserDefaults(suiteName: "own-\(UUID().uuidString)")!
        let model = AppModel(backend: UnconnectedBackend(), messenger: messenger, archive: MemoryArchive(), defaults: defaults)
        model.sharedDefaults = shared
        XCTAssertEqual(model.notificationPreview, .full)
        model.notificationPreview = .nameOnly
        XCTAssertEqual(shared.string(forKey: NotificationPreview.key), "nameOnly", "The extension reads it from here")
        let again = AppModel(backend: UnconnectedBackend(), messenger: messenger, archive: MemoryArchive(), defaults: defaults)
        XCTAssertEqual(again.notificationPreview, .nameOnly)
    }

    // MARK: Keys kept topped up

    func testKeysAreCheckedWhenMessagesArrive() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await chatWith(friend, model, messenger, name: "QuietRiver")
        messenger.keyChecks = 0
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "hi", id: UUID().uuidString))]
        await model.checkInbox()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertGreaterThanOrEqual(messenger.keyChecks, 1)
    }

    func testMessagesFromStrangersAreDropped() async {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .text, text: "Buy now"))]
        await model.checkInbox()
        XCTAssertTrue(model.chats.isEmpty && model.requests.isEmpty)
    }

    // MARK: A message that cannot be opened

    private func befriendForUnreadableTests(_ model: AppModel, _ messenger: FakeMessenger) async {
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .request, name: "QuietRiver", text: "Hello"))]
        await model.checkInbox()
        _ = model.accept(model.requests[0])
        try? await Task.sleep(for: .milliseconds(50))
    }

    func testAMessageThatCannotBeOpenedIsSaidOutLoudAndTheSenderIsAskedAgain() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await befriendForUnreadableTests(model, messenger)
        messenger.sent = []

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .undecryptable))]
        await model.checkInbox()
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(messenger.sessionsReset, [friend], "A fresh conversation with them is started")
        XCTAssertEqual(messenger.sent.filter { $0.0.kind == .retryRequest }.map(\.1), [friend], "They are asked to send it again")
        let notices = model.chats[0].messages.compactMap { message -> String? in if case .notice(let text) = message.body { return text } else { return nil } }
        XCTAssertTrue(notices.contains { $0.contains("couldn't be opened") }, "The person is told")
    }

    func testAskingAgainHappensOnceEvenWhenSeveralMessagesFail() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await befriendForUnreadableTests(model, messenger)
        messenger.sent = []

        messenger.waiting = Array(repeating: Incoming(from: friend, payload: Payload(kind: .undecryptable)), count: 5)
        await model.checkInbox()
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(messenger.sessionsReset.count, 1)
        XCTAssertEqual(messenger.sent.filter { $0.0.kind == .retryRequest }.count, 1, "Five failures are one request, so two phones can never loop")
    }

    func testAStrangersUnreadableMessageGetsNoReply() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .undecryptable))]
        await model.checkInbox()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(messenger.sessionsReset.isEmpty)
        XCTAssertTrue(messenger.sent.isEmpty, "Nothing is sent to someone we have no chat with")
    }

    func testARetryRequestSendsAgainWhatWasNotConfirmedAndNothingElse() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await befriendForUnreadableTests(model, messenger)
        let chatID = model.chats[0].id
        model.send("not confirmed", to: chatID)
        model.send("already delivered", to: chatID)
        try await Task.sleep(nanoseconds: 100_000_000)
        let delivered = model.chats[0].messages.first { if case .text("already delivered") = $0.body { return true } else { return false } }!
        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .delivered, ids: [delivered.id.uuidString]))]
        await model.checkInbox()
        messenger.sent = []

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .retryRequest))]
        await model.checkInbox()
        try await Task.sleep(nanoseconds: 200_000_000)

        let again = messenger.sent.compactMap { $0.0.kind == .text ? $0.0.text : nil }
        XCTAssertEqual(again, ["not confirmed"], "Only what they had not confirmed, and the delivered one stays quiet")
    }

    func testARetryRequestFromABlockedPersonIsIgnored() async throws {
        let messenger = FakeMessenger()
        let model = makeModel(messenger, MemoryArchive())
        await befriendForUnreadableTests(model, messenger)
        model.send("hello", to: model.chats[0].id)
        try await Task.sleep(nanoseconds: 100_000_000)
        model.block(chat: model.chats[0].id)
        messenger.sent = []

        messenger.waiting = [Incoming(from: friend, payload: Payload(kind: .retryRequest))]
        await model.checkInbox()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(messenger.sent.isEmpty)
    }
}
