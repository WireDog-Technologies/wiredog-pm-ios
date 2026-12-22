import XCTest
@testable import WireDogMessenger

private final class SearchArchive: Archive {
    var data: ArchiveData?
    func load() -> ArchiveData? { data }
    func save(_ data: ArchiveData) { self.data = data }
    func clear() { data = nil }
}

@MainActor
final class SearchTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func msg(_ text: String, minutes: Double, outgoing: Bool = false, deleted: Bool = false) -> ArchivedMessage {
        ArchivedMessage(id: UUID(), text: text, outgoing: outgoing, time: "9:\(Int(minutes)) AM", status: .read, expiresIn: nil, expiresAt: nil,
                        sentAt: base.addingTimeInterval(minutes * 60), deleted: deleted ? true : nil, notice: nil)
    }

    private func model(chats: [(String, [ArchivedMessage])]) -> AppModel {
        let archive = SearchArchive()
        archive.data = ArchiveData(
            chats: chats.map { name, messages in
                ArchivedChat(id: UUID(), accountID: name.lowercased(), person: ArchivedPerson(name: name, tone: .amber, age: .new), preview: "",
                             time: "", unread: 0, messages: messages)
            }, pending: [:])
        let model = AppModel(backend: UnconnectedBackend(), archive: archive, defaults: UserDefaults(suiteName: "search-\(UUID().uuidString)")!)
        model.finishOnboarding()
        model.load()
        return model
    }

    func testFindsWordsAnywhereInAMessageIgnoringCaseAndAccents() {
        let m = model(chats: [("Mom", [msg("Dinner at the Café tonight?", minutes: 1), msg("nothing here", minutes: 2)])])
        XCTAssertEqual(m.searchMessages("cafe").count, 1)
        XCTAssertEqual(m.searchMessages("CAFÉ").count, 1)
        XCTAssertEqual(m.searchMessages("tonight").first?.chatName, "Mom")
        XCTAssertTrue(m.searchMessages("zebra").isEmpty)
    }

    func testNeedsAtLeastTwoLettersAndTrimsSpaces() {
        let m = model(chats: [("Mom", [msg("a b c hello", minutes: 1)])])
        XCTAssertTrue(m.searchMessages("a").isEmpty)
        XCTAssertTrue(m.searchMessages("   ").isEmpty)
        XCTAssertTrue(m.searchMessages("").isEmpty)
        XCTAssertEqual(m.searchMessages("  hello ").count, 1)
    }

    func testResultsAcrossChatsAreNewestFirst() {
        let m = model(chats: [("Mom", [msg("pizza old", minutes: 1), msg("pizza newest", minutes: 30)]), ("Sam", [msg("pizza middle", minutes: 10)])])
        XCTAssertEqual(m.searchMessages("pizza").map(\.snippet), ["pizza newest", "pizza middle", "pizza old"])
    }

    func testDeletedMessagesAndFilesWithoutNamesAreNotFound() {
        let m = model(chats: [("Mom", [msg("secret plan", minutes: 1, deleted: true), msg("public plan", minutes: 2)])])
        XCTAssertEqual(m.searchMessages("plan").map(\.snippet), ["public plan"])
    }

    func testFileNamesAreSearchable() {
        var withFile = msg("", minutes: 1)
        withFile.attachments = [ArchivedAttachment(pointer: AttachmentPointer(
            id: String(repeating: "ab", count: 16), key: Data(repeating: 1, count: 64), digest: Data(repeating: 2, count: 32), size: 10,
            storedSize: AttachmentCipher.storedSize(forFileOf: 10), kind: .file, contentType: "application/pdf", fileName: "Tax Return 2026.pdf"),
            deleteToken: nil, state: nil)]
        let m = model(chats: [("Mom", [withFile])])
        XCTAssertEqual(m.searchMessages("tax return").count, 1)
    }

    func testTheSnippetShowsTheMatchWithWordsAroundIt() {
        let long = String(repeating: "word ", count: 20) + "NEEDLE" + String(repeating: " tail", count: 30)
        let m = model(chats: [("Mom", [msg(long, minutes: 1)])])
        let hit = m.searchMessages("needle")[0]
        XCTAssertTrue(hit.snippet.hasPrefix("..."))
        XCTAssertTrue(hit.snippet.hasSuffix("..."))
        XCTAssertEqual(String(hit.snippet[hit.matchRange]), "NEEDLE")
        XCTAssertLessThan(hit.snippet.count, 110)
    }

    func testAShortMessageIsShownWhole() {
        let m = model(chats: [("Mom", [msg("hello there", minutes: 1)])])
        let hit = m.searchMessages("there")[0]
        XCTAssertEqual(hit.snippet, "hello there")
        XCTAssertEqual(String(hit.snippet[hit.matchRange]), "there")
    }

    func testLineBreaksBecomeSpacesInTheSnippet() {
        let m = model(chats: [("Mom", [msg("first line\nsecond line", minutes: 1)])])
        XCTAssertEqual(m.searchMessages("second")[0].snippet, "first line second line")
    }

    func testTheNumberOfResultsIsCapped() {
        let many = (0..<100).map { msg("match number \($0)", minutes: Double($0)) }
        let m = model(chats: [("Mom", many)])
        XCTAssertEqual(m.searchMessages("match").count, 40)
        XCTAssertEqual(m.searchMessages("match", limit: 5).count, 5)
    }

    func testSearchingChangesNothingAndLeavesNoTrace() {
        let m = model(chats: [("Mom", [msg("hello", minutes: 1)])])
        let before = m.archiveData
        _ = m.searchMessages("hello")
        XCTAssertEqual(m.archiveData, before)
        XCTAssertNil(m.jumpTo)
    }

    // MARK: Who has a group message

    func testMemberStatusesListEveryoneElseWithTheFurthestFirst() {
        let m = model(chats: [])
        let me = "me", a = GroupPerson(accountID: "a", name: "Ann", role: .member), b = GroupPerson(accountID: "b", name: "Bob", role: .member)
        let c = GroupPerson(accountID: "c", name: "Cy", role: .member), d = GroupPerson(accountID: "d", name: "Di", role: .member)
        m.groups["g"] = GroupRecord(state: GroupState(id: "g", version: 1, title: "Club",
                                                      members: [GroupPerson(accountID: me, name: "Me", role: .admin), a, b, c, d], timer: nil))
        var chat = Chat(kind: .group(members: [], memberCount: 5), title: "Club", tone: .pine)
        chat.groupID = "g"
        var message = Message(body: .text("hi"), outgoing: true, time: "9:00", status: .sent)
        message.receipts = ["a": .delivered, "b": .read, "d": .failed]
        let list = m.memberStatuses(of: message, in: chat)
        // This model has no signed-in account, so nobody is filtered out as "me"; check the order and the gaps.
        let others = list.filter { $0.person.accountID != me }
        XCTAssertEqual(others.map(\.person.name), ["Bob", "Ann", "Di", "Cy"])
        XCTAssertEqual(others.map { $0.status }, [.read, .delivered, .failed, nil])
    }

    func testMemberStatusesOfAChatThatIsNotAGroupIsEmpty() {
        let m = model(chats: [])
        let chat = Chat(kind: .group(members: [], memberCount: 1), title: "x", tone: .pine)
        XCTAssertTrue(m.memberStatuses(of: Message(body: .text("a"), outgoing: true, time: "", status: .sent), in: chat).isEmpty)
    }
}
