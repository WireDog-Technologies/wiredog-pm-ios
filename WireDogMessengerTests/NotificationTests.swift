import XCTest
@testable import WireDogMessenger

private final class MemoryKey: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

final class NotificationContentTests: XCTestCase {
    private let friend = "11111111-1111-4111-8111-111111111111"
    private let other = "22222222-2222-4222-8222-222222222222"
    private let stranger = "33333333-3333-4333-8333-333333333333"
    private let blocked = "44444444-4444-4444-8444-444444444444"
    private let asker = "55555555-5555-4555-8555-555555555555"

    private var directory: NotificationDirectory {
        NotificationDirectory(known: [friend, other], names: [friend: "Mom", other: "MapleFox"], requesters: [asker],
                              blocked: [blocked])
    }

    private func text(_ body: String, from: String? = nil) -> Incoming {
        Incoming(from: from ?? friend, payload: Payload(kind: .text, text: body))
    }

    func testTheIconNumberGrowsByWhatCountsAsUnread() {
        var withMuted = directory
        withMuted.muted = [other]
        let items = [
            text("hi", from: friend), text("hi again", from: friend),   // two from a friend
            text("muted", from: other),                                  // a muted chat doesn't count
            text("blocked", from: blocked),                              // blocked doesn't count
            text("stranger", from: stranger),                            // not someone you chat with
            Incoming(from: stranger, payload: Payload(kind: .request, name: "New", text: "Hello")), // a new request does
            Incoming(from: friend, payload: Payload(kind: .typing)),     // typing doesn't
        ]
        XCTAssertEqual(NotificationContent.newUnread(for: items, directory: withMuted), 3)
        XCTAssertEqual(NotificationContent.newUnread(for: [], directory: withMuted), 0)
    }

    func testAMessageShowsWhoAndWhat() {
        XCTAssertEqual(NotificationContent.make(for: [text("running 5 minutes late")], directory: directory, preview: .full),
                       NotificationText(title: "Mom", body: "running 5 minutes late"))
    }

    func testNameOnlyHidesTheMessage() {
        XCTAssertEqual(NotificationContent.make(for: [text("secret plans")], directory: directory, preview: .nameOnly),
                       NotificationText(title: "Mom", body: "New message"))
    }

    func testWhatThePersonWroteOnAnotherDeviceMakesNoAlertAndNoReceipt() {
        // A copy of a message the person sent from their iPad: it comes from their own account.
        var copy = Payload(kind: .text, text: "sent from the iPad", id: UUID().uuidString)
        copy.synced = true
        copy.syncedTo = friend
        let mine = Incoming(from: "99999999-9999-4999-8999-999999999999", payload: copy)
        XCTAssertNil(NotificationContent.make(for: [mine], directory: directory, preview: .full))
        XCTAssertTrue(NotificationContent.deliveries(for: [mine], directory: directory).isEmpty)
        // With a real message after it, only the real one is shown.
        XCTAssertEqual(NotificationContent.make(for: [text("real"), mine], directory: directory, preview: .full)?.body, "real")
    }

    func testNoneLeavesTheGenericAlert() {
        XCTAssertNil(NotificationContent.make(for: [text("hi")], directory: directory, preview: .none))
    }

    func testTheLastMessageIsShown() {
        let items = [text("first"), text("second"), text("third")]
        XCTAssertEqual(NotificationContent.make(for: items, directory: directory, preview: .full)?.body, "third")
    }

    func testSeveralPeopleGiveACountAndNoNames() {
        let items = [text("a"), text("b", from: other)]
        XCTAssertEqual(NotificationContent.make(for: items, directory: directory, preview: .full),
                       NotificationText(title: "WireDog Messenger", body: "2 new messages"))
    }

    func testTypingAndReceiptsNeverMakeAnAlert() {
        let quiet: [Payload.Kind] = [.typing, .typingStopped, .delivered, .read, .timer, .delete, .profile]
        for kind in quiet {
            XCTAssertNil(NotificationContent.make(for: [Incoming(from: friend, payload: Payload(kind: kind))],
                                                  directory: directory, preview: .full), "\(kind)")
        }
        // A message next to quiet ones is still the one shown.
        let mixed = [text("hello"), Incoming(from: friend, payload: Payload(kind: .typing))]
        XCTAssertEqual(NotificationContent.make(for: mixed, directory: directory, preview: .full)?.body, "hello")
    }

    func testABlockedPersonShowsNothing() {
        XCTAssertNil(NotificationContent.make(for: [text("hi", from: blocked)], directory: directory, preview: .full))
        // Even next to someone else's, theirs is not counted.
        let items = [text("hi", from: blocked), text("hello")]
        XCTAssertEqual(NotificationContent.make(for: items, directory: directory, preview: .full)?.title, "Mom")
    }

    func testSomeoneWeDoNotKnowGetsNoNameAndNoText() {
        XCTAssertNil(NotificationContent.make(for: [text("hi", from: stranger)], directory: directory, preview: .full))
    }

    func testARequestHidesTheMessageAndShowsTheNameTheySentAsText() {
        let request = Incoming(from: stranger, payload: Payload(kind: .request, name: "BraveEagle", text: "my private hello"))
        let made = NotificationContent.make(for: [request], directory: directory, preview: .full)
        XCTAssertEqual(made, NotificationText(title: "Message request", body: "BraveEagle wants to message you"))
        XCTAssertFalse(made!.body.contains("private"))
        // Nothing about the person is looked up, so a name made to look like something else stays a plain name.
        let tricky = Incoming(from: stranger, payload: Payload(kind: .request, name: String(repeating: "x", count: 200), text: "hi"))
        XCTAssertLessThanOrEqual(NotificationContent.make(for: [tricky], directory: directory, preview: .nameOnly)!.body.count, 80)
    }

    func testMoreMessagesFromSomeoneWhoOnlyAskedShowNoContent() {
        XCTAssertEqual(NotificationContent.make(for: [text("another", from: asker)], directory: directory, preview: .full),
                       NotificationText(title: "Message request", body: "You have a new message request"))
    }

    func testAcceptEditAndReaction() {
        let accept = Incoming(from: friend, payload: Payload(kind: .accept, name: "Mom"))
        XCTAssertEqual(NotificationContent.make(for: [accept], directory: directory, preview: .full),
                       NotificationText(title: "Mom", body: "Accepted your message request"))
        let edit = Incoming(from: friend, payload: Payload(kind: .edit, text: "new words", id: "x"))
        XCTAssertEqual(NotificationContent.make(for: [edit], directory: directory, preview: .full)?.body, "Edited a message")
        let react = Incoming(from: friend, payload: Payload(kind: .react, text: "👍", id: "x"))
        XCTAssertEqual(NotificationContent.make(for: [react], directory: directory, preview: .full)?.body, "Reacted 👍 to a message")
        let unreact = Incoming(from: friend, payload: Payload(kind: .react, text: "", id: "x"))
        XCTAssertEqual(NotificationContent.make(for: [unreact], directory: directory, preview: .full)?.body, "Reacted to a message")
    }

    func testLongAndMultiLineTextIsOneShortLine() {
        let long = String(repeating: "word ", count: 100)
        let made = NotificationContent.make(for: [text(long)], directory: directory, preview: .full)!
        XCTAssertLessThanOrEqual(made.body.count, NotificationContent.longestPreview + 1)
        XCTAssertTrue(made.body.hasSuffix("…"))
        XCTAssertEqual(NotificationContent.make(for: [text("line one\nline two\r\nthree")], directory: directory, preview: .full)?.body,
                       "line one line two three")
        XCTAssertEqual(NotificationContent.make(for: [text("   ")], directory: directory, preview: .full)?.body, "New message")
    }

    func testNothingNewMeansNoChange() {
        XCTAssertNil(NotificationContent.make(for: [], directory: directory, preview: .full))
    }

    func testAMutedChatIsQuietAndRevealsNothing() {
        var muted = directory
        muted.muted = [friend]
        for preview in NotificationPreview.allCases {
            XCTAssertEqual(NotificationContent.make(for: [text("secret plans")], directory: muted, preview: preview),
                           NotificationText(title: "WireDog Messenger", body: "New message", quiet: true), "\(preview)")
        }
        // Someone who is not muted still gets a normal alert, and the muted person is left out of it.
        let both = [text("from mom"), text("from other", from: other)]
        XCTAssertEqual(NotificationContent.make(for: both, directory: muted, preview: .full),
                       NotificationText(title: "MapleFox", body: "from other"))
        // Muted people are never counted among "N new messages".
        var twoMuted = directory
        twoMuted.muted = [friend, other]
        XCTAssertEqual(NotificationContent.make(for: both, directory: twoMuted, preview: .full)?.quiet, true)
        // Typing and receipts from a muted chat change nothing.
        let typing = Incoming(from: friend, payload: Payload(kind: .typing))
        XCTAssertNil(NotificationContent.make(for: [typing], directory: muted, preview: .full))
        // A directory saved before mute existed still reads, and alerts as before.
        XCTAssertEqual(NotificationContent.make(for: [text("hi")], directory: directory, preview: .full)?.body, "hi")
    }

    // MARK: Groups

    private func groupDirectory(muted: Bool = false) -> (NotificationDirectory, String) {
        let id = UUID().uuidString.lowercased()
        var d = directory
        d.groups = [id: GroupLabel(title: "Book club", names: [friend: "Mom", stranger: "Sam"], muted: muted)]
        return (d, id)
    }

    private func inGroup(_ id: String, _ body: String, from: String) -> Incoming {
        Incoming(from: from, payload: Payload(kind: .text, text: body, id: UUID().uuidString,
                                              group: GroupRef(id: id, version: 3, hash: nil)))
    }

    func testAGroupAlertShowsTheGroupThenWhoWrote() {
        let (d, id) = groupDirectory()
        XCTAssertEqual(NotificationContent.make(for: [inGroup(id, "see you at 7", from: stranger)], directory: d, preview: .full),
                       NotificationText(title: "Book club", body: "Sam: see you at 7"), "A member who isn't a contact still has a name")
        XCTAssertEqual(NotificationContent.make(for: [inGroup(id, "secret", from: friend)], directory: d, preview: .nameOnly),
                       NotificationText(title: "Book club", body: "New message"))
        XCTAssertNil(NotificationContent.make(for: [inGroup(id, "hi", from: friend)], directory: d, preview: .none))
    }

    func testAMutedGroupIsQuietAndNamesNothing() {
        let (d, id) = groupDirectory(muted: true)
        XCTAssertEqual(NotificationContent.make(for: [inGroup(id, "hello", from: friend)], directory: d, preview: .full),
                       NotificationText(title: "WireDog Messenger", body: "New message", quiet: true))
    }

    func testMessagesFromAGroupAndAPersonAreJustCounted() {
        let (d, id) = groupDirectory()
        let both = [inGroup(id, "a", from: friend), text("b", from: other)]
        XCTAssertEqual(NotificationContent.make(for: both, directory: d, preview: .full),
                       NotificationText(title: "WireDog Messenger", body: "2 new messages"))
    }

    func testAGroupMemberWeDoNotKnowOrAGroupWeAreNotInShowsNothing() {
        let (d, id) = groupDirectory()
        XCTAssertNil(NotificationContent.make(for: [inGroup(id, "hi", from: blocked)], directory: d, preview: .full))
        XCTAssertNil(NotificationContent.make(for: [inGroup(UUID().uuidString.lowercased(), "hi", from: friend)], directory: d, preview: .full))
        XCTAssertNil(NotificationContent.make(for: [inGroup(id, "hi", from: UUID().uuidString.lowercased())], directory: d, preview: .full))
    }

    func testAGroupInvitationAlertNamesWhoAskedAndToWhat() {
        let state = GroupState(id: UUID().uuidString.lowercased(), version: 1, title: "Hikers",
                               members: [GroupPerson(accountID: friend, name: "Mom", role: .admin, deliveryKey: nil)], timer: nil)
        let invite = Incoming(from: friend, payload: Payload(kind: .groupInvite, group: state.reference, state: state))
        XCTAssertEqual(NotificationContent.make(for: [invite], directory: directory, preview: .full),
                       NotificationText(title: "Group invite", body: "Mom invited you to \u{201C}Hikers\u{201D}"))
        XCTAssertEqual(NotificationContent.make(for: [invite], directory: directory, preview: .nameOnly)?.body, "You have a new group invite")
        let stranger = Incoming(from: self.stranger, payload: invite.payload)
        XCTAssertNil(NotificationContent.make(for: [stranger], directory: directory, preview: .full), "Only people we know can invite us")
    }

    func testReceiptsGoToGroupMembersWeShareAGroupWith() {
        let id = UUID().uuidString.lowercased()
        var d = directory
        d.known.insert(stranger)
        let mid = UUID().uuidString
        let made = NotificationContent.deliveries(
            for: [Incoming(from: stranger, payload: Payload(kind: .text, text: "x", id: mid, group: GroupRef(id: id, version: 1, hash: nil)))],
            directory: d)
        XCTAssertEqual(made.first?.sender, stranger)
        XCTAssertEqual(made.first?.ids, [mid])
    }

    func testDeliveredNoticesGoToPeopleWeChatWithForTextsOnly() {
        let ids = (0..<9).map { _ in UUID().uuidString }
        let items = [
            Incoming(from: friend, payload: Payload(kind: .text, text: "a", id: ids[0])),
            Incoming(from: other, payload: Payload(kind: .text, text: "b", id: ids[1])),
            Incoming(from: friend, payload: Payload(kind: .text, text: "c", id: ids[2])),
            Incoming(from: friend, payload: Payload(kind: .typing)),
            Incoming(from: friend, payload: Payload(kind: .text, text: "no id")),
            Incoming(from: blocked, payload: Payload(kind: .text, text: "x", id: ids[3])),
            Incoming(from: asker, payload: Payload(kind: .text, text: "y", id: ids[4])),
            Incoming(from: stranger, payload: Payload(kind: .text, text: "z", id: ids[5])),
            Incoming(from: friend, payload: Payload(kind: .react, text: "👍", id: ids[6])),
            Incoming(from: friend, payload: Payload(kind: .text, text: "bad id", id: "not-a-uuid")),
        ]
        let made = NotificationContent.deliveries(for: items, directory: directory)
        XCTAssertEqual(made.map(\.sender), [friend, other])
        XCTAssertEqual(made[0].ids, [ids[0], ids[2]])
        XCTAssertEqual(made[1].ids, [ids[1]])
    }

    func testTheSettingDefaultsToNameAndMessage() {
        // A throwaway store: running tests on a phone must never change the person's real setting.
        let defaults = UserDefaults(suiteName: "preview-\(UUID().uuidString)")!
        XCTAssertEqual(NotificationPreview.current(in: defaults), .full)
        defaults.set("nameOnly", forKey: NotificationPreview.key)
        XCTAssertEqual(NotificationPreview.current(in: defaults), .nameOnly)
        defaults.set("nonsense", forKey: NotificationPreview.key)
        XCTAssertEqual(NotificationPreview.current(in: defaults), .full)
    }
}

final class SharedStorageTests: XCTestCase {
    private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

    func testTheNameListIsSealedAndReadsBack() throws {
        let store = NotificationDirectoryStore(file: folder().appending(path: "directory.json"), vault: LocalVault(keyStore: MemoryKey()))
        store.save(NotificationDirectory(known: ["abc"], names: ["abc": "SecretName"], requesters: ["r"], blocked: ["b"]))
        XCTAssertNil(try Data(contentsOf: store.file).range(of: Data("SecretName".utf8)))
        XCTAssertEqual(store.load().names["abc"], "SecretName")
        XCTAssertEqual(store.load().blocked, ["b"])
        store.clear()
        XCTAssertEqual(store.load(), NotificationDirectory())
    }

    func testEarlierFilesMoveToTheSharedFolderOnce() throws {
        let old = folder(), new = folder()
        for name in AppGroup.movedFiles {
            let file = old.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(name.utf8).write(to: file)
        }
        AppGroup.migrate(from: old, to: new)
        for name in AppGroup.movedFiles {
            XCTAssertEqual(try Data(contentsOf: new.appending(path: name)), Data(name.utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: old.appending(path: name).path))
        }
        // A file already there is never overwritten.
        try Data("newer".utf8).write(to: new.appending(path: "Messages/chats.json"))
        try Data("older".utf8).write(to: old.appending(path: "Messages/chats.json"))
        AppGroup.migrate(from: old, to: new)
        XCTAssertEqual(try Data(contentsOf: new.appending(path: "Messages/chats.json")), Data("newer".utf8))
    }

    func testTheIncomingQueueKeepsThingsInOrderAndHandsEachOverOnce() throws {
        let store = InboundStore(file: folder().appending(path: "inbound.json"), vault: LocalVault(keyStore: MemoryKey()))
        var queue = store.load()
        XCTAssertEqual(queue, InboundQueue())
        queue.add([Incoming(from: "a", payload: Payload(kind: .text, text: "one"))], ids: ["1"])
        queue.add([Incoming(from: "a", payload: Payload(kind: .text, text: "two"))], ids: ["2"])
        store.save(queue)
        XCTAssertNil(try Data(contentsOf: store.file).range(of: Data("one".utf8)), "Messages are sealed on disk")

        var again = store.load()
        XCTAssertEqual(again.seen, ["1", "2"])
        XCTAssertEqual(again.drain().map(\.payload.text), ["one", "two"])
        store.save(again)
        XCTAssertTrue(store.load().items.isEmpty)
        XCTAssertEqual(store.load().seen, ["1", "2"], "Still remembered after being handed over")
    }

    func testTheQueueOnlyRemembersRecentIDs() {
        var queue = InboundQueue()
        queue.add([], ids: (0..<(InboundQueue.rememberSeen + 50)).map(String.init))
        XCTAssertEqual(queue.seen.count, InboundQueue.rememberSeen)
        XCTAssertEqual(queue.seen.last, String(InboundQueue.rememberSeen + 49))
    }

    func testTheLockKeepsTwoWritersApart() async throws {
        let directory = folder()
        let counter = directory.appending(path: "counter")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("0".utf8).write(to: counter)
        let lock = FileLock(url: directory.appending(path: "lock"))
        // Two kinds of caller doing read, wait, write: without the lock, increments are lost.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<10 {
                        try? lock.exclusively {
                            let value = Int(String(decoding: (try? Data(contentsOf: counter)) ?? Data(), as: UTF8.self)) ?? 0
                            usleep(300)
                            try? Data("\(value + 1)".utf8).write(to: counter)
                        }
                    }
                }
            }
        }
        XCTAssertEqual(String(decoding: try Data(contentsOf: counter), as: UTF8.self), "80")
    }
}


final class MessagePaddingTests: XCTestCase {
    func testMessagesAreRoundedUpToStandardSizesAndStillRead() throws {
        let short = try JSONEncoder().encode(Payload(kind: .text, text: "hi", id: UUID().uuidString))
        let longer = try JSONEncoder().encode(Payload(kind: .text, text: String(repeating: "a", count: 120), id: UUID().uuidString))
        let a = MessagePadding.padded(short), b = MessagePadding.padded(longer)
        XCTAssertEqual(a.count, 256)
        XCTAssertEqual(a.count, b.count, "A short message and a longer one look the same size")
        XCTAssertEqual(try JSONDecoder().decode(Payload.self, from: a).text, "hi", "The padding is ignored by the reader")
        XCTAssertEqual(try JSONDecoder().decode(Payload.self, from: b).text?.count, 120)
        XCTAssertEqual(MessagePadding.size(for: 0), 256)
        XCTAssertEqual(MessagePadding.size(for: 256), 256)
        XCTAssertEqual(MessagePadding.size(for: 257), 512)
        XCTAssertEqual(MessagePadding.size(for: 4_096), 4_096)
        XCTAssertEqual(MessagePadding.size(for: 4_097), 5_120)
        XCTAssertEqual(MessagePadding.padded(Data(repeating: 1, count: 9_000)).count, 9_216)
    }

    @MainActor func testSeveralChangesToSettingsGoAsOneMessageHoldingTheLatestOfEach() {
        var first = Payload(kind: .preferences)
        first.preferences = [PreferenceChange(key: "a", value: "1", at: 10), PreferenceChange(key: "b", value: "1", at: 10)]
        var second = Payload(kind: .preferences, avatar: Data([1, 2, 3]))
        second.preferences = [PreferenceChange(key: "a", value: "0", at: 20)]
        let merged = ServerMessenger.merged([first, second])
        XCTAssertEqual(merged.preferences?.map(\.key), ["a", "b"])
        XCTAssertEqual(merged.preferences?.first { $0.key == "a" }?.value, "0", "The later change to a setting wins")
        XCTAssertEqual(merged.preferences?.first { $0.key == "b" }?.value, "1")
        XCTAssertEqual(merged.avatar, Data([1, 2, 3]))
    }

    func testSettingsFromOutsideAreCheckedAndLimited() {
        var many = Payload(kind: .preferences)
        many.preferences = (0..<200).map { PreferenceChange(key: "k\($0)", value: "1", at: 5) }
            + [PreferenceChange(key: String(repeating: "x", count: 200), value: "1", at: 5),
               PreferenceChange(key: "ok", value: String(repeating: "v", count: 500), at: 5),
               PreferenceChange(key: "no\nline", value: "1", at: 5),
               PreferenceChange(key: "neverwhen", value: "1", at: 0)]
        let cleaned = Clean.payload(many).preferences ?? []
        XCTAssertLessThanOrEqual(cleaned.count, 60)
        XCTAssertFalse(cleaned.contains { $0.key.count > 90 || $0.value.count > 200 || $0.key.contains("\n") || $0.at <= 0 })
    }

    // MARK: Asking for notifications again from Settings

    func testSettingsOffersToAskAgainOnlyWhenIOSWillAllowIt() {
        XCTAssertEqual(Notifications.offer(for: .notDetermined), .turnOn, "Never asked, or Not now at signup: the app can ask again")
        XCTAssertEqual(Notifications.offer(for: .denied), .openSettings, "Said no to iOS: only iOS Settings can change it")
        for allowed: UNAuthorizationStatus in [.authorized, .provisional, .ephemeral] {
            XCTAssertEqual(Notifications.offer(for: allowed), .nothing, "Already allowed: offer nothing (\(allowed.rawValue))")
        }
    }
}
