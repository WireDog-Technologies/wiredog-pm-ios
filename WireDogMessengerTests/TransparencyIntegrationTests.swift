import LibSignalClient
import XCTest
@testable import WireDogMessenger

/// Key transparency, end to end with the real server code: phones show each other proofs that their keys are in the
/// public list, check them, and notice when something doesn't fit. Needs a local test server (not included in this repository).
@MainActor
final class TransparencyIntegrationTests: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:3999")!
    private let testLogKey = TestServer.transparencyLogKey

    private struct Phone {
        let accounts: ServerAccounts
        let messenger: ServerMessenger
        let stateFile: URL
        let vault: LocalVault
        var id: String { (try? accounts.savedAccount()?.accountID ?? "") ?? "" }
        var state: ProtocolStateFile { ProtocolStateFile(file: stateFile, vault: vault) }
    }

    override func setUpWithError() throws {
        TransparencyTrust.override = try PublicKey(Data(base64Encoded: testLogKey)!)
    }

    override func tearDown() { TransparencyTrust.override = nil }

    private func phone(_ handle: String) async throws -> Phone {
        do { _ = try await URLSession.shared.data(from: base.appending(path: "health")) } catch { throw XCTSkip("No test server on this Mac") }
        let accounts = ServerAccounts(baseURL: base, store: MemoryKeyStore())
        try await accounts.claim(handle: "\(handle)\(Int.random(in: 1000...9999)).bcdf1234")
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/p.json")
        let vault = LocalVault(keyStore: MemoryKeyStore())
        let root = try PublicKey(Data(base64Encoded: SealedSenderIntegrationTests.testRoot)!)
        return Phone(accounts: accounts, messenger: ServerMessenger(accounts: accounts, stateFile: file, vault: vault, trustRoot: root), stateFile: file, vault: vault)
    }

    /// Waits until the account is in a published epoch, then has the phone take its own proof.
    private func listed(_ phone: Phone) async throws {
        for _ in 0..<40 {
            await phone.messenger.checkTransparency()
            if (try? phone.state.read().transparency?.ownProof) ?? nil != nil { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTFail("The account never appeared in the public list")
    }

    private func receive(_ messenger: ServerMessenger, matching: (Incoming) -> Bool) async throws -> Incoming? {
        for _ in 0..<30 {
            let items = try await messenger.receive()
            if let found = items.first(where: matching) { return found }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    func testAPhoneChecksTheKeyOfSomeoneWhoWritesAndOfSomeoneItWritesTo() async throws {
        let ann = try await phone("annkt"), bob = try await phone("bobkt"), cy = try await phone("cykt")
        try await listed(ann); try await listed(bob); try await listed(cy)

        // Ann writes to Bob first. Her proof is inside the message; Bob checks it against the key his session holds.
        try await ann.messenger.send(Payload(kind: .request, name: "Ann", text: "Hi"), to: bob.id)
        _ = try await receive(bob.messenger) { $0.payload.kind == .request }
        guard case .verified(let epoch) = bob.messenger.transparencyStatus(for: ann.id) else { return XCTFail("Bob should have checked Ann's key: \(bob.messenger.transparencyStatus(for: ann.id))") }
        XCTAssertGreaterThanOrEqual(epoch, 1)
        XCTAssertTrue(bob.messenger.transparencyAlerts().isEmpty)

        // Bob writes to Cy: the keys the server hands out come with the list's proof, and are checked before any session.
        try await bob.messenger.send(Payload(kind: .request, name: "Bob", text: "Hello"), to: cy.id)
        guard case .verified = bob.messenger.transparencyStatus(for: cy.id) else { return XCTFail("Cy's key should have been checked when it was fetched") }
        // Someone nobody has contacted is simply not checked.
        XCTAssertEqual(bob.messenger.transparencyStatus(for: UUID().uuidString.lowercased()), .unverified)
    }

    func testAProofThatDoesNotFitTheKeyIsCaughtAndTheContactIsMarked() async throws {
        let ann = try await phone("annkm"), bob = try await phone("bobkm"), cy = try await phone("cykm")
        try await listed(ann); try await listed(bob); try await listed(cy)
        try await ann.messenger.send(Payload(kind: .request, name: "Ann", text: "Hi"), to: bob.id)
        _ = try await receive(bob.messenger) { $0.payload.kind == .request }

        // A server that wanted to hide a swapped key would have to show Bob some proof. Here Ann's phone is made to show
        // Cy's genuine proof instead of her own, which is what a proof for the wrong key looks like to Bob.
        let cyProof = try XCTUnwrap(try cy.state.read().transparency?.ownProof)
        var annState = try ann.state.read()
        annState.transparency?.ownProof = cyProof
        annState.transparency?.ownCheckedAt = Date()
        annState.transparency?.sentEpoch = [:]
        ann.state.write(annState)

        try await ann.messenger.send(Payload(kind: .text, text: "second message", id: UUID().uuidString), to: bob.id)
        _ = try await receive(bob.messenger) { $0.payload.text == "second message" }
        XCTAssertEqual(bob.messenger.transparencyStatus(for: ann.id), .mismatch)
        XCTAssertEqual(bob.messenger.transparencyAlerts().map(\.kind), [.contactKeyMismatch])
        XCTAssertEqual(bob.messenger.transparencyAlerts().first?.accountID, ann.id)

        // The person can dismiss the warning; the chat is then back to what it was.
        bob.messenger.dismissTransparencyAlert(bob.messenger.transparencyAlerts()[0].id)
        XCTAssertTrue(bob.messenger.transparencyAlerts().isEmpty)
    }

    func testAListThatWentBackwardsIsCaught() async throws {
        let ann = try await phone("annrb")
        try await listed(ann)
        var state = try ann.state.read()
        var ahead = try XCTUnwrap(state.transparency?.latest)
        ahead.epoch += 50
        state.transparency?.latest = ahead
        ann.state.write(state)
        await ann.messenger.checkTransparency()
        XCTAssertEqual(ann.messenger.transparencyAlerts().map(\.kind), [.rollback], "The server showed an older list than one it had shown before")
    }

    func testTheOwnEntryIsCheckedAndStaysQuietWhenAllIsWell() async throws {
        let ann = try await phone("annok")
        try await listed(ann)
        await ann.messenger.checkTransparency()
        XCTAssertTrue(ann.messenger.transparencyAlerts().isEmpty)
        let state = try XCTUnwrap(try ann.state.read().transparency)
        XCTAssertNotNil(state.latest)
        XCTAssertNotNil(state.ownProof)
    }

    func testTheProofIsSentOncePerEpochNotWithEveryMessage() async throws {
        let ann = try await phone("annsp"), bob = try await phone("bobsp")
        try await listed(ann); try await listed(bob)
        try await ann.messenger.send(Payload(kind: .request, name: "Ann", text: "Hi"), to: bob.id)
        _ = try await receive(bob.messenger) { $0.payload.kind == .request }
        var carried: [Bool] = []
        for n in 1...3 {
            try await ann.messenger.send(Payload(kind: .text, text: "message \(n)", id: UUID().uuidString), to: bob.id)
            let got = try await receive(bob.messenger) { $0.payload.text == "message \(n)" }
            carried.append(got?.payload.transparency != nil)
        }
        XCTAssertEqual(carried, [false, false, false], "Nothing new to show: the list has not moved on since the request")
        XCTAssertEqual(try ann.state.read().transparency?.sentEpoch[bob.id], try ann.state.read().transparency?.ownProof?.head.epoch)
    }
}
