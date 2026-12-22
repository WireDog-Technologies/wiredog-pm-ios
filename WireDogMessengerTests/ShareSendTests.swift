import XCTest
@testable import WireDogMessenger

/// Sending from the Share sheet: what goes, what is recorded, and what the app is told.
@MainActor
final class ShareSendTests: XCTestCase {
    private final class Recorder: Messenger {
        var sent: [(payload: Payload, to: String)] = []
        var unreachable: Set<String> = []
        var me: MessengerIdentity? { nil }
        func deliveryKey(for accountID: String) -> Data? { nil }
        var isLive: Bool { true }
        var socketConnected: Bool { false }
        func wakeups() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
        func send(_ payload: Payload, to accountID: String) async throws {
            if unreachable.contains(accountID) { throw AccountError.unreachable }
            sent.append((payload, accountID))
        }
        func receive() async throws -> [Incoming] { [] }
        func takeWaiting() -> [Incoming] { [] }
        func reset() {}
        func safetyNumber(with accountID: String) -> SafetyNumber? { nil }
        func maintainKeys() async {}
        func setPushToken(_ token: Data?, sandbox: Bool) async throws {}
    }

    private func store() throws -> ShareStore {
        let folder = FileManager.default.temporaryDirectory.appending(path: "share-\(UUID().uuidString)")
        let suite = "share-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            try? FileManager.default.removeItem(at: folder)
            defaults.removePersistentDomain(forName: suite)
        }
        return ShareStore(folder: folder, vault: LocalVault(keyStore: MemoryKeyStore()), defaults: defaults)
    }

    private func person(_ accountID: String) -> ShareDestination {
        ShareDestination(id: UUID(), kind: .person, name: accountID, tone: .ocean, accountID: accountID, expires: 60)
    }

    func testATextIsSentAndRecordedSealed() async throws {
        let messenger = Recorder(), store = try store(), bob = person("bob")
        let sender = ShareSender(messenger: messenger, store: store, groupSpread: 0)
        let result = await sender.send("meet at noon", files: [], preview: nil, to: [bob])

        XCTAssertEqual(result, ShareSender.Result(handled: [bob.id]))
        XCTAssertEqual(messenger.sent.map(\.to), ["bob"])
        let record = try XCTUnwrap(store.records().first)
        XCTAssertEqual(record.id.uuidString, messenger.sent.first?.payload.id)
        XCTAssertEqual(record.chatID, bob.id)
        XCTAssertEqual(record.state, .sent)
        XCTAssertEqual(record.expires, 60)

        let sentFolder = store.folder.appending(path: "Sent")
        let file = try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: sentFolder, includingPropertiesForKeys: nil).first)
        XCTAssertNil(try Data(contentsOf: file).range(of: Data("meet at noon".utf8)), "Nothing readable on disk")
    }

    func testAGroupRecordsWhoWasReached() async throws {
        let messenger = Recorder(), store = try store()
        messenger.unreachable = ["carol"]
        var group = ShareDestination(id: UUID(), kind: .group, name: "Hikers", tone: .pine)
        group.members = [.init(accountID: "bob"), .init(accountID: "carol")]
        let result = await ShareSender(messenger: messenger, store: store, groupSpread: 0).send("hi", files: [], preview: nil, to: [group])

        XCTAssertTrue(result.someNotSent)
        XCTAssertEqual(store.records().first?.members, ["bob": true, "carol": false])
        XCTAssertEqual(store.records().first?.state, .sent)
    }

    func testNotesAreNeverSent() async throws {
        let messenger = Recorder(), store = try store()
        let notes = ShareDestination(id: UUID(), kind: .notes, name: "Notes", tone: .slate)
        _ = await ShareSender(messenger: messenger, store: store).send("remember", files: [], preview: nil, to: [notes])
        XCTAssertTrue(messenger.sent.isEmpty)
        XCTAssertEqual(store.records().first?.state, .sent)
    }

    func testAFileThatCannotGoUpSendsNothing() async throws {
        let messenger = Recorder(), store = try store()
        let file = PickedFile(url: URL(fileURLWithPath: "/nowhere"), description: AttachmentDescription(
            kind: .file, contentType: "application/pdf", fileName: "a.pdf"))
        let result = await ShareSender(messenger: messenger, attachments: nil, store: store).send("", files: [file], preview: nil, to: [person("bob")])
        XCTAssertTrue(result.uploadFailed)
        XCTAssertTrue(result.handled.isEmpty)
        XCTAssertTrue(messenger.sent.isEmpty)
        XCTAssertTrue(store.records().isEmpty)
    }
}
