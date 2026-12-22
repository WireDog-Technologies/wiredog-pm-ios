import CryptoKit
import LibSignalClient
import XCTest
@testable import WireDogMessenger

final class TransparencyTests: XCTestCase {
    private func hex(_ text: String) -> Data {
        var data = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            data.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    // Values computed by the server's code (its tests use the same ones), so the phone and
    // the server are known to build the same hashes, the same tree and the same signed bytes.
    private let golden = (
        label: "5d71120ec11c6038ee06a75667003d90e908afb231cffd709dc0b923a50b249b",
        value: "cfe4875fd2ed0982325abac2028de32af44530c2cbcd8a2bcdc92c019bc4660c",
        root: "673ec2605162edda938342997e7e10bd27cddb45aa20eac4e6019a34faf42e45",
        headMessage: "77706d2d6b742d686561642d76310000000000000000070000000000000005673ec2605162edda938342997e7e10bd27cddb45aa20eac4e6019a34faf42e450909090909090909090909090909090909090909090909090909090909090909",
        siblings: [
            "a3bf76323da722163454b2851b4f964b9c507f6ddd6868b30b3b0518e200a768",
            "c9c6ffce1e8df37d9fd302bd232c7a59dbc24700189ef558713bcb3c1082820e",
            "d379554df5e1469fe2fb2e98aecf58535cf6611dcc26b3ca84c99c59220d97eb"
        ])

    private func head(root: Data, epoch: Int = 7, size: Int = 5, previous: Data = Data(repeating: 9, count: 32), signedBy key: PrivateKey) -> TransparencyHead {
        var head = TransparencyHead(epoch: epoch, size: size, root: root, previousRoot: previous, signature: Data(count: 64))
        head.signature = Data(key.generateSignature(message: head.message))
        return head
    }

    private func goldenProof(signedBy key: PrivateKey) -> TransparencyProof {
        TransparencyProof(head: head(root: hex(golden.root), signedBy: key), siblings: golden.siblings.map(hex))
    }

    func testThePhoneBuildsTheSameHashesAsTheServer() {
        XCTAssertEqual(TransparencyCheck.label(for: "Account-A"), hex(golden.label), "Capital letters in an ID don't matter")
        XCTAssertEqual(TransparencyCheck.value(for: Data("key-a".utf8)), hex(golden.value))
        let key = PrivateKey.generate()
        let made = head(root: hex(golden.root), signedBy: key)
        XCTAssertEqual(made.message, hex(golden.headMessage), "The signed bytes are the same on both sides")
    }

    func testAProofFromTheServersCodeChecksOut() {
        let key = PrivateKey.generate()
        let proof = goldenProof(signedBy: key)
        XCTAssertEqual(TransparencyCheck.check(proof, accountID: "account-c", identityKey: Data("key-c".utf8), key: key.publicKey), .verified(epoch: 7))
    }

    func testAnythingChangedIsRefused() {
        let key = PrivateKey.generate()
        let proof = goldenProof(signedBy: key)
        func check(_ p: TransparencyProof, account: String = "account-c", key identity: String = "key-c", with signer: PublicKey? = nil) -> TransparencyOutcome {
            TransparencyCheck.check(p, accountID: account, identityKey: Data(identity.utf8), key: signer ?? key.publicKey)
        }
        XCTAssertEqual(check(proof, key: "another key"), .mismatch, "A different key for the account")
        XCTAssertEqual(check(proof, account: "account-d"), .mismatch, "A different account")
        var flipped = proof; flipped.siblings[0][0] ^= 1
        XCTAssertEqual(check(flipped), .mismatch, "A changed step")
        var shorter = proof; shorter.siblings.removeFirst()
        XCTAssertEqual(check(shorter), .mismatch)
        var wrongRoot = proof; wrongRoot.head = head(root: Data(repeating: 1, count: 32), signedBy: key)
        XCTAssertEqual(check(wrongRoot), .mismatch, "A genuine head whose list does not hold this key")
        var tooDeep = proof; tooDeep.siblings = Array(repeating: Data(repeating: 2, count: 32), count: 200)
        XCTAssertEqual(check(tooDeep), .mismatch)
        var shortHash = proof; shortHash.siblings[0] = Data(count: 5)
        XCTAssertEqual(check(shortHash), .mismatch)
        // The head must be signed by the log's key.
        XCTAssertEqual(check(proof, with: PrivateKey.generate().publicKey), .badSignature, "Signed by someone else")
        var changedEpoch = proof; changedEpoch.head.epoch = 8
        XCTAssertEqual(check(changedEpoch), .badSignature, "A head that was changed after it was signed")
        var changedSize = proof; changedSize.head.size = 6
        XCTAssertEqual(check(changedSize), .badSignature)
        var noSignature = proof; noSignature.head.signature = Data()
        XCTAssertEqual(check(noSignature), .badSignature)
        XCTAssertEqual(TransparencyCheck.check(proof, accountID: "account-c", identityKey: Data("key-c".utf8), key: nil), .badSignature, "With no key to check against, nothing is believed")
    }

    func testProofsFromOtherPhonesAreCheckedForShapeBeforeUse() {
        let key = PrivateKey.generate()
        let proof = goldenProof(signedBy: key)
        XCTAssertEqual(Clean.transparency(proof), proof)
        var big = proof; big.siblings = Array(repeating: Data(count: 32), count: 129)
        XCTAssertNil(Clean.transparency(big))
        var badHash = proof; badHash.siblings[1] = Data(count: 31)
        XCTAssertNil(Clean.transparency(badHash))
        var zero = proof; zero.head.epoch = 0
        XCTAssertNil(Clean.transparency(zero))
        var noSig = proof; noSig.head.signature = Data(count: 10)
        XCTAssertNil(Clean.transparency(noSig))
        XCTAssertNil(Clean.transparency(nil))
    }

    // MARK: What a phone remembers

    private func someHead(_ epoch: Int, root: UInt8 = 1) -> TransparencyHead {
        TransparencyHead(epoch: epoch, size: epoch * 3, root: Data(repeating: root, count: 32), previousRoot: Data(repeating: 0, count: 32), signature: Data(count: 64))
    }

    func testTheNewestHeadIsKeptAndTwoForOneEpochMustAgree() {
        var state = TransparencyState()
        state.see(someHead(3))
        XCTAssertEqual(state.latest?.epoch, 3)
        state.see(someHead(5, root: 5))
        XCTAssertEqual(state.latest?.epoch, 5)
        state.see(someHead(2, root: 9))
        XCTAssertEqual(state.latest?.epoch, 5, "An older head changes nothing")
        XCTAssertTrue(state.alerts.isEmpty)
        state.see(someHead(5, root: 5))
        XCTAssertTrue(state.alerts.isEmpty, "The same head again is fine")
        state.see(someHead(5, root: 6))
        XCTAssertEqual(state.alerts.map(\.kind), [.splitView], "Two different lists for the same epoch")
        state.see(someHead(5, root: 7))
        XCTAssertEqual(state.alerts.count, 1, "The same warning is not repeated")
    }

    func testAContactIsVerifiedUntilTheListDisagrees() {
        var state = TransparencyState()
        XCTAssertEqual(state.status(for: "ann"), .unverified)
        state.verified["ann"] = 4
        XCTAssertEqual(state.status(for: "ann"), .verified(epoch: 4))
        state.alert(.contactKeyMismatch, "ann")
        XCTAssertEqual(state.status(for: "ann"), .mismatch)
        XCTAssertEqual(state.status(for: "bob"), .unverified, "Only that contact")
        state.alerts.removeAll()
        XCTAssertEqual(state.status(for: "ann"), .verified(epoch: 4))
    }

    func testTheStateSurvivesBeingSavedAndMoved() throws {
        var state = TransparencyState()
        state.see(someHead(4)); state.verified["ann"] = 4; state.sentEpoch["ann"] = 4; state.alert(.rollback)
        let again = try JSONDecoder().decode(TransparencyState.self, from: try JSONEncoder().encode(state))
        XCTAssertEqual(again, state)
        var snapshot = ProtocolSnapshot()
        snapshot.transparency = state
        let moved = try JSONDecoder().decode(ProtocolSnapshot.self, from: try JSONEncoder().encode(snapshot))
        XCTAssertEqual(moved.transparency, state, "It travels with the encryption sessions to a new phone")
        let old = try JSONDecoder().decode(ProtocolSnapshot.self, from: Data("{\"sessions\":{},\"identities\":{},\"usedPreKeys\":[],\"usedPostQuantumKeys\":[],\"knownDevices\":{}}".utf8))
        XCTAssertNil(old.transparency, "A file from before key transparency still opens")
    }
}
