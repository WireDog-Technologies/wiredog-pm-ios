import LibSignalClient
import XCTest
@testable import WireDogMessenger

private final class MemoryKey: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

/// A Keychain that can't be read right now, as before the first unlock after a restart.
private final class LockedKey: SecretStore {
    func load() throws -> Data? { throw AccountError.keychain(-25308) }
    func save(_ data: Data) throws { throw AccountError.keychain(-25308) }
    func delete() throws {}
}

/// What happens to the files when they can't be read: nothing may be lost or replaced with an empty copy.
final class UnreadableFileTests: XCTestCase {
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func sampleSnapshot() -> ProtocolSnapshot {
        var snapshot = ProtocolSnapshot()
        snapshot.sessions = ["a.1": Data(repeating: 7, count: 40)]
        snapshot.deliveryKeys = ["a": Data(repeating: 1, count: 16)]
        return snapshot
    }

    // MARK: Encryption state

    func testNothingThereYetGivesAnEmptyState() throws {
        let state = ProtocolStateFile(file: folder().appending(path: "protocol.json"), vault: LocalVault(keyStore: MemoryKey()))
        XCTAssertTrue(try state.read().sessions.isEmpty)
    }

    func testTheStateWritesAndReadsBack() throws {
        let state = ProtocolStateFile(file: folder().appending(path: "protocol.json"), vault: LocalVault(keyStore: MemoryKey()))
        state.write(sampleSnapshot())
        XCTAssertEqual(try state.read().sessions["a.1"], Data(repeating: 7, count: 40))
    }

    func testAStateThatCannotBeOpenedRightNowIsLeftAloneAndNeverReplaced() throws {
        let file = folder().appending(path: "protocol.json")
        ProtocolStateFile(file: file, vault: LocalVault(keyStore: MemoryKey())).write(sampleSnapshot())
        let before = try Data(contentsOf: file)

        let locked = ProtocolStateFile(file: file, vault: LocalVault(keyStore: LockedKey()))
        XCTAssertThrowsError(try locked.read())
        XCTAssertEqual(try Data(contentsOf: file), before, "Untouched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: locked.setAsideFile.path), "Not set aside either")
    }

    func testADamagedStateIsSetAsideNotDeleted() throws {
        let file = folder().appending(path: "protocol.json")
        let keys = MemoryKey()
        let state = ProtocolStateFile(file: file, vault: LocalVault(keyStore: keys))
        state.write(sampleSnapshot())
        var damaged = try Data(contentsOf: file)
        damaged[damaged.count - 3] ^= 0xFF
        try damaged.write(to: file)

        XCTAssertTrue(try state.read().sessions.isEmpty, "Starts empty rather than failing for good")
        XCTAssertEqual(try Data(contentsOf: state.setAsideFile), damaged, "The damaged file is kept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        // And it can go on from there.
        state.write(sampleSnapshot())
        XCTAssertEqual(try state.read().sessions["a.1"], Data(repeating: 7, count: 40))
    }

    func testAStateSealedWithAKeyThatIsGoneIsSetAside() throws {
        let file = folder().appending(path: "protocol.json")
        ProtocolStateFile(file: file, vault: LocalVault(keyStore: MemoryKey())).write(sampleSnapshot())
        let other = ProtocolStateFile(file: file, vault: LocalVault(keyStore: MemoryKey()))
        XCTAssertTrue(try other.read().sessions.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.setAsideFile.path))
    }

    func testAPlainFileThatIsNotJSONIsSetAside() throws {
        let file = folder().appending(path: "protocol.json")
        try Data("not json at all".utf8).write(to: file)
        let state = ProtocolStateFile(file: file, vault: LocalVault(keyStore: MemoryKey()))
        XCTAssertTrue(try state.read().sessions.isEmpty)
        XCTAssertEqual(try Data(contentsOf: state.setAsideFile), Data("not json at all".utf8))
    }

    // MARK: Saved chats

    private func data() -> ArchiveData {
        var data = ArchiveData()
        data.blocked = [BlockedPerson(id: "abc", name: "Kept", tone: .violet, date: Date())]
        return data
    }

    func testChatsThatCannotBeOpenedRightNowAreNotOverwrittenByAnEmptyList() throws {
        let file = folder().appending(path: "chats.json")
        FileArchive(file: file, vault: LocalVault(keyStore: MemoryKey())).save(data())
        let before = try Data(contentsOf: file)

        let archive = FileArchive(file: file, vault: LocalVault(keyStore: LockedKey()))
        XCTAssertNil(archive.load())
        // The app starts with nothing on screen and then saves: that must not replace the real chats.
        archive.save(ArchiveData())
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.setAsideFile.path))
    }

    func testChatsReadableAgainAreSavedAsUsual() throws {
        let file = folder().appending(path: "chats.json")
        let keys = MemoryKey()
        FileArchive(file: file, vault: LocalVault(keyStore: keys)).save(data())
        let archive = FileArchive(file: file, vault: LocalVault(keyStore: keys))
        XCTAssertEqual(archive.load()?.blocked?.first?.name, "Kept")
        var more = data()
        more.blocked?.append(BlockedPerson(id: "def", name: "Second", tone: .ocean, date: Date()))
        archive.save(more)
        XCTAssertEqual(archive.load()?.blocked?.count, 2)
    }

    func testDamagedChatsAreSetAsideAndTheAppStartsFresh() throws {
        let file = folder().appending(path: "chats.json")
        let keys = MemoryKey()
        let archive = FileArchive(file: file, vault: LocalVault(keyStore: keys))
        archive.save(data())
        var damaged = try Data(contentsOf: file)
        damaged[damaged.count / 2] ^= 0xFF
        try damaged.write(to: file)

        XCTAssertNil(archive.load())
        XCTAssertEqual(try Data(contentsOf: archive.setAsideFile), damaged, "Kept for recovery")
        archive.save(data())
        XCTAssertEqual(archive.load()?.blocked?.first?.name, "Kept")
    }
}

/// Things that must never crash the app or break a conversation: copies, garbage and half messages.
final class HostileInputTests: XCTestCase {
    private struct Person {
        var id = UUID().uuidString.lowercased()
        var account = try! DeviceAccount.generate()
        var saved = ProtocolSnapshot()
        func crypto(save: @escaping (ProtocolSnapshot) -> Void = { _ in }) throws -> MessageCrypto {
            try MessageCrypto(account: account, accountID: id, snapshot: ProtocolSnapshot(), save: save)
        }
        func bundle() -> KeyBundle {
            let r = account.registration
            func key(_ u: UploadKey) -> KeyBundle.Key { KeyBundle.Key(keyId: u.keyId, publicKey: u.publicKey, signature: u.signature) }
            return KeyBundle(identityKey: r.identityKey, devices: [KeyBundle.Device(
                deviceNumber: 1, registrationId: r.registrationId, signedKey: key(r.signedKey),
                postQuantumKey: key(r.postQuantumKeys[0]), oneTimeKey: key(r.oneTimeKeys[0]))])
        }
    }

    func testTheSameMessageDeliveredTwiceIsReadOnce() throws {
        let alice = Person(), bob = Person()
        let aliceCrypto = try alice.crypto(), bobCrypto = try bob.crypto()
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let sealed = try aliceCrypto.encrypt(Data("once".utf8), to: bob.id, device: 1)
        XCTAssertEqual(try bobCrypto.decrypt(type: sealed.type, body: sealed.body, from: alice.id, device: 1), Data("once".utf8))
        XCTAssertThrowsError(try bobCrypto.decrypt(type: sealed.type, body: sealed.body, from: alice.id, device: 1))

        // And the conversation goes on afterwards.
        let reply = try bobCrypto.encrypt(Data("reply".utf8), to: alice.id, device: 1)
        XCTAssertEqual(try aliceCrypto.decrypt(type: reply.type, body: reply.body, from: bob.id, device: 1), Data("reply".utf8))
        let next = try aliceCrypto.encrypt(Data("again".utf8), to: bob.id, device: 1)
        XCTAssertEqual(try bobCrypto.decrypt(type: next.type, body: next.body, from: alice.id, device: 1), Data("again".utf8))
    }

    func testGarbageAndHalfMessagesAreRefusedWithoutHarm() throws {
        let bob = Person()
        let crypto = try bob.crypto()
        let root = PrivateKey.generate().publicKey
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        var samples: [Data] = [Data(), Data([0x00]), Data(repeating: 0xFF, count: 5), Data(repeating: 0x11, count: 500),
                               Data((0..<2000).map { _ in UInt8.random(in: 0...255) })]
        samples.append(Data("{\"from\":".utf8))
        for sample in samples {
            XCTAssertThrowsError(try crypto.openSealed(sample, trustRoot: root, now: now))
            for type in [UInt8(2), UInt8(3), UInt8(9)] {
                XCTAssertThrowsError(try crypto.decrypt(type: type, body: sample, from: UUID().uuidString.lowercased(), device: 1))
            }
        }
    }

    func testATruncatedSealedMessageIsRefused() throws {
        var alice = Person(), bob = Person()
        let aliceCrypto = try alice.crypto { alice.saved = $0 }
        let bobCrypto = try bob.crypto { bob.saved = $0 }
        try aliceCrypto.startSessions(with: bob.id, from: bob.bundle())
        let authority = PrivateKey.generate(), server = PrivateKey.generate()
        let serverCert = try ServerCertificate(keyId: 1, publicKey: server.publicKey, trustRoot: authority)
        let identity = try IdentityKeyPair(bytes: alice.account.identityKeyPair)
        let certificate = try SenderCertificate(
            sender: SealedSenderAddress(e164: nil, uuidString: alice.id, deviceId: 1), publicKey: identity.publicKey,
            expiration: UInt64(Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000),
            signerCertificate: serverCert, signerKey: server)
        let sealed = try aliceCrypto.sealedEncrypt(Data("x".utf8), to: bob.id, device: 1, certificate: certificate)
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        for cut in [1, 10, sealed.count / 2, sealed.count - 1] {
            XCTAssertThrowsError(try bobCrypto.openSealed(sealed.prefix(cut), trustRoot: authority.publicKey, now: now), "cut at \(cut)")
        }
        // The whole message still opens afterwards.
        XCTAssertNoThrow(try bobCrypto.openSealed(sealed, trustRoot: authority.publicKey, now: now))
    }

    func testAlertsAreBuiltFromCleanedTextOnly() {
        let directory = NotificationDirectory(known: ["a"], names: ["a": "Mom"])
        let text = Incoming(from: "a", payload: Payload(kind: .text, text: "pay\u{202E} now\u{0}", id: UUID().uuidString))
        XCTAssertEqual(NotificationContent.make(for: [text], directory: directory, preview: .full)?.body, "pay now")
        let request = Incoming(from: "z", payload: Payload(kind: .request, name: "\u{202E}Bank\u{200B}", text: "hi"))
        XCTAssertEqual(NotificationContent.make(for: [request], directory: directory, preview: .full)?.body, "Bank wants to message you")
        // Receipts only name messages by real identifiers.
        let bad = Incoming(from: "a", payload: Payload(kind: .text, text: "x", id: "../../etc"))
        XCTAssertTrue(NotificationContent.deliveries(for: [bad, text], directory: directory).flatMap(\.ids).count == 1)
    }

    func testOddAlertTextIsHandled() {
        let directory = NotificationDirectory(known: ["a"], names: ["a": "Mom"])
        let odd = ["\u{202E}reversed", "🧑‍🧑‍🧒‍🧒 family", String(repeating: "𝕏", count: 500), "\u{0}\u{1}\u{7}control", "مرحبا بالعالم",
                   "line\u{2028}separator", String(repeating: "\n", count: 50) + "end"]
        for text in odd {
            let made = NotificationContent.make(for: [Incoming(from: "a", payload: Payload(kind: .text, text: text))],
                                                directory: directory, preview: .full)
            XCTAssertNotNil(made)
            XCTAssertFalse(made!.body.contains("\n"))
            XCTAssertLessThanOrEqual(made!.body.count, NotificationContent.longestPreview + 1)
        }
    }
}

/// Everything an outsider can put in a message is cleaned before the app uses it.
final class InputCleaningTests: XCTestCase {
    func testNamesAreOneVisibleLine() {
        XCTAssertEqual(Clean.name("  QuietRiver  "), "QuietRiver")
        XCTAssertEqual(Clean.name("Maple\n Fox"), "Maple Fox")
        XCTAssertEqual(Clean.name("a   b\t\tc"), "a b c")
        XCTAssertNil(Clean.name(nil))
        XCTAssertNil(Clean.name(""))
        XCTAssertNil(Clean.name("   \n "))
        XCTAssertNil(Clean.name(String(repeating: "x", count: 41)))
        XCTAssertEqual(Clean.name(String(repeating: "x", count: 40))?.count, 40)
    }

    func testHiddenCharactersCannotMakeOneNameLookLikeAnother() {
        // Invisible letters, direction overrides and marks, and control codes are removed.
        XCTAssertEqual(Clean.name("Mo\u{200B}m"), "Mom")
        XCTAssertEqual(Clean.name("\u{202E}Mom"), "Mom")
        XCTAssertEqual(Clean.name("Mo\u{2066}m\u{2069}"), "Mom")
        XCTAssertEqual(Clean.name("Mo\u{200E}\u{200F}m"), "Mom")
        XCTAssertEqual(Clean.name("\u{FEFF}Mom\u{2060}"), "Mom")
        XCTAssertEqual(Clean.name("Mo\u{0}\u{7}m\u{85}"), "Mom")
        XCTAssertEqual(Clean.name("Mom\u{2028}Dad"), "Mom Dad")
        XCTAssertNil(Clean.name("\u{200B}\u{200B}\u{202E}"), "Nothing visible is not a name")
        // Real names still work: other scripts, emoji with joiners.
        XCTAssertEqual(Clean.name("محمد"), "محمد")
        XCTAssertEqual(Clean.name("山田 太郎"), "山田 太郎")
        XCTAssertEqual(Clean.name("Dev 👩‍💻"), "Dev 👩‍💻")
        XCTAssertEqual(Clean.name("می\u{200C}خواهم"), "می\u{200C}خواهم", "A non-joiner is part of Persian")
    }

    func testMessageTextKeepsLinesAndLosesControlCodes() {
        XCTAssertEqual(Clean.body("line one\nline two\tand a tab"), "line one\nline two\tand a tab")
        XCTAssertEqual(Clean.body("a\u{0}b\u{7}c\u{1B}d\u{7F}e"), "abcde")
        XCTAssertEqual(Clean.body("exe\u{202E}gpj.txt"), "exegpj.txt", "Text can't be reordered to hide what it is")
        XCTAssertEqual(Clean.body("one\u{2028}two\u{2029}three"), "one\ntwo\nthree")
        XCTAssertEqual(Clean.body(nil), "")
        // Languages that run right to left are untouched.
        XCTAssertEqual(Clean.body("مرحبا بالعالم"), "مرحبا بالعالم")
        XCTAssertEqual(Clean.body("שלום עולם 🙂"), "שלום עולם 🙂")
    }

    func testHugeTextIsCutAtASaneSize() {
        let huge = String(repeating: "é", count: 200_000)
        let cut = Clean.body(huge)
        XCTAssertLessThanOrEqual(cut.utf8.count, Limits.incomingBytes)
        XCTAssertGreaterThan(cut.utf8.count, Limits.incomingBytes - 4, "As much as is allowed")
        XCTAssertNotNil(String(data: Data(cut.utf8), encoding: .utf8), "Never cut in the middle of a character")
    }

    func testReactionsAreAFewEmojiOnly() {
        for good in ["👍", "❤️", "😂", "🙏🏽", "👨‍👩‍👧", "🇺🇸", "1️⃣", "🔥🔥🔥"] { XCTAssertEqual(Clean.reaction(good), good, good) }
        for bad in ["", "a", "hello", "1", "#", "👍 hi", "👍\n", String(repeating: "👍", count: 9), "<script>", "\u{202E}👍", "👍\u{0}"] {
            XCTAssertNil(Clean.reaction(bad), bad)
        }
    }

    func testIdentifiersMustBeUUIDs() {
        let good = UUID().uuidString
        XCTAssertEqual(Clean.ids([good, "nope", "", "../../etc", good.lowercased()]), [good, good.lowercased()])
        XCTAssertEqual(Clean.ids((0..<2_000).map { _ in UUID().uuidString })?.count, Limits.receiptIDs)
        XCTAssertNil(Clean.ids(nil))
    }

    func testTimesMustBeRealNumbers() {
        XCTAssertEqual(Clean.seconds(30), 30)
        XCTAssertNil(Clean.seconds(.nan))
        XCTAssertNil(Clean.seconds(.infinity))
        XCTAssertNil(Clean.seconds(-.infinity))
        XCTAssertNil(Clean.seconds(nil))
    }

    func testAWholeMessageIsCleanedField(byField: Void = ()) {
        var hostile = Payload(kind: .request, name: "\u{202E}Mo\u{200B}m", text: "hi\u{0}\u{202E} there", id: "not a uuid")
        hostile.ids = ["x", UUID().uuidString]
        hostile.quoteText = "quoted\u{7}"
        hostile.quoteID = "../../x"
        hostile.expires = .infinity
        hostile.at = .nan
        hostile.deliveryKey = Data(repeating: 1, count: 3)
        let clean = Clean.payload(hostile)
        XCTAssertEqual(clean.name, "Mom")
        XCTAssertEqual(clean.text, "hi there")
        XCTAssertNil(clean.id)
        XCTAssertEqual(clean.ids?.count, 1)
        XCTAssertEqual(clean.quoteText, "quoted")
        XCTAssertNil(clean.quoteID)
        XCTAssertNil(clean.expires)
        XCTAssertNil(clean.at)
        XCTAssertNil(clean.deliveryKey)
        // A good message is unchanged.
        let good = Payload(kind: .text, text: "Hello 👋", id: UUID().uuidString, expires: 3600)
        XCTAssertEqual(Clean.payload(good), good)
    }

    func testTheLimitIsTwoThousandAndFortyEightBytes() {
        XCTAssertTrue(Limits.fits(String(repeating: "a", count: 2_048)))
        XCTAssertFalse(Limits.fits(String(repeating: "a", count: 2_049)))
        XCTAssertTrue(Limits.fits(String(repeating: "é", count: 1_024)), "Two bytes each")
        XCTAssertFalse(Limits.fits(String(repeating: "é", count: 1_025)))
        XCTAssertFalse(Limits.fits(String(repeating: "👍", count: 513)), "Four bytes each")
        XCTAssertEqual(Limits.remaining("abc"), 2_045)
        XCTAssertLessThan(Limits.remaining(String(repeating: "a", count: 2_100)), 0)
    }
}
