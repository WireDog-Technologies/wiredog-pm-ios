import XCTest
@testable import WireDogMessenger

/// The smaller features added in the polish round: group pictures, nicknames, alerts for the open chat, view-once text.
final class SessionFeatureTests: XCTestCase {
    private func group(editInfo: GroupWho) -> GroupState {
        let admin = GroupPerson(accountID: "admin", name: "Admin", role: .admin, deliveryKey: nil)
        let member = GroupPerson(accountID: "member", name: "Member", role: .member, deliveryKey: nil)
        var state = GroupState(id: "g", version: 1, title: "Friends", members: [admin, member], timer: nil)
        state.permissions.editInfo = editInfo
        return state
    }

    func testOnlyAnAdminMayChangeTheGroupPictureWhenEditingIsAdminOnly() {
        let state = group(editInfo: .admins)
        let changed = state.settingPhoto("0011223344556677")
        XCTAssertEqual(GroupRules.check(old: state, new: changed, actor: "member"), .notAllowedToEditInfo)
        XCTAssertNil(GroupRules.check(old: state, new: changed, actor: "admin"))
    }

    func testAnyMemberMayChangeTheGroupPictureWhenEveryoneMayEdit() {
        let state = group(editInfo: .members)
        XCTAssertNil(GroupRules.check(old: state, new: state.settingPhoto("0011223344556677"), actor: "member"))
    }

    func testAPictureHasTheSameFingerprintOnEveryPhoneAndAGroupWithoutOneIsUnchanged() {
        let a = GroupState.photoHash(Data([1, 2, 3])), b = GroupState.photoHash(Data([1, 2, 3]))
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.count, 16)
        XCTAssertNotEqual(a, GroupState.photoHash(Data([1, 2, 4])))
        // A group made before pictures existed still reads, and has none.
        let old = group(editInfo: .members)
        XCTAssertNil(old.photo)
        let decoded = try? JSONDecoder().decode(GroupState.self, from: JSONEncoder().encode(old))
        XCTAssertEqual(decoded, old)
    }

    func testANicknameSurvivesBeingSavedAndAnOlderFileStillLoads() throws {
        let saved = ArchivedPerson(name: "PlumOtter", tone: .plum, age: .overAYear, nickname: "Mom")
        let back = try JSONDecoder().decode(ArchivedPerson.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(back.nickname, "Mom")
        // A file saved before nicknames were kept has no such key.
        let older = ArchivedPerson(name: "PlumOtter", tone: .plum, age: .overAYear)
        let json = String(data: try JSONEncoder().encode(older), encoding: .utf8) ?? ""
        XCTAssertFalse(json.contains("nickname"))
        XCTAssertNil(try JSONDecoder().decode(ArchivedPerson.self, from: Data(json.utf8)).nickname)
    }

    func testAnAlertKnowsWhichOneConversationItIsFor() {
        let text = Payload(kind: .text, text: "hi")
        XCTAssertEqual(NotificationContent.thread(for: [Incoming(from: "alice", payload: text)]), "alice")
        XCTAssertNil(NotificationContent.thread(for: [Incoming(from: "alice", payload: text), Incoming(from: "bob", payload: text)]))
        var inGroup = Payload(kind: .text, text: "hi")
        inGroup.group = GroupRef(id: "g1", version: 1, hash: nil)
        XCTAssertEqual(NotificationContent.thread(for: [Incoming(from: "alice", payload: inGroup), Incoming(from: "bob", payload: inGroup)]), "g1")
        XCTAssertNil(NotificationContent.thread(for: []))
    }

    func testAViewOnceFileIsNamedWithoutSayingWhatIsInIt() {
        var description = AttachmentDescription(kind: .image, contentType: "image/jpeg", fileName: nil, width: 10, height: 10,
                                                duration: nil, preview: Data([1, 2, 3]))
        description.viewOnce = true
        let pointer = AttachmentPointer.placeholder(for: description, size: 100)
        XCTAssertEqual(pointer.viewOnce, true)
        XCTAssertEqual(AttachmentPointer.summary(of: [pointer]), "View-once photo")
        description.kind = .video
        XCTAssertEqual(AttachmentPointer.summary(of: [AttachmentPointer.placeholder(for: description, size: 100)]), "View-once video")
        description.viewOnce = false
        description.kind = .image
        XCTAssertEqual(AttachmentPointer.summary(of: [AttachmentPointer.placeholder(for: description, size: 100)]), "Photo")
    }

    func testAHandleBeingTypedIsOnlyWrongOnceItCanNeverBeRight() {
        XCTAssertEqual(Handle.progress(""), .empty)
        // Every step of typing a real one is still "typing", never wrong.
        let real = "purplecow.kmtp4827"
        for length in 1..<real.count { XCTAssertEqual(Handle.progress(String(real.prefix(length))), .typing, "after \(length) characters") }
        XCTAssertEqual(Handle.progress(real), .valid)
        XCTAssertEqual(Handle.progress("  PurpleCow.KMTP4827 "), .valid)
        // Things that can never become a handle.
        XCTAssertEqual(Handle.progress("purple cow"), .wrong(.character))
        XCTAssertEqual(Handle.progress("purplecow.kaaa"), .wrong(.vowel))
        XCTAssertEqual(Handle.progress("ab.kmtp4827"), .wrong(.shortName))
        XCTAssertEqual(Handle.progress("purplecow.kmtp48271"), .wrong(.tooLong))
        XCTAssertEqual(Handle.progress("purplecow.kmtp12x4"), .wrong(.format))
        XCTAssertEqual(Handle.progress("a.b.c"), .wrong(.format))
    }

    func testAMessageStartedAndNotSentIsKeptWithItsChatAndOlderFilesStillLoad() throws {
        var saved = ArchivedChat(id: UUID(), accountID: "a", person: ArchivedPerson(name: "A", tone: .plum, age: .overAYear),
                                 preview: "", time: "", unread: 0, messages: [])
        saved.draft = "Running a bit late, see you at"
        let back = try JSONDecoder().decode(ArchivedChat.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(back.draft, "Running a bit late, see you at")
        saved.draft = nil
        let json = String(data: try JSONEncoder().encode(saved), encoding: .utf8) ?? ""
        XCTAssertNil(try JSONDecoder().decode(ArchivedChat.self, from: Data(json.utf8)).draft)
    }

    // MARK: Mentions, timed mute, chat list

    func testOnlySensibleMentionsAreKept() {
        let text = "hi @Maya and @Sam"
        let maya = Mention(id: "maya-account", start: 3, length: 5)
        let sam = Mention(id: "sam-account-1", start: 12, length: 4)
        XCTAssertEqual(Clean.mentions([sam, maya], in: text)?.map(\.id), ["maya-account", "sam-account-1"], "Put in order")
        XCTAssertNil(Clean.mentions([Mention(id: "maya-account", start: 14, length: 9)], in: text), "Past the end of the text")
        XCTAssertNil(Clean.mentions([Mention(id: "short", start: 3, length: 5)], in: text), "Not an account")
        XCTAssertEqual(Clean.mentions([maya, Mention(id: "sam-account-1", start: 5, length: 4)], in: text)?.count, 1, "Overlapping ones are dropped")
        XCTAssertNil(Clean.mentions(nil, in: text))
        XCTAssertNil(Clean.mentions([maya], in: nil))
    }

    func testAMessageNamingYouStillAlertsInAMutedGroupUnlessThatIsTurnedOff() {
        var directory = NotificationDirectory()
        directory.known = ["maya-account"]
        directory.me = "my-account-id"
        let groupID = UUID().uuidString
        directory.groups = [groupID: GroupLabel(title: "Friends", names: ["maya-account": "Maya"], muted: true)]
        var payload = Payload(kind: .text, text: "hey @me look")
        payload.group = GroupRef(id: groupID, version: 1, hash: nil)
        let plain = NotificationContent.make(for: [Incoming(from: "maya-account", payload: payload)], directory: directory, preview: .full)
        XCTAssertEqual(plain?.quiet, true, "A muted group is quiet")

        payload.mentions = [Mention(id: "my-account-id", start: 4, length: 3)]
        let naming = NotificationContent.make(for: [Incoming(from: "maya-account", payload: payload)], directory: directory, preview: .full)
        XCTAssertNotEqual(naming?.quiet, true, "A message that names you comes through")

        directory.whileMuted = WhileMuted(calls: true, mentions: false, replies: true)
        let off = NotificationContent.make(for: [Incoming(from: "maya-account", payload: payload)], directory: directory, preview: .full)
        XCTAssertEqual(off?.quiet, true, "Unless that exception is off")
    }

    func testATimedMuteEndsByItselfEvenWhenTheAppIsClosed() {
        var directory = NotificationDirectory()
        directory.muted = ["alice"]
        let until = Date(timeIntervalSince1970: 1_000)
        directory.mutedUntil = ["alice": until]
        XCTAssertTrue(directory.isMuted("alice", group: false, at: Date(timeIntervalSince1970: 999)))
        XCTAssertFalse(directory.isMuted("alice", group: false, at: Date(timeIntervalSince1970: 1_001)), "The time has run out")
        directory.mutedUntil = nil
        XCTAssertTrue(directory.isMuted("alice", group: false, at: Date(timeIntervalSince1970: 5_000)), "No end: muted until turned off")
        XCTAssertFalse(directory.isMuted("bob", group: false))
        XCTAssertEqual(MuteLength.eightHours.seconds, 8 * 3_600)
        XCTAssertNil(MuteLength.always.seconds)
    }

    func testTheNewChatFieldsSurviveSavingAndOlderFilesStillLoad() throws {
        let person = ArchivedPerson(name: "PlumOtter", tone: .plum, age: .overAYear)
        let until = Date(timeIntervalSince1970: 2_000_000)
        var saved = ArchivedChat(id: UUID(), accountID: "alice", person: person, preview: "", time: "", unread: 0,
                                 pinned: nil, muted: true, disappearing: nil, verified: nil, safetyNumberChanged: nil,
                                 keySince: nil, messages: [])
        saved.mutedUntil = until
        saved.markedUnread = true
        saved.notes = true
        let back = try JSONDecoder().decode(ArchivedChat.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(back.mutedUntil, until)
        XCTAssertEqual(back.markedUnread, true)
        XCTAssertEqual(back.notes, true)
        // A file saved before these existed has none of the keys.
        var older = saved
        older.mutedUntil = nil; older.markedUnread = nil; older.notes = nil
        let json = String(data: try JSONEncoder().encode(older), encoding: .utf8) ?? ""
        let reloaded = try JSONDecoder().decode(ArchivedChat.self, from: Data(json.utf8))
        XCTAssertNil(reloaded.mutedUntil)
        XCTAssertNil(reloaded.markedUnread)
    }

    @MainActor
    func testAMentionAndAQuoteKeepTheirPlaceInASavedMessage() {
        var message = Message(body: .text("hi @Maya"), outgoing: true, time: "", status: .sent)
        message.mentions = [Mention(id: "maya-account", start: 3, length: 5)]
        let original = UUID()
        message.quote = Message.Quote(author: "You", text: "earlier", id: original)
        guard let saved = AppModel.saved(message) else { return XCTFail("Not saved") }
        let back = AppModel.message(saved)
        XCTAssertEqual(back.mentions, message.mentions)
        XCTAssertEqual(back.quote?.id, original)
    }

    @MainActor
    func testTheChatListPutsTheMostRecentOnTopWithinPinnedAndUnpinned() {
        func chat(_ name: String, at seconds: TimeInterval?, pinned: Bool = false) -> Chat {
            var chat = Chat(kind: .direct(Contact(accountID: name, name: name, tone: .plum)), title: name, tone: .plum)
            chat.pinned = pinned
            if let seconds {
                var message = Message(body: .text("x"), outgoing: false, time: "", status: .sent)
                message.sentAt = Date(timeIntervalSince1970: seconds)
                chat.messages = [message]
            }
            return chat
        }
        let list = [chat("old", at: 100), chat("new", at: 300), chat("pinned-old", at: 50, pinned: true),
                    chat("mid", at: 200), chat("empty", at: nil)]
        XCTAssertEqual(AppModel.byRecentActivity(list).map { $0.title }, ["pinned-old", "new", "mid", "old", "empty"])
    }
}
