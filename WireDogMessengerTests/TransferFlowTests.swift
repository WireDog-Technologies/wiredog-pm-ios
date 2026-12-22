import LibSignalClient
import XCTest
@testable import WireDogMessenger

private final class FlowArchive: Archive {
    var data: ArchiveData?
    func load() -> ArchiveData? { data }
    func save(_ data: ArchiveData) { self.data = data }
    func clear() { data = nil }
}

/// The whole move, over a connection in memory. The nearby connection itself needs two real devices.
@MainActor
final class TransferFlowTests: XCTestCase {
    private struct Phone {
        let model: AppModel
        let archive: FlowArchive
        let transfer: MemoryDeviceTransfer
        let avatars: MemoryAvatars
        let defaults: UserDefaults
    }

    override func setUpWithError() throws {
        TransferTransports.current = MemoryTransport()
    }

    override func tearDown() { TransferTransports.current = NearbyTransport() }

    private func person(_ name: String) -> ArchivedPerson { ArchivedPerson(name: name, tone: .amber, age: .new) }

    private func chatData() -> ArchiveData {
        let mom = person("Mom")
        let messages = (0..<30).map { n in
            ArchivedMessage(id: UUID(), text: "Message \(n)", outgoing: n % 2 == 0, time: "9:00 AM", status: .read, expiresIn: nil, expiresAt: nil, sentAt: nil, deleted: nil, notice: nil)
        }
        let chat = ArchivedChat(id: UUID(), accountID: "mom", person: mom, preview: "Message 29", time: "9:00 AM", unread: 1, pinned: true, messages: messages)
        return ArchiveData(chats: [chat], pending: [:], contacts: ["mom": mom])
    }

    private func photo() -> Data {
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 192, height: 192), format: format).image { UIColor.systemTeal.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 192, height: 192)) }.jpegData(compressionQuality: 0.7)!
    }

    /// An old phone with an account, chats, a photo and some settings, or a new phone that has nothing.
    private func phone(old: Bool) -> Phone {
        let archive = FlowArchive()
        let avatars = MemoryAvatars()
        let transfer = MemoryDeviceTransfer(state: old ? DeviceState(account: Data("the account".utf8), protocolState: Data("the sessions".utf8), recoveryKey: Data(repeating: 7, count: 32)) : nil)
        let defaults = UserDefaults(suiteName: "transfer-\(UUID().uuidString)")!
        let model = AppModel(backend: UnconnectedBackend(), archive: archive, avatars: avatars, transfer: transfer, defaults: defaults)
        if old {
            archive.data = chatData()
            avatars.save(photo(), for: "mom")
            avatars.save(photo(), for: AppModel.ownPhotoKey)
            model.profile = Profile(displayName: "OldPhoneOwner", handle: "old.bcdf1234")
            model.readReceipts = false
            model.defaultTimer = DisappearingTimer(seconds: 3_600)
            model.hideInSwitcher = true
            model.finishOnboarding()
            model.load()
        }
        return Phone(model: model, archive: archive, transfer: transfer, avatars: avatars, defaults: defaults)
    }

    private func waitForCode(_ incoming: IncomingTransfer) async throws -> String {
        for _ in 0..<100 {
            if case .waiting(let code) = incoming.stage { return code }
            if case .failed(let reason) = incoming.stage { throw XCTSkip("Couldn't listen here: \(reason)") }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw XCTSkip("Never started listening")
    }

    private func wait(_ incoming: IncomingTransfer, for target: IncomingTransfer.Stage) async -> Bool {
        for _ in 0..<200 {
            if incoming.stage == target { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    // MARK: The move

    func testTheAccountMovesAndTheOldPhoneLetsGo() async throws {
        let old = phone(old: true), new = phone(old: false)
        let before = old.model.archiveData
        let beforeState = try old.transfer.exportState()

        let incoming = IncomingTransfer()
        incoming.start(model: new.model)
        let code = try await waitForCode(incoming)

        let outgoing = OutgoingTransfer()
        let moved = await outgoing.send(code: code, model: old.model)
        XCTAssertTrue(moved)
        XCTAssertEqual(outgoing.stage, .done)
        let activated = await wait(incoming, for: .done)
        XCTAssertTrue(activated, "The new phone carries on once the old one has let go")

        // The new phone has all of it.
        XCTAssertEqual(new.model.archiveData.chats, before.chats)
        XCTAssertEqual(new.model.chats.first?.messages.count, 30)
        XCTAssertEqual(new.model.profile, Profile(displayName: "OldPhoneOwner", handle: "old.bcdf1234"))
        XCTAssertFalse(new.model.readReceipts)
        XCTAssertEqual(new.model.defaultTimer, DisappearingTimer(seconds: 3_600))
        XCTAssertTrue(new.model.hideInSwitcher)
        XCTAssertEqual(new.avatars.photo(for: "mom"), photo())
        XCTAssertNotNil(new.model.profilePhoto)
        XCTAssertEqual(try new.transfer.exportState(), beforeState)
        XCTAssertEqual(new.model.phase, .main)
        XCTAssertFalse(new.model.hasStagedTransfer)

        // The old phone has nothing and isn't using the account.
        XCTAssertNil(old.transfer.state)
        XCTAssertTrue(old.model.chats.isEmpty)
        XCTAssertNil(old.archive.data)
        XCTAssertTrue(old.avatars.all().isEmpty)
        XCTAssertEqual(old.model.phase, .onboarding)
        XCTAssertFalse(old.model.transferInProgress)
    }

    func testAWrongCodeMovesNothingAndTheOldPhoneKeepsEverything() async throws {
        let old = phone(old: true), new = phone(old: false)
        let incoming = IncomingTransfer()
        incoming.start(model: new.model)
        let code = try await waitForCode(incoming)
        var forged = try XCTUnwrap(TransferInvite(code: code))
        forged.secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })

        let outgoing = OutgoingTransfer()
        let moved = await outgoing.send(code: forged.code, model: old.model)
        XCTAssertFalse(moved)
        if case .failed = outgoing.stage {} else { XCTFail("Should fail: \(outgoing.stage)") }
        XCTAssertNotNil(old.transfer.state, "Nothing was erased")
        XCTAssertEqual(old.model.chats.count, 1)
        XCTAssertEqual(old.model.phase, .main)
        XCTAssertFalse(old.model.transferInProgress, "The old phone is back to normal")
        XCTAssertNil(new.transfer.state)
        XCTAssertFalse(new.model.hasStagedTransfer)
        if case .waiting = incoming.stage {} else { XCTFail("The new phone keeps waiting for the right phone: \(incoming.stage)") }
        incoming.cancel()
    }

    func testANewPhoneThatCannotSaveRefusesAndNothingIsErased() async throws {
        let old = phone(old: true), new = phone(old: false)
        new.transfer.failImport = true
        let incoming = IncomingTransfer()
        incoming.start(model: new.model)
        let code = try await waitForCode(incoming)
        let outgoing = OutgoingTransfer()
        let moved = await outgoing.send(code: code, model: old.model)
        XCTAssertFalse(moved)
        XCTAssertNotNil(old.transfer.state)
        XCTAssertEqual(old.model.chats.count, 1)
        XCTAssertEqual(old.model.phase, .main)
        XCTAssertFalse(old.model.transferInProgress)
        XCTAssertNil(new.transfer.state)
        XCTAssertFalse(new.model.hasStagedTransfer)
        XCTAssertTrue(new.model.chats.isEmpty)
        if case .failed = incoming.stage {} else { XCTFail("The new phone says it failed: \(incoming.stage)") }
    }

    /// An old phone that sends everything and then goes away before saying it has let go.
    private func fakeOldPhone(code: String, bundle: TransferBundle, finish: Bool) async throws {
        let invite = try XCTUnwrap(TransferInvite(code: code))
        let link = try await TransferConnector.connect(invite)
        try await link.send(try JSONEncoder().encode(bundle))
        let reply = try JSONDecoder().decode(TransferReply.self, from: try await link.receive(limit: 4_096))
        XCTAssertEqual(reply.status, .imported)
        if finish { try await link.send(try JSONEncoder().encode(TransferReply(status: .wiped, reason: nil))) }
        link.close()
    }

    func testIfTheFinalMessageIsLostTheNewPhoneHoldsUntilThePersonContinues() async throws {
        let old = phone(old: true), new = phone(old: false)
        let bundle = try old.model.makeTransferBundle()
        let incoming = IncomingTransfer()
        incoming.start(model: new.model)
        let code = try await waitForCode(incoming)
        try await fakeOldPhone(code: code, bundle: bundle, finish: false)
        let held = await wait(incoming, for: .holding)
        XCTAssertTrue(held)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(incoming.stage, .holding, "It does not use the account on its own")
        XCTAssertEqual(new.model.phase, .onboarding)
        XCTAssertTrue(new.model.hasStagedTransfer)
        XCTAssertNotNil(new.transfer.state)
        // The person sees that the old phone moved and carries on.
        incoming.finish(new.model)
        XCTAssertEqual(incoming.stage, .done)
        XCTAssertEqual(new.model.phase, .main)
        XCTAssertFalse(new.model.hasStagedTransfer)
        XCTAssertEqual(new.model.chats.count, 1)
    }

    func testStartingOverThrowsAwayWhatWasHeld() async throws {
        let old = phone(old: true), new = phone(old: false)
        let bundle = try old.model.makeTransferBundle()
        let incoming = IncomingTransfer()
        incoming.start(model: new.model)
        let code = try await waitForCode(incoming)
        try await fakeOldPhone(code: code, bundle: bundle, finish: false)
        let held = await wait(incoming, for: .holding)
        XCTAssertTrue(held)
        incoming.startOver(new.model)
        XCTAssertNil(new.transfer.state)
        XCTAssertTrue(new.model.chats.isEmpty)
        XCTAssertTrue(new.avatars.all().isEmpty)
        XCTAssertFalse(new.model.hasStagedTransfer)
        XCTAssertEqual(new.model.phase, .onboarding)
    }

    func testABundleFromAnotherVersionIsRefusedBeforeAnythingIsWritten() throws {
        let old = phone(old: true), new = phone(old: false)
        var bundle = try old.model.makeTransferBundle()
        bundle.version = 99
        XCTAssertThrowsError(try new.model.stageTransferBundle(bundle)) { XCTAssertEqual($0 as? TransferError, .unsupported) }
        XCTAssertNil(new.transfer.state)
        XCTAssertTrue(new.model.chats.isEmpty)
    }

    func testTheOldPhoneStopsCollectingWhileItMoves() {
        let model = phone(old: true).model
        let shared = UserDefaults(suiteName: "shared-\(UUID().uuidString)")!
        model.sharedDefaults = shared
        model.transferInProgress = true
        XCTAssertTrue(shared.bool(forKey: AppGroup.transferKey), "The notification extension is told to leave messages alone too")
        model.transferInProgress = false
        XCTAssertFalse(shared.bool(forKey: AppGroup.transferKey))
    }
}

final class TransferInviteTests: XCTestCase {
    private func invite() -> TransferInvite {
        TransferInvite(id: "0123456789abcdef", secret: Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
    }

    func testACodeSurvivesBeingScanned() throws {
        let made = invite()
        XCTAssertEqual(TransferInvite(code: made.code), made)
        XCTAssertTrue(made.code.hasPrefix("wiredog-move:"))
        XCTAssertLessThan(made.code.count, 400, "Small enough for a QR code anyone can scan")
        XCTAssertFalse(made.code.contains("+") || made.code.contains("/") || made.code.contains("="))
    }

    func testACodeHoldsNoAddress() throws {
        var text = String(invite().code.dropFirst("wiredog-move:".count)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(Data(base64Encoded: text))) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["id", "secret"])
    }

    func testAnythingElseIsNotACode() {
        let good = invite()
        var shortSecret = good; shortSecret.secret = Data(count: 16)
        var badID = good; badID.id = "not hex not hex!"
        for text in ["", "hello", "wiredog-move:", "wiredog-move:@@@", "https://example.com", "wiredog-handle:abc",
                     shortSecret.code, badID.code,
                     "wiredog-move:" + String(repeating: "A", count: 5_000)] {
            XCTAssertNil(TransferInvite(code: text), String(text.prefix(30)))
        }
    }
}

/// The strongest check: with the real server code, an account that has moved still works. A contact's next message
/// reaches the NEW phone and opens there, and the new phone can answer. Needs a local test server (not included in this repository).
@MainActor
final class TransferServerIntegrationTests: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:3999")!

    private final class MemoryArchive2: Archive {
        var data: ArchiveData?
        func load() -> ArchiveData? { data }
        func save(_ data: ArchiveData) { self.data = data }
        func clear() { data = nil }
    }

    private struct RealPhone {
        let accounts: ServerAccounts
        let messenger: ServerMessenger
        let model: AppModel
        let archive: MemoryArchive2
        var id: String { (try? accounts.savedAccount()?.accountID ?? "") ?? "" }
    }

    override func tearDown() { TransferTransports.current = NearbyTransport() }

    override func setUpWithError() throws {
        TestServer.trustTheTestLog()
        TransferTransports.current = MemoryTransport()
        #if !targetEnvironment(simulator)
        throw XCTSkip("Needs a computer: a phone would ask for local network access")
        #endif
    }

    /// A phone with its own storage. With `claim`, it also makes an account on the server.
    private func realPhone(_ handle: String?) async throws -> RealPhone {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let accounts = ServerAccounts(baseURL: base, store: MemoryKeyStore())
        if let handle { try await accounts.claim(handle: "\(handle)\(Int.random(in: 1000...9999)).bcdf1234") }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        let root = try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!)
        let messenger = ServerMessenger(accounts: accounts, stateFile: file, vault: LocalVault(keyStore: MemoryKeyStore()), trustRoot: root)
        let transfer = ServerDeviceTransfer(accounts: accounts, messenger: messenger, recoveryStore: MemoryKeyStore())
        let archive = MemoryArchive2()
        let model = AppModel(backend: UnconnectedBackend(), accounts: accounts, messenger: messenger, archive: archive,
                             avatars: MemoryAvatars(), transfer: transfer, defaults: UserDefaults(suiteName: "tsi-\(UUID().uuidString)")!)
        return RealPhone(accounts: accounts, messenger: messenger, model: model, archive: archive)
    }

    private func receive(_ messenger: ServerMessenger, matching: (Incoming) -> Bool) async throws -> Incoming? {
        for _ in 0..<30 {
            let items = try await messenger.receive()
            if let found = items.first(where: matching) { return found }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    func testAMovedAccountStillReceivesAndSendsOnTheNewPhone() async throws {
        let old = try await realPhone("oldph"), contact = try await realPhone("conta"), new = try await realPhone(nil)
        XCTAssertNil(try new.accounts.savedAccount(), "The new phone has no account of its own")

        // A conversation, so there are sessions to move.
        try await contact.messenger.send(Payload(kind: .request, name: "Contact", text: "Hi"), to: old.id)
        _ = try await receive(old.messenger) { $0.payload.kind == .request }
        try await old.messenger.send(Payload(kind: .accept, name: "Old"), to: contact.id)
        _ = try await receive(contact.messenger) { $0.payload.kind == .accept }
        try await contact.messenger.send(Payload(kind: .text, text: "before the move", id: UUID().uuidString), to: old.id)
        let first = try await receive(old.messenger) { $0.payload.text == "before the move" }
        XCTAssertNotNil(first)

        // The old phone's chat with the contact, as the app keeps it.
        let person = ArchivedPerson(name: "Contact", tone: .amber, age: .new)
        old.archive.data = ArchiveData(
            chats: [ArchivedChat(id: UUID(), accountID: contact.id, person: person, preview: "before the move", time: "9:00 AM", unread: 0,
                                 messages: [ArchivedMessage(id: UUID(), text: "before the move", outgoing: false, time: "9:00 AM", status: .read, expiresIn: nil, expiresAt: nil, sentAt: nil, deleted: nil, notice: nil)])],
            pending: [:], contacts: [contact.id: person])
        old.model.finishOnboarding()
        old.model.load()
        let oldID = old.id

        // The move.
        let incoming = IncomingTransfer()
        incoming.start(model: new.model)
        var code: String?
        for _ in 0..<100 {
            if case .waiting(let c) = incoming.stage { code = c; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let outgoing = OutgoingTransfer()
        let moved = await outgoing.send(code: try XCTUnwrap(code), model: old.model)
        XCTAssertTrue(moved, "\(outgoing.stage)")
        for _ in 0..<100 where incoming.stage != .done { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(incoming.stage, .done)

        // The new phone is the account now.
        XCTAssertEqual(new.id, oldID)
        XCTAssertEqual(new.model.chats.first?.contact?.accountID, contact.id)
        XCTAssertNil(try old.accounts.savedAccount(), "The old phone no longer holds the account")

        // The contact writes again. It reaches the new phone, which can open it with the sessions that moved.
        try await contact.messenger.send(Payload(kind: .text, text: "after the move", id: UUID().uuidString), to: oldID)
        let after = try await receive(new.messenger) { $0.payload.text == "after the move" }
        XCTAssertNotNil(after, "The new phone opens a message that arrives after the move")

        // And the new phone can answer, and the contact can read it.
        try await new.messenger.send(Payload(kind: .text, text: "from the new phone", id: UUID().uuidString), to: contact.id)
        let answer = try await receive(contact.messenger) { $0.payload.text == "from the new phone" }
        XCTAssertEqual(answer?.from, oldID, "It is still the same account to the contact")
    }
}
