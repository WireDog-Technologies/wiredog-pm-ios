import LibSignalClient
import XCTest
@testable import WireDogMessenger

/// A second device on the account, through the real server and the real encryption: it is linked with a one-time token,
/// every message reaches both devices, and what one device does shows on the other. Needs a local test server (not included in this repository).
@MainActor
final class LinkedDeviceServerTests: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:3999")!

    private final class Store: Archive {
        var data: ArchiveData?
        func load() -> ArchiveData? { data }
        func save(_ data: ArchiveData) { self.data = data }
        func clear() { data = nil }
    }

    private struct Phone {
        let model: AppModel
        let messenger: ServerMessenger
        let accounts: ServerAccounts
        let id: String
    }

    override func setUp() {
        TestServer.trustTheTestLog()
        TransferTransports.current = MemoryTransport()
    }
    override func tearDown() { TransferTransports.current = NearbyTransport() }

    private func make(accounts: ServerAccounts, id: String = "") throws -> Phone {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        let root = try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!)
        let messenger = ServerMessenger(accounts: accounts, stateFile: file, vault: LocalVault(keyStore: MemoryKeyStore()), trustRoot: root)
        // Copies for the person's other devices wait a few seconds in the app; these tests don't.
        messenger.conversationDelay = 0...0
        messenger.preferenceDelay = 0...0
        let model = AppModel(backend: UnconnectedBackend(), accounts: accounts, messenger: messenger, archive: Store(),
                             defaults: UserDefaults(suiteName: "linked-\(UUID().uuidString)")!)
        model.deviceRegistry = ServerDeviceRegistry(accounts: accounts, messenger: messenger, recoveryStore: MemoryKeyStore())
        return Phone(model: model, messenger: messenger, accounts: accounts, id: id)
    }

    private func phone(_ handle: String) async throws -> Phone {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let accounts = ServerAccounts(baseURL: base, store: MemoryKeyStore())
        try await accounts.claim(handle: "\(handle)\(Int.random(in: 1000...9999)).bcdf1234")
        let made = try make(accounts: accounts, id: try XCTUnwrap(try accounts.savedAccount()?.accountID))
        made.model.profile.displayName = handle
        made.model.finishOnboarding()
        return made
    }

    /// Links a new device to `phone`, the way the two devices do over the local connection (without the connection).
    private func link(_ phone: Phone, name: String = "Test iPad", kind: WireDogMessenger.LinkedDevice.Kind = .ipad) async throws -> Phone {
        let device = try make(accounts: ServerAccounts(baseURL: base, store: MemoryKeyStore()), id: phone.id)
        let bundle = try await phone.model.makeLinkBundle()
        // What is sent is bytes; nothing else crosses.
        let sent = try JSONDecoder().decode(TransferBundle.self, from: try JSONEncoder().encode(bundle))
        try await device.model.adoptLinkBundle(sent, deviceName: name, kind: kind)
        return device
    }

    private func know(_ a: Phone, _ b: Phone, name: String) {
        var chat = Chat(kind: .direct(Contact(accountID: b.id, name: name, tone: .amber)), title: name, tone: .amber)
        chat.messages = []
        a.model.chats.append(chat)
    }

    private func settle(_ phones: [Phone], rounds: Int = 14) async {
        for _ in 0..<rounds {
            try? await Task.sleep(for: .milliseconds(100))
            for phone in phones { await phone.model.checkInbox() }
        }
    }

    private func texts(_ phone: Phone, outgoing: Bool? = nil) -> [String] {
        (phone.model.chats.first { $0.groupID == nil }?.messages ?? []).compactMap { message in
            guard case .text(let text) = message.body, outgoing == nil || message.outgoing == outgoing else { return nil }
            return text
        }
    }

    func testALinkedDeviceGetsTheAccountItsChatsAndItsOwnKeys() async throws {
        let alice = try await phone("lkal"), bob = try await phone("lkbo")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        let tablet = try await link(alice)
        XCTAssertEqual(tablet.id, alice.id, "The same account")
        XCTAssertEqual(try tablet.accounts.savedAccount()?.device, 2)
        XCTAssertTrue(tablet.model.isLinkedDevice)
        XCTAssertFalse(alice.model.isLinkedDevice)
        XCTAssertEqual(tablet.model.chats.count, 1, "The chats came with it")
        XCTAssertEqual(tablet.model.profile.displayName, alice.model.profile.displayName)
        // Its keys are its own: different secret, different registration, but the account's identity.
        let a = try XCTUnwrap(alice.accounts.savedAccount()), t = try XCTUnwrap(tablet.accounts.savedAccount())
        XCTAssertNotEqual(a.registration.deviceSecret, t.registration.deviceSecret)
        XCTAssertNotEqual(a.registration.signedKey.publicKey, t.registration.signedKey.publicKey)
        XCTAssertEqual(a.identityKeyPair, t.identityKeyPair)
        XCTAssertEqual(a.registration.deliveryKey, t.registration.deliveryKey)
        // Both see two devices, named, and know which is which.
        await alice.model.loadDevices(); await tablet.model.loadDevices()
        XCTAssertEqual(alice.model.devices.map(\.number), [1, 2])
        XCTAssertEqual(alice.model.devices.map(\.thisDevice), [true, false])
        XCTAssertEqual(tablet.model.devices.map(\.thisDevice), [false, true])
        XCTAssertEqual(alice.model.devices.last?.name, "Test iPad")
        XCTAssertEqual(alice.model.devices.last?.kind, .ipad)
        // No session came across: the tablet will make its own.
        XCTAssertTrue(tablet.messenger.otherDevices().isEmpty || tablet.messenger.otherDevices().map(\.deviceNumber) == [1])
    }

    func testWhatAContactWritesReachesBothDevicesAndWhatEitherDoesShowsOnTheOther() async throws {
        let alice = try await phone("lkam"), bob = try await phone("lkbm")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        let tablet = try await link(alice)
        await settle([alice, bob, tablet], rounds: 4)

        // Bob writes: his phone learns of the tablet when the server says its list was out of date, and both get it.
        let bobChat = bob.model.chats[0].id
        bob.model.send("Hello from Bob", to: bobChat)
        await settle([alice, bob, tablet])
        XCTAssertEqual(texts(alice, outgoing: false), ["Hello from Bob"])
        XCTAssertEqual(texts(tablet, outgoing: false), ["Hello from Bob"])

        // Alice answers from the phone: it shows on the tablet as hers.
        alice.model.send("Hi Bob, from the phone", to: alice.model.chats[0].id)
        await settle([alice, bob, tablet])
        XCTAssertEqual(texts(bob, outgoing: false), ["Hi Bob, from the phone"])
        XCTAssertEqual(texts(tablet, outgoing: true), ["Hi Bob, from the phone"], "It shows on the tablet as a message she sent")
        // Bob's receipts go to both devices, so it may already show as delivered there.
        XCTAssertGreaterThanOrEqual(tablet.model.chats[0].messages.last { $0.outgoing }?.status.rank ?? 0, MessageStatus.sent.rank)

        // And from the tablet: it shows on the phone, and Bob gets it once.
        tablet.model.send("And from the tablet", to: tablet.model.chats[0].id)
        await settle([alice, bob, tablet])
        XCTAssertEqual(texts(bob, outgoing: false), ["Hi Bob, from the phone", "And from the tablet"])
        XCTAssertEqual(texts(alice, outgoing: true), ["Hi Bob, from the phone", "And from the tablet"])
        XCTAssertEqual(Set(texts(alice)).count, texts(alice).count, "Nothing is shown twice")
    }

    func testEditsReactionsAndDeletesFollowAcrossDevices() async throws {
        let alice = try await phone("lkae"), bob = try await phone("lkbe")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        let tablet = try await link(alice)
        await settle([alice, bob, tablet], rounds: 4)
        alice.model.send("first", to: alice.model.chats[0].id)
        await settle([alice, bob, tablet])
        let sent = try XCTUnwrap(alice.model.chats[0].messages.last { $0.outgoing })

        try await alice.model.edit(sent.id, to: "first, corrected", in: alice.model.chats[0].id)
        await settle([alice, bob, tablet])
        XCTAssertEqual(texts(tablet, outgoing: true), ["first, corrected"])
        XCTAssertEqual(tablet.model.chats[0].messages.last { $0.outgoing }?.edited, true)

        tablet.model.react("👍", to: sent.id, in: tablet.model.chats[0].id)
        await settle([alice, bob, tablet])
        XCTAssertEqual(alice.model.chats[0].messages.last { $0.outgoing }?.reactions.map(\.emoji), ["👍"])

        try await tablet.model.deleteForEveryone(sent.id, in: tablet.model.chats[0].id)
        await settle([alice, bob, tablet])
        XCTAssertEqual(alice.model.chats[0].messages.last { $0.outgoing }?.body, .deleted)
        XCTAssertEqual(bob.model.chats[0].messages.last?.body, .deleted)
    }

    func testReadingOnOneDeviceClearsTheOtherAndAnAcceptedRequestOpensOnBoth() async throws {
        let alice = try await phone("lkar"), bob = try await phone("lkbr")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        let tablet = try await link(alice)
        await settle([alice, bob, tablet], rounds: 4)
        bob.model.send("are you there?", to: bob.model.chats[0].id)
        await settle([alice, bob, tablet])
        XCTAssertEqual(alice.model.chats[0].unread, 1)
        XCTAssertEqual(tablet.model.chats[0].unread, 1)
        // Read on the phone, with read receipts off: the tablet still stops showing it as new.
        alice.model.readReceipts = false
        alice.model.markRead(alice.model.chats[0].id)
        alice.model.update(alice.model.chats[0].id) { $0.unread = 0 }
        await settle([alice, bob, tablet])
        XCTAssertEqual(tablet.model.chats[0].unread, 0)
        XCTAssertEqual(tablet.model.chats[0].messages.last { !$0.outgoing }?.status, .read)
        XCTAssertNotEqual(bob.model.chats[0].messages.last { $0.outgoing }?.status, .read, "Bob was told nothing: receipts are off")

        // A stranger asks; both devices show the request; yes on the tablet opens it on both.
        let carol = try await phone("lkcr")
        try await carol.model.sendRequest(to: HandleLookup(name: "Alice", tone: .amber, age: .new, accountID: alice.id), handle: "x.bcdf1234", text: "Hi, it's Carol")
        await settle([alice, carol, tablet, bob])
        XCTAssertEqual(alice.model.requests.count, 1)
        XCTAssertEqual(tablet.model.requests.count, 1)
        tablet.model.accept(try XCTUnwrap(tablet.model.requests.first))
        await settle([alice, carol, tablet, bob])
        XCTAssertTrue(alice.model.requests.isEmpty, "Answered on the tablet, so no longer waiting on the phone")
        XCTAssertEqual(alice.model.chats.count, 2)
        XCTAssertEqual(carol.model.chats.count, 1, "Carol got her yes, and her chat opened")
    }

    func testARemovedDeviceIsSignedOutAndTheOthersKeepWorking() async throws {
        let alice = try await phone("lkad"), bob = try await phone("lkbd")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        let tablet = try await link(alice)
        await alice.model.loadDevices()
        let device = try XCTUnwrap(alice.model.devices.first { $0.number == 2 })
        try await alice.model.removeDevice(device)
        XCTAssertEqual(alice.model.devices.map(\.number), [1])
        await tablet.model.checkInbox()
        XCTAssertEqual(tablet.model.phase, .signedOut, "The removed device is signed out the next time it looks")
        // The phone carries on: Bob's next message has one copy, for the phone.
        bob.model.send("still there?", to: bob.model.chats[0].id)
        await settle([alice, bob])
        XCTAssertEqual(texts(alice, outgoing: false), ["still there?"])
        // And a device can't remove itself.
        do { try await alice.model.removeDevice(WireDogMessenger.LinkedDevice(name: "x", kind: .iphone, number: 1, thisDevice: true)); }
        catch { XCTFail("Removing yourself is just ignored: \(error)") }
        XCTAssertEqual(alice.model.devices.map(\.number), [1])
    }

    func testARefusedDeviceListErasesNothingOnEitherKindOfDevice() async throws {
        let alice = try await phone("lkar")
        let tablet = try await link(alice)
        for device in [alice, tablet] {
            var account = try XCTUnwrap(try device.accounts.savedAccount())
            account.registration.deviceSecret = Data(repeating: 7, count: 32)
            try device.accounts.store.save(JSONEncoder().encode(account))
            await device.model.loadDevices()
            XCTAssertEqual(device.model.phase, .main)
            XCTAssertTrue(device.model.signInRefused)
            XCTAssertNotNil(try device.accounts.savedAccount())
        }
    }

    func testACallRingsEveryDeviceAndTheOthersStopWhenOneAnswers() async throws {
        let alice = try await phone("lkac"), bob = try await phone("lkbc")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        let tablet = try await link(alice)
        for phone in [alice, bob, tablet] { phone.model.allowDirectCalls = true }
        await settle([alice, bob, tablet], rounds: 4)

        try await bob.model.callManager.start(to: alice.id, video: false)
        await settle([alice, bob, tablet])
        XCTAssertEqual(alice.model.call?.phase, .incoming, "The phone rings")
        XCTAssertEqual(tablet.model.call?.phase, .incoming, "And so does the tablet")
        alice.model.answerCall()
        await settle([alice, bob, tablet])
        XCTAssertNil(tablet.model.call, "The tablet stopped ringing once the phone answered")
        XCTAssertNotNil(alice.model.call)
        XCTAssertNotNil(bob.model.call)
        alice.model.endCall()
        await settle([alice, bob, tablet])

        // Declining on the tablet stops the phone ringing too, and Bob hears no.
        try await bob.model.callManager.start(to: alice.id, video: false)
        await settle([alice, bob, tablet])
        XCTAssertEqual(alice.model.call?.phase, .incoming)
        tablet.model.endCall()
        await settle([alice, bob, tablet])
        XCTAssertNil(alice.model.call, "Declined elsewhere, so no longer ringing here")
        XCTAssertNil(tablet.model.call)
        XCTAssertNil(bob.model.call, "Bob was told")
    }

    // MARK: Settings that follow the person

    func testBlocksMutesPinsNicknamesNameAndPrivacyChoicesFollowTheAccount() async throws {
        let alice = try await phone("lkap"), bob = try await phone("lkbp")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        let tablet = try await link(alice)
        await settle([alice, bob, tablet], rounds: 4)
        let chat = alice.model.chats[0].id

        alice.model.update(chat) { $0.pinned = true; $0.muted = true }
        alice.model.updateContact(in: chat) { $0.nickname = "Bobby" }
        alice.model.profile.displayName = "Alice Anderson"
        alice.model.readReceipts = false
        alice.model.typingIndicators = false
        alice.model.defaultTimer = DisappearingTimer(seconds: 3600)
        await settle([alice, bob, tablet], rounds: 6)
        XCTAssertTrue(tablet.model.chats[0].pinned)
        XCTAssertTrue(tablet.model.chats[0].muted)
        XCTAssertEqual(tablet.model.chats[0].contact?.nickname, "Bobby")
        XCTAssertEqual(tablet.model.profile.displayName, "Alice Anderson")
        XCTAssertFalse(tablet.model.readReceipts)
        XCTAssertFalse(tablet.model.typingIndicators)
        XCTAssertEqual(tablet.model.defaultTimer, DisappearingTimer(seconds: 3600))

        // And back, from the tablet.
        tablet.model.update(tablet.model.chats[0].id) { $0.pinned = false }
        await settle([alice, bob, tablet], rounds: 6)
        XCTAssertFalse(alice.model.chats[0].pinned)

        // Blocking on one device blocks on the other, and the chat goes; unblocking is the same.
        alice.model.block(chat: chat)
        await settle([alice, bob, tablet], rounds: 6)
        XCTAssertTrue(alice.model.isBlocked(bob.id))
        XCTAssertTrue(tablet.model.isBlocked(bob.id), "Blocked on the phone, so blocked on the tablet")
        XCTAssertTrue(tablet.model.chats.isEmpty)
        tablet.model.unblock(bob.id)
        await settle([alice, bob, tablet], rounds: 6)
        XCTAssertFalse(alice.model.isBlocked(bob.id), "Unblocked on the tablet, so on the phone")
    }

    func testWhatBelongsToTheDeviceStaysOnTheDevice() async throws {
        let alice = try await phone("lkad2")
        let tablet = try await link(alice)
        await settle([alice, tablet], rounds: 4)
        alice.model.appLock = true
        alice.model.hideInSwitcher = true
        alice.model.maximumPrivacy = true
        alice.model.notificationPreview = .none
        await settle([alice, tablet], rounds: 6)
        XCTAssertFalse(tablet.model.appLock)
        XCTAssertFalse(tablet.model.hideInSwitcher)
        XCTAssertFalse(tablet.model.maximumPrivacy)
        XCTAssertEqual(tablet.model.notificationPreview, .full)
    }

    func testTheLaterChangeWinsAndAnOlderOneIsIgnored() async throws {
        let alice = try await phone("lkaw")
        let tablet = try await link(alice)
        let now = Date().timeIntervalSince1970
        var newer = Payload(kind: .preferences)
        newer.preferences = [PreferenceChange(key: "set.readReceipts", value: "0", at: now)]
        tablet.model.applyPreferences(newer)
        XCTAssertFalse(tablet.model.readReceipts)
        var older = Payload(kind: .preferences)
        older.preferences = [PreferenceChange(key: "set.readReceipts", value: "1", at: now - 60)]
        tablet.model.applyPreferences(older)
        XCTAssertFalse(tablet.model.readReceipts, "An older change does not undo a newer one")
        var later = Payload(kind: .preferences)
        later.preferences = [PreferenceChange(key: "set.readReceipts", value: "1", at: now + 60)]
        tablet.model.applyPreferences(later)
        XCTAssertTrue(tablet.model.readReceipts)
        // Nonsense is ignored: a key that means nothing, or a block of something that is not an account.
        var junk = Payload(kind: .preferences)
        junk.preferences = [PreferenceChange(key: "block:not-an-account", value: "1:x", at: now + 70), PreferenceChange(key: "wat", value: "1", at: now + 70)]
        tablet.model.applyPreferences(junk)
        XCTAssertTrue(tablet.model.blockedPeople.isEmpty)
    }

    func testTheCopyForTheOtherDevicesIsSentWithNoSignInSoTheServerCannotLinkItToTheSender() async throws {
        let recorder = RequestRecorder()
        RequestRecorder.shared = recorder
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestRecorder.Proxy.self]
        let aliceAccounts = ServerAccounts(baseURL: base, store: MemoryKeyStore(), session: URLSession(configuration: config))
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        try await aliceAccounts.claim(handle: "lkas\(Int.random(in: 1000...9999)).bcdf1234")
        let alice = try make(accounts: aliceAccounts, id: try XCTUnwrap(try aliceAccounts.savedAccount()?.accountID))
        alice.model.finishOnboarding()
        let bob = try await phone("lkbs")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        let tablet = try await link(alice)
        await settle([alice, bob, tablet], rounds: 4)
        // A first exchange, so that each side knows the other's delivery key and sends sealed.
        bob.model.send("hi", to: bob.model.chats[0].id)
        await settle([alice, bob, tablet])
        alice.model.send("hello", to: alice.model.chats[0].id)
        await settle([alice, bob, tablet])
        recorder.clear()
        alice.model.send("and now?", to: alice.model.chats[0].id)
        await settle([alice, bob, tablet])
        let sends = recorder.requests.filter { $0.method == "POST" && $0.path == "/v1/messages" }
        XCTAssertGreaterThanOrEqual(sends.count, 2, "One message to Bob and one copy for the tablet")
        XCTAssertTrue(sends.allSatisfy { !$0.signedIn }, "Not one of them says who is sending")
        XCTAssertEqual(texts(tablet, outgoing: true).last, "and now?", "And the tablet still got it")
    }

    func testCopiesWaitTheirDelayBeforeTheyGoAndSettingsWaitLonger() async throws {
        let alice = try await phone("lkdl")
        let tablet = try await link(alice)
        await settle([alice, tablet], rounds: 4)
        alice.messenger.preferenceDelay = 3...3
        alice.model.readReceipts = false
        try await Task.sleep(for: .milliseconds(1_200))
        await settle([alice, tablet], rounds: 2)
        XCTAssertTrue(tablet.model.readReceipts, "A change to a setting is held back a while")
        try await Task.sleep(for: .seconds(3))
        await settle([alice, tablet], rounds: 4)
        XCTAssertFalse(tablet.model.readReceipts, "And then it goes")
    }

    // MARK: Linking over the local connection

    private func waitForCode(_ incoming: IncomingLink) async throws -> String {
        for _ in 0..<100 {
            if case .waiting(let code) = incoming.stage { return code }
            if case .failed(let why) = incoming.stage { throw XCTSkip("The local connection could not start here: \(why)") }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw XCTSkip("The local connection did not start")
    }

    func testALinkCodeJoinsTheDeviceOverTheLocalConnectionAndAMoveCodeCannotBeUsedForIt() async throws {
        let alice = try await phone("lkal2"), bob = try await phone("lkbo2")
        know(alice, bob, name: "Bob"); know(bob, alice, name: "Alice")
        let device = try make(accounts: ServerAccounts(baseURL: base, store: MemoryKeyStore()), id: alice.id)
        let incoming = IncomingLink()
        incoming.start(model: device.model, name: "Test Mac", kind: .mac)
        let code = try await waitForCode(incoming)
        XCTAssertTrue(code.hasPrefix("wiredog-link:"))
        let invite = try XCTUnwrap(OutgoingLink.invite(from: code))
        XCTAssertEqual(invite.deviceName, "Test Mac")
        XCTAssertEqual(invite.deviceKind, "mac")
        XCTAssertNil(OutgoingLink.invite(from: "wiredog-move:" + code.dropFirst("wiredog-link:".count)), "A move code is not a link code")

        // The phone's "move to a new phone" must not accept it: that would hand over and erase the whole account.
        let wrongWay = OutgoingTransfer()
        let moved = await wrongWay.send(code: code, model: alice.model)
        XCTAssertFalse(moved)
        XCTAssertEqual(alice.model.phase, .main, "Nothing was erased")
        XCTAssertFalse(alice.model.chats.isEmpty)

        let outgoing = OutgoingLink()
        let joined = await outgoing.send(code: code, model: alice.model)
        XCTAssertTrue(joined, "\(outgoing.stage)")
        for _ in 0..<50 where incoming.stage != .done { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(incoming.stage, .done)
        XCTAssertEqual(device.model.phase, .main)
        XCTAssertEqual(device.model.chats.count, 1)
        XCTAssertEqual(alice.model.phase, .main, "The phone keeps the account and carries on")
        await alice.model.loadDevices()
        XCTAssertEqual(alice.model.devices.map(\.name).last, "Test Mac")
        XCTAssertEqual(alice.model.devices.last?.kind, .mac)
        // And it works: Bob writes and both get it.
        await settle([alice, bob, device], rounds: 4)
        bob.model.send("welcome, Mac", to: bob.model.chats[0].id)
        await settle([alice, bob, device])
        XCTAssertEqual(texts(device, outgoing: false), ["welcome, Mac"])
        XCTAssertEqual(texts(alice, outgoing: false), ["welcome, Mac"])
    }

    func testALinkThatTheServerRefusesLeavesTheNewDeviceWithNothing() async throws {
        let alice = try await phone("lkal3")
        let device = try make(accounts: ServerAccounts(baseURL: base, store: MemoryKeyStore()), id: alice.id)
        var bundle = try await alice.model.makeLinkBundle()
        var seed = try JSONDecoder().decode(LinkSeed.self, from: bundle.account)
        seed.token = Data(repeating: 7, count: 32)   // a token the server never made
        bundle.account = try JSONEncoder().encode(seed)
        do { try await device.model.adoptLinkBundle(bundle, deviceName: "Mac", kind: .mac); XCTFail("The server refuses a token it did not make") }
        catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        XCTAssertNil(try device.accounts.savedAccount(), "Nothing was kept on the device")
        XCTAssertEqual(device.model.phase, .onboarding)
    }
}

/// Linking and moving go straight between two devices, so they refuse to start when this one isn't on Wi-Fi.
@MainActor
final class LinkNeedsWiFiTests: XCTestCase {
    override func tearDown() { LocalNetwork.check = { await LocalNetwork.currentlyOnLocalNetwork() } }

    private func model() -> AppModel {
        AppModel(backend: UnconnectedBackend(), archive: nil ?? MemoryArchiveForLink(), defaults: UserDefaults(suiteName: "wifi-\(UUID().uuidString)")!)
    }

    func testTheDeviceWithTheCameraRefusesToStartWithoutWiFiAndAsksTheServerForNothing() async {
        LocalNetwork.check = { false }
        let code = TransferInvite(id: "0123456789abcdef", secret: Data(repeating: 1, count: 32), purpose: .link).code
        let link = OutgoingLink()
        let sent = await link.send(code: code, model: model())
        XCTAssertFalse(sent)
        XCTAssertEqual(link.stage, .failed(TransferError.notOnWiFi.errorDescription!))
        let move = OutgoingTransfer()
        let moved = await move.send(code: TransferInvite(id: "0123456789abcdef", secret: Data(repeating: 1, count: 32)).code, model: model())
        XCTAssertFalse(moved)
        XCTAssertEqual(move.stage, .failed(TransferError.notOnWiFi.errorDescription!))
        XCTAssertTrue(TransferError.notOnWiFi.errorDescription!.contains("Wi-Fi"))
        XCTAssertFalse(TransferError.notOnWiFi.errorDescription!.lowercased().contains("phone"), "These flows are not only for phones")
    }

    func testTheDeviceThatShowsTheCodeSaysSoInsteadOfShowingACodeNobodyCanReach() async throws {
        LocalNetwork.check = { false }
        let incoming = IncomingLink()
        incoming.start(model: model())
        for _ in 0..<40 {
            if case .failed = incoming.stage { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(incoming.stage, .failed(TransferError.notOnWiFi.errorDescription!))
        let move = IncomingTransfer()
        move.start(model: model())
        for _ in 0..<40 {
            if case .failed = move.stage { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(move.stage, .failed(TransferError.notOnWiFi.errorDescription!))
    }

    func testNoneOfTheTransferMessagesTalkOnlyAboutPhones() {
        for error in [TransferError.closed, .timedOut, .unsupported, .localNetworkDenied, .notOnWiFi] {
            XCTAssertFalse(error.errorDescription!.lowercased().contains("phone"), "\(error)")
        }
    }
}

private final class MemoryArchiveForLink: Archive {
    var data: ArchiveData?
    func load() -> ArchiveData? { data }
    func save(_ data: ArchiveData) { self.data = data }
    func clear() { data = nil }
}


/// Records the requests the app makes (their method, path and whether anyone was signed in), then lets them through.
final class RequestRecorder: @unchecked Sendable {
    struct Seen { var method: String; var path: String; var signedIn: Bool }
    nonisolated(unsafe) static var shared = RequestRecorder()
    private let lock = NSLock()
    private var seen: [Seen] = []
    var requests: [Seen] { lock.withLock { seen } }
    func clear() { lock.withLock { seen = [] } }
    func add(_ item: Seen) { lock.withLock { seen.append(item) } }

    final class Proxy: URLProtocol, @unchecked Sendable {
        private var forwarding: URLSessionDataTask?
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            RequestRecorder.shared.add(Seen(method: request.httpMethod ?? "GET", path: request.url?.path ?? "",
                                            signedIn: request.value(forHTTPHeaderField: "Authorization") != nil))
            var forwarded = request
            forwarded.setValue(nil, forHTTPHeaderField: "X-Recorded")
            let real = URLSession(configuration: .ephemeral)
            forwarding = real.dataTask(with: forwarded) { [weak self] data, response, error in
                guard let self else { return }
                if let response { self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
                if let data { self.client?.urlProtocol(self, didLoad: data) }
                if let error { self.client?.urlProtocol(self, didFailWithError: error) } else { self.client?.urlProtocolDidFinishLoading(self) }
            }
            forwarding?.resume()
        }
        override func stopLoading() { forwarding?.cancel() }
    }
}
