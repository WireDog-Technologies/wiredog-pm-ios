import LibSignalClient
import XCTest
@testable import WireDogMessenger

/// A pretend network joining several phones, so a group can be tested the way it really works: every member has
/// its own copy of the group, and they only know what they are told.
@MainActor
private final class Mesh {
    var phones: [String: MeshMessenger] = [:]
    /// Accounts whose phones are off: what is sent to them is lost.
    var off: Set<String> = []
    /// Messages in flight that are held back, to make them arrive late or out of order.
    var holding = false
    var held: [(Incoming, String)] = []
}

@MainActor
private final class MeshMessenger: Messenger {
    let id = UUID().uuidString.lowercased()
    let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
    unowned let mesh: Mesh
    var waiting: [Incoming] = []
    /// What this phone would get from the server as its age voucher. Nil: the server can't make one.
    var voucher: AgeProof?
    func ageProof() async -> AgeProof? { voucher }
    /// What the server would give as relay access for a call. Nil: no relay.
    var relays: [RelayServer]?
    func relayServers() async -> [RelayServer]? { relays }
    var sent: [(payload: Payload, to: String, key: Data?)] = []
    var isLive: Bool { true }
    var socketConnected: Bool { true }
    var me: MessengerIdentity? { MessengerIdentity(accountID: id, deliveryKey: key) }
    var known: [String: Data] = [:]

    init(mesh: Mesh) {
        self.mesh = mesh
        mesh.phones[id] = self
    }

    func wakeups() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func deliveryKey(for accountID: String) -> Data? { known[accountID] }

    func send(_ payload: Payload, to accountID: String) async throws {
        try await send(payload, to: accountID, spread: 0, deliveryKey: nil)
    }

    func send(_ payload: Payload, to accountID: String, spread: TimeInterval, deliveryKey: Data?) async throws {
        sent.append((payload, accountID, deliveryKey))
        guard let target = mesh.phones[accountID], !mesh.off.contains(accountID) else { throw AccountError.unreachable }
        var stamped = payload
        stamped.deliveryKey = key
        let item = Incoming(from: id, payload: stamped)
        if mesh.holding { mesh.held.append((item, accountID)) } else { target.waiting.append(item) }
        target.known[id] = key
    }

    func receive() async throws -> [Incoming] { defer { waiting = [] }; return waiting }
    func takeWaiting() -> [Incoming] { [] }
    func reset() {}
    func safetyNumber(with accountID: String) -> SafetyNumber? { nil }
    func maintainKeys() async {}
    func setPushToken(_ token: Data?, sandbox: Bool) async throws {}
}

private final class MemoryArchive: Archive {
    var data: ArchiveData?
    func load() -> ArchiveData? { data }
    func save(_ data: ArchiveData) { self.data = data }
    func clear() { data = nil }
}

@MainActor
private struct Phone {
    let model: AppModel
    let messenger: MeshMessenger
    let archive: MemoryArchive
    var id: String { messenger.id }
    var name: String { model.profile.displayName }
}

@MainActor
final class GroupFlowTests: XCTestCase {
    private var mesh = Mesh()

    override func setUp() async throws { mesh = Mesh() }

    private func phone(_ name: String) -> Phone {
        let messenger = MeshMessenger(mesh: mesh)
        let archive = MemoryArchive()
        let model = AppModel(backend: UnconnectedBackend(), messenger: messenger, archive: archive,
                             defaults: UserDefaults(suiteName: "group-\(UUID().uuidString)")!)
        model.profile.displayName = name
        model.finishOnboarding()
        return Phone(model: model, messenger: messenger, archive: archive)
    }

    /// Lets everything in flight arrive and be handled, a few rounds over.
    private func settle(_ phones: [Phone], rounds: Int = 6) async {
        for _ in 0..<rounds {
            try? await Task.sleep(for: .milliseconds(20))
            for phone in phones { await phone.model.checkInbox() }
        }
    }

    /// Two people become contacts, the ordinary way: a request, and a yes.
    private func befriend(_ a: Phone, _ b: Phone) async throws {
        try await a.model.sendRequest(to: HandleLookup(name: b.name, tone: .amber, age: .new, accountID: b.id),
                                      handle: "x.bcdf1234", text: "Hi")
        await settle([a, b], rounds: 2)
        let request = try XCTUnwrap(b.model.requests.first { $0.accountID == a.id })
        b.model.accept(request)
        await settle([a, b], rounds: 2)
    }

    private func contact(_ of: Phone, _ other: Phone) throws -> Contact {
        try XCTUnwrap(of.model.chats.compactMap(\.contact).first { $0.accountID == other.id })
    }

    private func groupChat(_ phone: Phone) -> Chat? { phone.model.chats.first { $0.groupID != nil } }
    private func state(_ phone: Phone) -> GroupState? { groupChat(phone).flatMap { phone.model.groups[$0.groupID!]?.state } }

    /// Alice makes a group and Bob and Carol join it. Bob and Carol are not contacts of each other.
    private func trio() async throws -> (alice: Phone, bob: Phone, carol: Phone, group: String) {
        let alice = phone("Alice"), bob = phone("Bob"), carol = phone("Carol")
        try await befriend(alice, bob)
        try await befriend(alice, carol)
        let chatID = alice.model.createGroup(name: "Book club", members: [try contact(alice, bob), try contact(alice, carol)])
        await settle([alice, bob, carol])
        for joiner in [bob, carol] {
            let invite = try XCTUnwrap(joiner.model.requests.first { $0.groupState != nil })
            joiner.model.accept(invite)
            await settle([alice, bob, carol])
        }
        return (alice, bob, carol, try XCTUnwrap(alice.model.chat(chatID)?.groupID))
    }

    // MARK: Making a group

    func testAnInvitationIsOnlyEverARequest() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.createGroup(name: "Hikers", members: [try contact(alice, bob)])
        await settle([alice, bob])
        XCTAssertNil(groupChat(bob), "Nobody is put into a group without saying yes")
        let invite = try XCTUnwrap(bob.model.requests.first { $0.groupState != nil })
        XCTAssertEqual(invite.name, "Hikers")
        XCTAssertEqual(invite.group?.invitedBy, "Alice")
        XCTAssertEqual(invite.group?.memberCount, 1)
        XCTAssertEqual(groupChat(alice)?.memberCount, 1, "Bob isn't a member until he joins")
    }

    func testEveryoneEndsUpWithTheSameGroup() async throws {
        let (alice, bob, carol, _) = try await trio()
        let states = [state(alice), state(bob), state(carol)].compactMap { $0 }
        XCTAssertEqual(states.count, 3)
        XCTAssertEqual(Set(states.map(\.hash)).count, 1, "The same group on all three phones")
        XCTAssertEqual(states[0].members.map(\.name), ["Alice", "Bob", "Carol"])
        XCTAssertEqual(states[0].members.map(\.role), [.admin, .member, .member])
        XCTAssertEqual(states[0].version, 3)
        XCTAssertEqual(groupChat(carol)?.memberCount, 3)
        XCTAssertTrue(groupChat(alice)!.isAdmin)
        XCTAssertFalse(groupChat(bob)!.isAdmin)
        let notes = groupChat(bob)!.messages.compactMap { message -> String? in
            if case .notice(let text) = message.body { return text }
            return nil
        }
        XCTAssertTrue(notes.contains("You joined the group"))
        XCTAssertTrue(notes.contains("Alice added Carol"))
        // Carol, who joined last, was given the group as it stood, not made to ask for it.
        XCTAssertFalse(groupChat(carol)!.messages.isEmpty)
        XCTAssertEqual(carol.model.syncAsked[state(carol)!.id], nil, "She never had to ask to catch up")
    }

    func testAStrangerCannotInviteSomeoneToAGroup() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        let state = GroupState(id: UUID().uuidString.lowercased(), version: 1, title: "Spam",
                               members: [GroupPerson(accountID: alice.id, name: "Alice", role: .admin, deliveryKey: nil)], timer: nil)
        bob.messenger.waiting = [Incoming(from: alice.id, payload: Payload(kind: .groupInvite, group: state.reference, state: state))]
        await bob.model.checkInbox()
        XCTAssertTrue(bob.model.requests.isEmpty, "Bob has never dealt with Alice, so the invitation is dropped")
    }

    func testAnInvitationThatDoesNotListTheSenderIsDropped() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        let state = GroupState(id: UUID().uuidString.lowercased(), version: 1, title: "Odd",
                               members: [GroupPerson(accountID: UUID().uuidString.lowercased(), name: "Nobody", role: .admin, deliveryKey: nil)], timer: nil)
        bob.messenger.waiting = [Incoming(from: alice.id, payload: Payload(kind: .groupInvite, group: state.reference, state: state))]
        await bob.model.checkInbox()
        XCTAssertTrue(bob.model.requests.filter { $0.groupState != nil }.isEmpty)
    }

    // MARK: Messages

    func testAMessageReachesEveryMemberWithTheNameOfWhoWroteIt() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.send("Hello all", to: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        for reader in [bob, carol] {
            let message = try XCTUnwrap(groupChat(reader)?.messages.last { !$0.outgoing })
            XCTAssertEqual(message.sender?.name, "Alice")
            XCTAssertEqual(message.senderID, alice.id)
            if case .text(let text) = message.body { XCTAssertEqual(text, "Hello all") } else { XCTFail("not text") }
            XCTAssertEqual(groupChat(reader)?.preview, "Alice: Hello all")
        }
        // A reply from a member who isn't Alice's contact goes to everyone.
        bob.model.send("Hi Alice", to: groupChat(bob)!.id)
        await settle([alice, bob, carol])
        XCTAssertEqual(groupChat(carol)?.messages.last?.sender?.name, "Bob")
        XCTAssertEqual(groupChat(alice)?.messages.last?.sender?.name, "Bob")
    }

    func testEachCopyIsSpreadAndUsesTheKeyTheGroupGave() async throws {
        let (alice, bob, carol, _) = try await trio()
        bob.messenger.sent = []
        bob.model.send("Hello", to: groupChat(bob)!.id)
        await settle([alice, bob, carol])
        let copies = bob.messenger.sent.filter { $0.payload.kind == .text }
        XCTAssertEqual(Set(copies.map(\.to)), [alice.id, carol.id])
        // Bob and Carol aren't contacts, so Bob uses the key from the group: the server is not told who is writing.
        let toCarol = try XCTUnwrap(copies.first { $0.to == carol.id })
        XCTAssertEqual(toCarol.key, carol.messenger.key)
        XCTAssertEqual(try XCTUnwrap(state(bob)).member(carol.id)?.deliveryKey, carol.messenger.key)
    }

    func testStatusAddsUpAcrossMembers() async throws {
        let (alice, bob, carol, _) = try await trio()
        mesh.off = [carol.id]
        alice.model.send("Anyone there?", to: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        let id = try XCTUnwrap(groupChat(alice)?.messages.last?.id)
        func status() -> MessageStatus? { groupChat(alice)?.messages.first { $0.id == id }?.status }
        // Bob has it and Carol's phone is off: it shows as far as the furthest, and Carol's failure shows only in the info.
        XCTAssertEqual(groupChat(alice)?.messages.first { $0.id == id }?.receipts[bob.id], .delivered)
        XCTAssertEqual(groupChat(alice)?.messages.first { $0.id == id }?.receipts[carol.id], .failed)
        XCTAssertEqual(status(), .delivered, "Someone who never gets it does not hold it back")
        // Carol's phone comes back and Alice's message is sent to her again by hand: she reports in.
        mesh.off = []
        alice.model.recordReceipt(.delivered, from: carol.id, messageID: id, in: groupChat(alice)!.id)
        XCTAssertEqual(status(), .delivered)
        alice.model.recordReceipt(.read, from: bob.id, messageID: id, in: groupChat(alice)!.id)
        XCTAssertEqual(status(), .read, "Read by anyone")
        XCTAssertEqual(groupChat(alice)?.messages.first { $0.id == id }?.receipts[carol.id], .delivered, "Each person's own state is kept")
    }

    func testReadingTellsEachWriter() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.send("From Alice", to: groupChat(alice)!.id)
        carol.model.send("From Carol", to: groupChat(carol)!.id)
        await settle([alice, bob, carol])
        bob.messenger.sent = []
        bob.model.markRead(groupChat(bob)!.id)
        await settle([alice, bob, carol])
        let reads = bob.messenger.sent.filter { $0.payload.kind == .read }
        XCTAssertEqual(Set(reads.map(\.to)), [alice.id, carol.id], "Each writer hears about their own message")
        XCTAssertEqual(groupChat(alice)?.messages.first { $0.outgoing }?.receipts[bob.id], .read)
        XCTAssertEqual(groupChat(carol)?.messages.first { $0.outgoing }?.receipts[bob.id], .read)
    }

    func testReactionsEditsAndDeletesInAGroup() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.send("Original", to: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        let id = try XCTUnwrap(groupChat(alice)?.messages.last?.id)
        // Two members react: each reaction stays.
        bob.model.react("👍", to: id, in: groupChat(bob)!.id)
        carol.model.react("❤️", to: id, in: groupChat(carol)!.id)
        await settle([alice, bob, carol])
        let reactions = try XCTUnwrap(groupChat(alice)?.messages.first { $0.id == id }?.reactions)
        XCTAssertEqual(Set(reactions.map(\.emoji)), ["👍", "❤️"])
        // Bob changes his; Carol's stays.
        bob.model.react("😂", to: id, in: groupChat(bob)!.id)
        await settle([alice, bob, carol])
        XCTAssertEqual(Set(groupChat(alice)!.messages.first { $0.id == id }!.reactions.map(\.emoji)), ["😂", "❤️"])
        // Only the writer can edit.
        try await alice.model.edit(id, to: "Edited", in: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        for reader in [bob, carol] {
            if case .text(let text) = groupChat(reader)!.messages.first(where: { $0.id == id })!.body { XCTAssertEqual(text, "Edited") }
        }
        bob.messenger.waiting = []
        carol.messenger.waiting = [Incoming(from: bob.id, payload: Payload(kind: .edit, text: "Bob rewrites Alice", id: id.uuidString, group: state(carol)!.reference))]
        await carol.model.checkInbox()
        if case .text(let text) = groupChat(carol)!.messages.first(where: { $0.id == id })!.body { XCTAssertEqual(text, "Edited", "Bob can't edit Alice's message") }
        // And only the writer can delete it for everyone.
        carol.messenger.waiting = [Incoming(from: bob.id, payload: Payload(kind: .delete, ids: [id.uuidString], group: state(carol)!.reference))]
        await carol.model.checkInbox()
        if case .deleted = groupChat(carol)!.messages.first(where: { $0.id == id })!.body { XCTFail("Bob deleted Alice's message") }
        try await alice.model.deleteForEveryone(id, in: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        for reader in [bob, carol] {
            guard case .deleted = groupChat(reader)!.messages.first(where: { $0.id == id })!.body else { return XCTFail("not deleted") }
        }
    }

    func testAMessageFromSomeoneNotInTheGroupIsIgnored() async throws {
        let (alice, bob, carol, _) = try await trio()
        let outsider = phone("Mallory")
        bob.messenger.waiting = [Incoming(from: outsider.id, payload: Payload(kind: .text, text: "Let me in", id: UUID().uuidString, group: state(bob)!.reference))]
        await bob.model.checkInbox()
        XCTAssertTrue(groupChat(bob)!.messages.filter { !$0.outgoing }.isEmpty || !groupChat(bob)!.messages.contains { $0.senderID == outsider.id })
        _ = (alice, carol)
    }

    func testABlockedMembersMessagesAreDropped() async throws {
        let (alice, bob, carol, _) = try await trio()
        bob.model.block(accountID: carol.id, name: "Carol", tone: .amber)
        carol.model.send("Hello from Carol", to: groupChat(carol)!.id)
        await settle([alice, bob, carol])
        XCTAssertFalse(groupChat(bob)!.messages.contains { $0.senderID == carol.id })
        XCTAssertTrue(groupChat(alice)!.messages.contains { $0.senderID == carol.id })
    }

    func testBlockingAMemberFromTheGroupRemovesTheirEarlierMessagesAndStopsMore() async throws {
        let (alice, bob, carol, _) = try await trio()
        carol.model.send("Hello from Carol", to: groupChat(carol)!.id)
        alice.model.send("Hello from Alice", to: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        XCTAssertTrue(groupChat(bob)!.messages.contains { $0.senderID == carol.id })
        bob.model.block(member: carol.id, in: groupChat(bob)!.id)
        XCTAssertTrue(bob.model.isBlocked(carol.id))
        XCTAssertFalse(groupChat(bob)!.messages.contains { $0.senderID == carol.id })
        XCTAssertTrue(groupChat(bob)!.messages.contains { $0.senderID == alice.id }, "Others' messages stay")
        // The group stays, and more from the blocked member is dropped.
        carol.model.send("Still here", to: groupChat(carol)!.id)
        await settle([alice, bob, carol])
        XCTAssertFalse(groupChat(bob)!.messages.contains { $0.senderID == carol.id })
        XCTAssertNotNil(groupChat(bob))
    }

    func testADeletedGroupChatComesBackWhenSomeoneWritesAndTheMemberNeverLeft() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.send("Before", to: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        XCTAssertTrue(groupChat(bob)!.messages.contains { $0.senderID == alice.id })

        // Bob deletes the chat from his list. He is still in the group.
        bob.model.deleteChat(groupChat(bob)!.id)
        XCTAssertTrue(groupChat(bob)!.messages.isEmpty, "The history goes")
        XCTAssertFalse(bob.model.sortedChats.contains { $0.groupID != nil }, "And it leaves the list")

        // Someone writes: the chat is back, with that message.
        alice.model.send("After", to: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        let back = groupChat(bob)!
        XCTAssertFalse(back.hidden)
        XCTAssertTrue(bob.model.sortedChats.contains { $0.groupID != nil })
        XCTAssertEqual(back.messages.filter { $0.senderID == alice.id }.count, 1, "Only what came after")
        XCTAssertFalse(back.messages.contains { if case .notice(let text) = $0.body { return text.contains("left") }; return false },
                       "Nothing says he left")
    }

    @MainActor
    func testAGroupMessageShowsAsFarAsTheFurthestMemberAndOneWhoNeverGetsItDoesNotHoldItBack() {
        let me = "me", a = GroupPerson(accountID: "a", name: "A", role: .member, deliveryKey: nil)
        let b = GroupPerson(accountID: "b", name: "B", role: .member, deliveryKey: nil)
        let you = GroupPerson(accountID: "me", name: "Me", role: .admin, deliveryKey: nil)
        var message = Message(body: .text("hi"), outgoing: true, time: "", status: .sent)
        func status() -> MessageStatus { AppModel.groupStatus(of: message, members: [you, a, b], me: me) }
        XCTAssertEqual(status(), .sent)
        message.receipts = ["a": .delivered]
        XCTAssertEqual(status(), .delivered, "B has not answered, and that no longer holds it back")
        message.receipts = ["a": .delivered, "b": .read]
        XCTAssertEqual(status(), .read, "Read by anyone")
        message.receipts = ["a": .failed, "b": .failed]
        XCTAssertEqual(status(), .failed, "Only when it reached no one")
        message.receipts = ["a": .failed]
        XCTAssertNotEqual(status(), .failed, "One failure among people not yet heard from is not a failure")
    }

    func testAPhoneThatLostAGroupAsksForItAndIsOfferedItBack() async throws {
        let (alice, bob, carol, _) = try await trio()
        let groupID = groupChat(carol)!.groupID!
        // Carol's account was recovered without its chats: the group is gone from her phone, though everyone still has her in it.
        carol.model.chats.removeAll { $0.groupID == groupID }
        carol.model.groups[groupID] = nil
        alice.model.send("Hello again", to: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        let offered = carol.model.requests.first { $0.groupState?.id == groupID }
        XCTAssertNotNil(offered, "Offered back, not joined without asking")
        XCTAssertNil(groupChat(carol), "Nothing joined until she says yes")

        carol.model.accept(offered!)
        await settle([alice, bob, carol])
        XCTAssertNotNil(groupChat(carol), "The group is back on her phone")
        alice.model.send("And now", to: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        XCTAssertTrue(groupChat(carol)!.messages.contains { $0.senderID == alice.id }, "Messages reach her again")
    }

    func testAMentionUsesTheNameTheGroupKnowsNotAPrivateNickname() async throws {
        let (alice, bob, carol, _) = try await trio()
        _ = carol
        let direct = try XCTUnwrap(alice.model.chats.first { $0.contact?.accountID == bob.id && $0.groupID == nil },
                                   "Alice has a chat with Bob in this setup")
        alice.model.updateContact(in: direct.id) { $0.nickname = "Bestie" }
        let entry = try XCTUnwrap(alice.model.mentionCandidates(in: groupChat(alice)!).first { $0.id == bob.id })
        XCTAssertEqual(entry.label, "Bestie", "Alice sees her own nickname in the list")
        XCTAssertNotEqual(entry.name, "Bestie", "But what goes into the message is the name the group has for him")
        XCTAssertFalse(entry.name.isEmpty)
    }

    func testReportingAMemberSendsOnlyTheirWords() async throws {
        let (alice, bob, carol, _) = try await trio()
        carol.model.send("Hello from Carol", to: groupChat(carol)!.id)
        alice.model.send("Hello from Alice", to: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        let lines = bob.model.messagesToReport(from: carol.id, in: groupChat(bob)!.id)
        XCTAssertEqual(lines, ["Them: Hello from Carol"])
        try await bob.model.report(member: carol.id, in: groupChat(bob)!.id, reason: .spam, note: "", includeMessages: true)
        // Someone who is not in the group cannot be reported from it.
        do {
            try await bob.model.report(member: UUID().uuidString.lowercased(), in: groupChat(bob)!.id, reason: .spam,
                                       note: "", includeMessages: false)
            XCTFail("an outsider was reported through the group")
        } catch {}
    }

    // MARK: Roles

    func testByDefaultAMemberCanRenameAndSetTheTimerAndEveryoneSeesIt() async throws {
        let (alice, bob, carol, _) = try await trio()
        bob.model.rename(group: groupChat(bob)!.id, to: "Reading circle")
        bob.model.setTimer(.hour, for: groupChat(bob)!.id)
        await settle([alice, bob, carol])
        for phone in [alice, bob, carol] {
            XCTAssertEqual(groupChat(phone)?.title, "Reading circle")
            XCTAssertEqual(groupChat(phone)?.disappearing, .hour)
        }
        alice.model.send("This will go", to: groupChat(alice)!.id)
        XCTAssertEqual(groupChat(alice)?.messages.last?.expiresIn, 3_600)
        let notes = groupChat(alice)!.messages.compactMap { m -> String? in if case .notice(let t) = m.body { return t }; return nil }
        XCTAssertTrue(notes.contains("Bob renamed the group to \u{201C}Reading circle\u{201D}"))
        XCTAssertTrue(notes.contains { $0.contains("Bob set disappearing messages to 1 hour") })
    }

    func testAnAdminCanLockEditingAndAddingToAdmins() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.setPermissions(GroupPermissions(addMembers: .admins, editInfo: .admins), for: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        XCTAssertFalse(bob.model.canEditInfo(of: groupChat(bob)!))
        XCTAssertFalse(bob.model.canAddMembers(to: groupChat(bob)!))
        XCTAssertTrue(alice.model.canEditInfo(of: groupChat(alice)!))
        // Bob tries anyway: it doesn't take, here or anywhere.
        bob.model.rename(group: groupChat(bob)!.id, to: "Bob's group now")
        await settle([alice, bob, carol])
        for phone in [alice, bob, carol] { XCTAssertEqual(groupChat(phone)?.title, "Book club") }
    }

    func testOnlyAnAdminCanRemoveSomeone() async throws {
        let (alice, bob, carol, _) = try await trio()
        bob.model.removeMember(carol.id, from: groupChat(bob)!.id)
        await settle([alice, bob, carol])
        XCTAssertEqual(state(alice)?.members.count, 3, "Bob isn't an admin")
        alice.model.removeMember(carol.id, from: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        XCTAssertEqual(state(alice)?.members.map(\.name), ["Alice", "Bob"])
        XCTAssertEqual(state(bob)?.hash, state(alice)?.hash)
        XCTAssertTrue(groupChat(carol)!.removed, "Carol is told she was removed")
        let notes = groupChat(bob)!.messages.compactMap { m -> String? in if case .notice(let t) = m.body { return t }; return nil }
        XCTAssertTrue(notes.contains("Alice removed Carol"))
    }

    func testARemovedMemberGetsNothingMoreAndCannotWrite() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.removeMember(carol.id, from: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        let before = groupChat(carol)!.messages.count
        bob.model.send("After Carol left", to: groupChat(bob)!.id)
        await settle([alice, bob, carol])
        XCTAssertEqual(groupChat(carol)!.messages.count, before, "Nothing more reaches her")
        carol.messenger.sent = []
        carol.model.send("Can I still talk?", to: groupChat(carol)!.id)
        XCTAssertTrue(carol.messenger.sent.isEmpty)
        XCTAssertFalse(groupChat(carol)!.messages.contains { if case .text("Can I still talk?") = $0.body { return true }; return false })
    }

    func testAMemberCanLeave() async throws {
        let (alice, bob, carol, group) = try await trio()
        bob.model.leave(group: groupChat(bob)!.id)
        await settle([alice, bob, carol])
        XCTAssertNil(groupChat(bob))
        XCTAssertNil(bob.model.groups[group])
        XCTAssertEqual(state(alice)?.members.map(\.name), ["Alice", "Carol"])
        XCTAssertEqual(state(carol)?.hash, state(alice)?.hash)
        let notes = groupChat(carol)!.messages.compactMap { m -> String? in if case .notice(let t) = m.body { return t }; return nil }
        XCTAssertTrue(notes.contains("Bob left the group"))
    }

    func testWhenTheLastAdminLeavesTheLongestMemberTakesOver() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.leave(group: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        XCTAssertEqual(state(bob)?.members.map(\.name), ["Bob", "Carol"])
        XCTAssertEqual(state(bob)?.members.first?.role, .admin)
        XCTAssertTrue(groupChat(bob)!.isAdmin)
        XCTAssertFalse(groupChat(carol)!.isAdmin)
        XCTAssertEqual(state(carol)?.hash, state(bob)?.hash)
    }

    func testAnAdminCanMakeAnotherAdminWhoThenCanRemoveSomeone() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.setRole(.admin, for: bob.id, in: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        XCTAssertTrue(groupChat(bob)!.isAdmin)
        bob.model.removeMember(carol.id, from: groupChat(bob)!.id)
        await settle([alice, bob, carol])
        XCTAssertEqual(state(alice)?.members.map(\.name), ["Alice", "Bob"])
    }

    // MARK: Cheating

    func testAMemberCannotMakeThemselvesAnAdminByPostingAFakeGroup() async throws {
        let (alice, bob, carol, _) = try await trio()
        var forged = try XCTUnwrap(state(carol))
        forged.version += 1
        forged.members[2].role = .admin
        bob.messenger.waiting = [Incoming(from: carol.id, payload: Payload(kind: .groupUpdate, group: forged.reference, state: forged))]
        alice.messenger.waiting = [Incoming(from: carol.id, payload: Payload(kind: .groupUpdate, group: forged.reference, state: forged))]
        await bob.model.checkInbox()
        await alice.model.checkInbox()
        XCTAssertEqual(state(bob)?.member(carol.id)?.role, .member)
        XCTAssertEqual(state(alice)?.member(carol.id)?.role, .member)
    }

    func testANonAdminCannotJumpAheadWithASnapshot() async throws {
        let (alice, bob, carol, _) = try await trio()
        var forged = try XCTUnwrap(state(carol))
        forged.version = 99
        forged.members[2].role = .admin
        bob.messenger.waiting = [Incoming(from: carol.id, payload: Payload(kind: .groupSnapshot, group: forged.reference, state: forged))]
        await bob.model.checkInbox()
        XCTAssertEqual(state(bob)?.version, 3, "Only an admin's snapshot is taken")
        XCTAssertEqual(state(bob)?.member(carol.id)?.role, .member)
        _ = alice
    }

    func testAnOutsiderCannotChangeAGroup() async throws {
        let (alice, bob, carol, _) = try await trio()
        let outsider = phone("Mallory")
        var forged = try XCTUnwrap(state(bob))
        forged.version += 1
        forged.title = "Hijacked"
        bob.messenger.waiting = [Incoming(from: outsider.id, payload: Payload(kind: .groupUpdate, group: forged.reference, state: forged))]
        await bob.model.checkInbox()
        XCTAssertEqual(groupChat(bob)?.title, "Book club")
        _ = (alice, carol)
    }

    // MARK: Keeping in step

    func testAChangeThatArrivesAheadOfTheOneBeforeItWaitsForIt() async throws {
        let (alice, bob, carol, _) = try await trio()
        mesh.holding = true
        alice.model.rename(group: groupChat(alice)!.id, to: "First")
        alice.model.setPermissions(GroupPermissions(addMembers: .members, editInfo: .admins), for: groupChat(alice)!.id)
        await settle([alice])
        // Deliver to Bob in the wrong order: the second change first.
        let toBob = mesh.held.filter { $0.1 == bob.id }.map(\.0)
        XCTAssertEqual(toBob.count, 2)
        mesh.holding = false
        bob.messenger.waiting = [toBob[1]]
        await bob.model.checkInbox()
        XCTAssertEqual(state(bob)?.version, 3, "Held: it builds on one Bob hasn't seen")
        bob.messenger.waiting = [toBob[0]]
        await bob.model.checkInbox()
        XCTAssertEqual(state(bob)?.version, 5)
        XCTAssertEqual(groupChat(bob)?.title, "First")
        XCTAssertEqual(state(bob)?.permissions.editInfo, .admins)
        XCTAssertEqual(state(bob)?.hash, state(alice)?.hash)
        _ = carol
    }

    func testAMemberWhoMissedAChangeCatchesUpFromAnAdmin() async throws {
        let (alice, bob, carol, _) = try await trio()
        mesh.off = [carol.id]
        alice.model.rename(group: groupChat(alice)!.id, to: "Renamed while Carol was away")
        alice.model.setRole(.admin, for: bob.id, in: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        XCTAssertEqual(state(carol)?.version, 3, "Carol missed both")
        mesh.off = []
        // The next thing she hears shows her she is behind, and she asks.
        bob.model.send("Carol, are you there?", to: groupChat(bob)!.id)
        await settle([alice, bob, carol], rounds: 8)
        XCTAssertEqual(state(carol)?.version, 5)
        XCTAssertEqual(groupChat(carol)?.title, "Renamed while Carol was away")
        XCTAssertEqual(state(carol)?.hash, state(alice)?.hash)
    }

    func testTwoAdminsChangingTheGroupAtOnceEndUpAgreeing() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.setRole(.admin, for: bob.id, in: groupChat(alice)!.id)
        await settle([alice, bob, carol])
        mesh.holding = true
        alice.model.rename(group: groupChat(alice)!.id, to: "Alice's name")
        bob.model.rename(group: groupChat(bob)!.id, to: "Bob's name")
        await settle([alice, bob, carol], rounds: 1)
        let held = mesh.held
        mesh.holding = false
        mesh.held = []
        for (item, to) in held { mesh.phones[to]?.waiting.append(item) }
        await settle([alice, bob, carol], rounds: 8)
        let hashes = Set([state(alice), state(bob), state(carol)].compactMap { $0?.hash })
        XCTAssertEqual(hashes.count, 1, "Everyone ended on the same group")
        XCTAssertEqual(state(alice)?.version, 5)
    }

    // MARK: Keeping the group

    // MARK: Typing

    func testMembersSeeWhoIsTypingInAGroup() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.userIsTyping(in: groupChat(alice)!.id)
        await settle([alice, bob, carol], rounds: 2)
        for reader in [bob, carol] {
            XCTAssertTrue(groupChat(reader)!.typing)
            XCTAssertEqual(groupChat(reader)!.typingNames, ["Alice"])
        }
        XCTAssertFalse(groupChat(alice)!.typing, "Not for yourself")
        bob.model.userIsTyping(in: groupChat(bob)!.id)
        await settle([alice, bob, carol], rounds: 2)
        XCTAssertEqual(Set(groupChat(carol)!.typingNames), ["Alice", "Bob"])
        XCTAssertEqual(AppModel.typingLine(["Alice", "Bob"]), "Alice and Bob are typing\u{2026}")
        alice.model.userStoppedTyping(in: groupChat(alice)!.id)
        await settle([alice, bob, carol], rounds: 2)
        XCTAssertEqual(groupChat(carol)!.typingNames, ["Bob"])
        bob.model.userStoppedTyping(in: groupChat(bob)!.id)
        await settle([alice, bob, carol], rounds: 2)
        XCTAssertFalse(groupChat(carol)!.typing)
    }

    func testSendingAMessageEndsTheTypingNotice() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.userIsTyping(in: groupChat(alice)!.id)
        await settle([alice, bob, carol], rounds: 2)
        XCTAssertTrue(groupChat(bob)!.typing)
        alice.model.send("Done typing", to: groupChat(alice)!.id)
        await settle([alice, bob, carol], rounds: 3)
        XCTAssertFalse(groupChat(bob)!.typing)
        XCTAssertEqual(groupChat(bob)!.typingNames, [])
    }

    func testATypingNoticeRunsOutByItself() async throws {
        let (alice, bob, carol, group) = try await trio()
        alice.model.userIsTyping(in: groupChat(alice)!.id)
        await settle([alice, bob, carol], rounds: 2)
        XCTAssertTrue(groupChat(bob)!.typing)
        bob.model.pruneTyping(group: group, at: Date().addingTimeInterval(5))
        XCTAssertTrue(groupChat(bob)!.typing, "Still within its few seconds")
        bob.model.pruneTyping(group: group, at: Date().addingTimeInterval(20))
        XCTAssertFalse(groupChat(bob)!.typing)
    }

    func testOldOrOutsideTypingNoticesAreIgnoredAndTheSettingIsHonoured() async throws {
        let (alice, bob, carol, _) = try await trio()
        let ref = state(bob)!.reference
        let outsider = phone("Mallory")
        bob.messenger.waiting = [
            Incoming(from: outsider.id, payload: Payload(kind: .typing, at: Date().timeIntervalSince1970, group: ref)),
            Incoming(from: alice.id, payload: Payload(kind: .typing, at: Date().timeIntervalSince1970 - 600, group: ref)),
            Incoming(from: alice.id, payload: Payload(kind: .typing, at: .infinity, group: ref)),
        ]
        await bob.model.checkInbox()
        XCTAssertFalse(groupChat(bob)!.typing, "Not a member, too old, and not a real time")
        // Turned off: nothing is sent, and nothing is shown.
        alice.model.typingIndicators = false
        alice.messenger.sent = []
        alice.model.userIsTyping(in: groupChat(alice)!.id)
        XCTAssertTrue(alice.messenger.sent.isEmpty)
        alice.model.typingIndicators = true
        bob.model.typingIndicators = false
        carol.model.userIsTyping(in: groupChat(carol)!.id)
        await settle([alice, bob, carol], rounds: 2)
        XCTAssertFalse(groupChat(bob)!.typing)
        XCTAssertTrue(groupChat(alice)!.typing, "Alice, with hers on, still sees Carol")
    }

    func testABlockedMemberIsNotShownTyping() async throws {
        let (alice, bob, carol, _) = try await trio()
        bob.model.block(accountID: carol.id, name: "Carol", tone: .amber)
        carol.model.userIsTyping(in: groupChat(carol)!.id)
        await settle([alice, bob, carol], rounds: 2)
        XCTAssertFalse(groupChat(bob)!.typing)
        XCTAssertTrue(groupChat(alice)!.typing)
    }

    func testBigGroupsDoNotSendTypingNotices() async throws {
        let (alice, bob, carol, group) = try await trio()
        for n in 0..<20 {
            alice.model.change(group) { $0.adding(GroupPerson(accountID: UUID().uuidString.lowercased(), name: "Guest \(n)", role: .member, deliveryKey: nil)) }
        }
        XCTAssertEqual(state(alice)?.members.count, 23)
        alice.messenger.sent = []
        alice.model.userIsTyping(in: groupChat(alice)!.id)
        XCTAssertTrue(alice.messenger.sent.isEmpty, "Past \(AppModel.typingGroupLimit) people, no typing notices")
        _ = (bob, carol)
    }

    func testTheCirclesAreForPeopleTypingAndKeepTheirColours() async throws {
        let (alice, bob, carol, _) = try await trio()
        alice.model.userIsTyping(in: groupChat(alice)!.id)
        bob.model.userIsTyping(in: groupChat(bob)!.id)
        await settle([alice, bob, carol], rounds: 2)
        let typers = groupChat(carol)!.typers
        XCTAssertEqual(Set(typers.map(\.name)), ["Alice", "Bob"])
        XCTAssertEqual(typers.first { $0.name == "Alice" }?.tone, Handle.tone(for: alice.id), "The same colour as her messages")
        // One bubble, however many people: the model holds the people, the screen draws one bubble and their circles.
        XCTAssertTrue(groupChat(carol)!.typing)
    }

    func testTheTypingLineReadsWell() {
        XCTAssertEqual(AppModel.typingLine([]), "")
        XCTAssertEqual(AppModel.typingLine(["Al"]), "Al is typing\u{2026}")
        XCTAssertEqual(AppModel.typingLine(["Al", "Bo", "Cy"]), "Al, Bo and Cy are typing\u{2026}")
        XCTAssertEqual(AppModel.typingLine(["Al", "Bo", "Cy", "Di", "Ed"]), "Al, Bo and 3 others are typing\u{2026}")
    }

    func testChangingYourNameTellsGroupMembersWhoAreNotYourContacts() async throws {
        let (alice, bob, carol, _) = try await trio()
        XCTAssertNil(bob.model.chats.compactMap(\.contact).first { $0.accountID == carol.id }, "Bob and Carol aren't contacts")
        carol.model.profile.displayName = "Caroline"
        await settle([alice, bob, carol])
        XCTAssertEqual(state(bob)?.member(carol.id)?.name, "Caroline")
        XCTAssertEqual(state(alice)?.member(carol.id)?.name, "Caroline")
        XCTAssertEqual(state(bob)?.hash, state(carol)?.hash)
        // Messages already in the chat show her new name too.
        carol.model.send("A message", to: groupChat(carol)!.id)
        await settle([alice, bob, carol])
        XCTAssertEqual(groupChat(bob)?.messages.last { !$0.outgoing }?.sender?.name, "Caroline")
    }

    func testGroupsAndTheirChatsSurviveARestart() async throws {
        let (alice, bob, carol, group) = try await trio()
        alice.model.send("Remember me", to: groupChat(alice)!.id)
        bob.model.send("And me", to: groupChat(bob)!.id)
        await settle([alice, bob, carol])
        alice.model.invite([], to: groupChat(alice)!.id)
        let before = try XCTUnwrap(state(alice))
        XCTAssertEqual(alice.archive.data?.groupChats?.count, 1, "It was saved")
        XCTAssertEqual(alice.archive.data?.groupChats?.first?.record.state, before)

        let reopened = AppModel(backend: UnconnectedBackend(), messenger: alice.messenger, archive: alice.archive,
                                defaults: UserDefaults(suiteName: "reopen-\(UUID().uuidString)")!)
        reopened.finishOnboarding()
        reopened.load()
        XCTAssertEqual(reopened.groups[group]?.state, before)
        let chat = try XCTUnwrap(reopened.chats.first { $0.groupID == group })
        XCTAssertEqual(chat.title, "Book club")
        XCTAssertEqual(chat.memberCount, 3)
        XCTAssertTrue(chat.isAdmin)
        XCTAssertTrue(chat.messages.contains { $0.senderID == bob.id && $0.sender?.name == "Bob" })
        XCTAssertTrue(chat.messages.contains { $0.outgoing && $0.receipts[bob.id] != nil }, "Who got our message is kept too")
    }

    func testTheExtensionIsToldAboutGroupsAndTheirMembers() async throws {
        let (alice, bob, carol, group) = try await trio()
        let directory = bob.model.notificationDirectory
        XCTAssertEqual(directory.groups?[group]?.title, "Book club")
        XCTAssertEqual(directory.groups?[group]?.names[carol.id], "Carol", "A member who isn't a contact has a name for alerts")
        XCTAssertEqual(directory.groups?[group]?.muted, false)
        XCTAssertTrue(directory.known.contains(carol.id), "So a delivered notice can go to her")
        XCTAssertFalse(directory.known.contains(bob.id), "Not ourselves")
        bob.model.update(groupChat(bob)!.id) { $0.muted = true }
        XCTAssertEqual(bob.model.notificationDirectory.groups?[group]?.muted, true)
        bob.model.notificationPreview = .none
        XCTAssertTrue(bob.model.notificationDirectory.groups?[group]?.names.isEmpty == true, "No names kept when alerts show nothing")
        _ = alice
    }

    func testTheOneInviteIsTrackedUntilTheyJoin() async throws {
        let alice = phone("Alice"), bob = phone("Bob"), carol = phone("Carol")
        try await befriend(alice, bob)
        try await befriend(alice, carol)
        let chatID = alice.model.createGroup(name: "Trio", members: [try contact(alice, bob)])
        await settle([alice, bob, carol])
        XCTAssertEqual(alice.model.invitesSent[state(alice)!.id], [bob.id])
        XCTAssertEqual(alice.model.peopleToAdd(to: alice.model.chat(chatID)!).map(\.accountID), [carol.id], "Bob is already invited")
        // Carol, who was never invited, can't join by saying yes.
        carol.messenger.waiting = [Incoming(from: carol.id, payload: Payload(kind: .groupAccept, group: state(alice)!.reference))]
        alice.messenger.waiting = [Incoming(from: carol.id, payload: Payload(kind: .groupAccept, group: state(alice)!.reference))]
        await alice.model.checkInbox()
        XCTAssertEqual(state(alice)?.members.count, 1)
    }
}


// MARK: - Photos and files

/// In-memory storage shared by the phones in a test, and what each phone has on it.
@MainActor
private final class FakeStorage {
    var files: [String: (token: Data, bytes: Data)] = [:]
    var failUploads = false
}

@MainActor
private final class FakeAttachments: AttachmentService {
    let storage: FakeStorage
    var cached: Set<String> = []
    var fetches = 0
    init(storage: FakeStorage) { self.storage = storage }

    func upload(_ url: URL, as description: AttachmentDescription) async throws -> UploadedFile {
        if storage.failUploads { throw AccountError.unreachable }
        let bytes = try Data(contentsOf: url)
        let id = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        let token = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        storage.files[id] = (token, bytes)
        cached.insert(id)
        let pointer = AttachmentPointer(id: id, key: Data(repeating: 1, count: 64), digest: Data(repeating: 2, count: 32), size: bytes.count,
                                        storedSize: AttachmentCipher.storedSize(forFileOf: bytes.count), kind: description.kind,
                                        contentType: description.contentType, fileName: description.fileName, width: description.width,
                                        height: description.height, duration: description.duration, preview: description.preview)
        return UploadedFile(pointer: pointer, deleteToken: token)
    }

    func fetch(_ pointer: AttachmentPointer) async throws -> URL {
        fetches += 1
        guard storage.files[pointer.id] != nil else { throw AttachmentError.expired }
        cached.insert(pointer.id)
        return URL(fileURLWithPath: "/dev/null")
    }

    func delete(id: String, token: Data) async throws {
        guard let file = storage.files[id] else { return }
        guard file.token == token else { throw AccountError.server(403) }
        storage.files[id] = nil
    }

    func isCached(_ pointer: AttachmentPointer) -> Bool { cached.contains(pointer.id) }
    func open(_ pointer: AttachmentPointer) async throws -> URL { URL(fileURLWithPath: "/dev/null") }
    func forget(_ pointer: AttachmentPointer) { cached.remove(pointer.id) }
}

@MainActor
final class AttachmentFlowTests: XCTestCase {
    private var mesh = Mesh()
    private var storage = FakeStorage()
    private var clock = Date()
    private var folder = FileManager.default.temporaryDirectory

    override func setUp() async throws {
        CallManager.instantNotices = true
        mesh = Mesh()
        storage = FakeStorage()
        clock = Date()
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private struct Device {
        let model: AppModel
        let messenger: MeshMessenger
        let files: FakeAttachments
        let archive: MemoryArchive
        var id: String { messenger.id }
    }

    private func phone(_ name: String) -> Device {
        let messenger = MeshMessenger(mesh: mesh)
        let archive = MemoryArchive()
        let files = FakeAttachments(storage: storage)
        let model = AppModel(backend: UnconnectedBackend(), messenger: messenger, archive: archive,
                             defaults: UserDefaults(suiteName: "files-\(UUID().uuidString)")!, now: { self.clock })
        model.profile.displayName = name
        model.attachmentService = files
        model.finishOnboarding()
        return Device(model: model, messenger: messenger, files: files, archive: archive)
    }

    private func settle(_ phones: [Device], rounds: Int = 6) async {
        for _ in 0..<rounds {
            try? await Task.sleep(for: .milliseconds(25))
            for phone in phones { await phone.model.checkInbox() }
        }
    }

    private func befriend(_ a: Device, _ b: Device) async throws {
        try await a.model.sendRequest(to: HandleLookup(name: b.model.profile.displayName, tone: .amber, age: .new, accountID: b.id),
                                      handle: "x.bcdf1234", text: "Hi")
        await settle([a, b], rounds: 2)
        b.model.accept(try XCTUnwrap(b.model.requests.first { $0.accountID == a.id }))
        await settle([a, b], rounds: 2)
    }

    private func picture(_ bytes: Int = 2_000) throws -> PickedFile {
        let url = folder.appending(path: UUID().uuidString)
        try Data((0..<bytes).map { _ in UInt8.random(in: 0...255) }).write(to: url)
        return PickedFile(url: url, description: AttachmentDescription(kind: .image, contentType: "image/jpeg", fileName: nil,
                                                                       width: 640, height: 480, duration: nil, preview: Data(repeating: 9, count: 200)))
    }

    private func chatWith(_ phone: Device) -> Chat { phone.model.chats.first { $0.groupID == nil }! }
    /// The latest message that is a file message (the "Hi" that started the chat doesn't count).
    private func lastMessage(_ phone: Device, outgoing: Bool) -> Message? { chatWith(phone).messages.last { $0.outgoing == outgoing && !$0.attachments.isEmpty } }

    // MARK: One to one

    func testAPhotoGoesToTheOtherPhoneAndIsFetchedAtOnce() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.sendFiles([try picture()], caption: "Look at this", to: chatWith(alice).id)
        await settle([alice, bob])
        let sent = try XCTUnwrap(lastMessage(alice, outgoing: true))
        XCTAssertEqual(sent.attachments.map(\.state), [.ready])
        XCTAssertEqual(sent.status, .delivered)
        XCTAssertEqual(storage.files.count, 1)
        let got = try XCTUnwrap(lastMessage(bob, outgoing: false))
        XCTAssertEqual(got.body, .text("Look at this"))
        XCTAssertEqual(got.attachments.first?.pointer, sent.attachments.first?.pointer)
        XCTAssertEqual(got.attachments.first?.state, .ready, "Fetched without being asked")
        XCTAssertNil(got.attachments.first?.deleteToken, "Only the sender can take a file back")
        XCTAssertNotNil(sent.attachments.first?.deleteToken)
    }

    func testAPhotoWithNoCaptionShowsAsAPhoto() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.sendFiles([try picture()], caption: "", to: chatWith(alice).id)
        await settle([alice, bob])
        XCTAssertEqual(chatWith(bob).preview, "Photo")
        XCTAssertEqual(chatWith(alice).preview, "Photo")
        XCTAssertEqual(lastMessage(bob, outgoing: false)?.body, .text(""))
        XCTAssertEqual(chatWith(bob).unread, 1)
    }

    func testFifteenPhotosGoAsTwoMessagesWithTheCaptionOnTheFirst() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.sendFiles(try (0..<15).map { _ in try picture(500) }, caption: "Trip", to: chatWith(alice).id)
        await settle([alice, bob], rounds: 8)
        let messages = chatWith(bob).messages.filter { !$0.attachments.isEmpty }
        XCTAssertEqual(messages.map(\.attachments.count), [10, 5])
        XCTAssertEqual(messages.map(\.body), [.text("Trip"), .text("")])
        XCTAssertEqual(storage.files.count, 15)
        XCTAssertEqual(chatWith(bob).preview, "5 photos")
    }

    func testABigFileWaitsUntilTheyAskForIt() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        var big = try picture(100)
        big.description.kind = .file
        big.description.fileName = "video.mov"
        // Make the file look large to the receiver, as a real 20 MB one would.
        let name = chatWith(alice).id
        alice.model.sendFiles([big], caption: "", to: name)
        await settle([alice, bob], rounds: 3)
        var received = try XCTUnwrap(lastMessage(bob, outgoing: false))
        XCTAssertEqual(received.attachments.first?.state, .ready, "A small file comes at once")
        // Now one that is over the limit for fetching on its own.
        var pointer = try XCTUnwrap(received.attachments.first?.pointer)
        pointer.size = 20_000_000
        pointer.storedSize = AttachmentCipher.storedSize(forFileOf: 20_000_000)
        pointer.id = String(repeating: "ab", count: 16)
        storage.files[pointer.id] = (Data(), Data())
        bob.messenger.waiting = [Incoming(from: alice.id, payload: { var p = Payload(kind: .text, text: "", id: UUID().uuidString); p.attachments = [pointer]; return p }())]
        await bob.model.checkInbox()
        received = try XCTUnwrap(lastMessage(bob, outgoing: false))
        XCTAssertEqual(received.attachments.first?.state, .waiting, "Over \(AppModel.autoDownloadLimit) bytes: wait to be asked")
        bob.model.retryDownload(of: received.id, in: chatWith(bob).id)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(lastMessage(bob, outgoing: false)?.attachments.first?.state, .ready)
    }

    func testABigPictureWaitsToBeAskedFor() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.sendFiles([try picture(100)], caption: "", to: chatWith(alice).id)
        await settle([alice, bob], rounds: 3)
        var received = try XCTUnwrap(lastMessage(bob, outgoing: false))
        var pointer = try XCTUnwrap(received.attachments.first?.pointer)
        XCTAssertEqual(pointer.kind, .image)
        // Over 10 MB, a picture waits to be asked for like a video does: a modified app cannot make a phone fetch a gigabyte.
        pointer.size = 20_000_000
        pointer.storedSize = AttachmentCipher.storedSize(forFileOf: 20_000_000)
        pointer.id = String(repeating: "cd", count: 16)
        storage.files[pointer.id] = (Data(), Data())
        bob.messenger.waiting = [Incoming(from: alice.id, payload: { var p = Payload(kind: .text, text: "", id: UUID().uuidString); p.attachments = [pointer]; return p }())]
        await bob.model.checkInbox()
        try await Task.sleep(for: .milliseconds(150))
        received = try XCTUnwrap(lastMessage(bob, outgoing: false))
        XCTAssertEqual(received.attachments.first?.state, .waiting)
        // Asked for, it comes.
        bob.model.downloadFiles(of: received.id, in: chatWith(bob).id, force: true)
        try await Task.sleep(for: .milliseconds(300))
        received = try XCTUnwrap(lastMessage(bob, outgoing: false))
        XCTAssertEqual(received.attachments.first?.state, .ready)
    }

    func testAFailedUploadSendsNothingAndTakesBackWhatWentUp() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        storage.failUploads = true
        alice.messenger.sent = []
        alice.model.sendFiles([try picture()], caption: "Won't go", to: chatWith(alice).id)
        await settle([alice, bob], rounds: 3)
        XCTAssertNil(lastMessage(alice, outgoing: true), "The message is not left behind")
        XCTAssertNotNil(alice.model.attachmentProblem)
        XCTAssertTrue(alice.messenger.sent.filter { $0.payload.kind == .text }.isEmpty)
        XCTAssertNil(lastMessage(bob, outgoing: false))
    }

    func testAFileThatHasRunOutShowsAsGoneNotBroken() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        bob.messenger.waiting = [Incoming(from: alice.id, payload: { var p = Payload(kind: .text, text: "", id: UUID().uuidString)
            p.attachments = [AttachmentPointer(id: String(repeating: "cd", count: 16), key: Data(repeating: 1, count: 64), digest: Data(repeating: 2, count: 32),
                                               size: 100, storedSize: AttachmentCipher.storedSize(forFileOf: 100), kind: .image, contentType: "image/jpeg")]
            return p }())]
        await bob.model.checkInbox()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(lastMessage(bob, outgoing: false)?.attachments.first?.state, .expired)
    }

    func testAttachmentsInARequestAreIgnoredUntilTheChatIsAccepted() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        var request = Payload(kind: .request, name: "Alice", text: "Hi, look")
        request.attachments = [AttachmentPointer(id: String(repeating: "ef", count: 16), key: Data(repeating: 1, count: 64), digest: Data(repeating: 2, count: 32),
                                                 size: 100, storedSize: AttachmentCipher.storedSize(forFileOf: 100), kind: .image, contentType: "image/jpeg")]
        bob.messenger.waiting = [Incoming(from: alice.id, payload: request)]
        await bob.model.checkInbox()
        XCTAssertEqual(bob.model.requests.first?.firstMessage, "Hi, look")
        XCTAssertEqual(bob.files.fetches, 0, "Nothing was fetched for a stranger")
    }

    func testBadPointersAreDroppedBeforeAnythingIsFetched() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        func good() -> AttachmentPointer { AttachmentPointer(id: String(repeating: "12", count: 16), key: Data(repeating: 1, count: 64), digest: Data(repeating: 2, count: 32),
                                                             size: 100, storedSize: AttachmentCipher.storedSize(forFileOf: 100), kind: .file, contentType: "application/pdf", fileName: "a.pdf") }
        var badKey = good(); badKey.key = Data(repeating: 1, count: 10)
        var badSize = good(); badSize.storedSize = 5
        var badID = good(); badID.id = "../../etc/passwd"
        var badType = good(); badType.contentType = "text/html; <script>"
        var badName = good(); badName.id = String(repeating: "34", count: 16); badName.fileName = "../../\u{202E}evil.pdf"
        let before = bob.files.fetches
        var payload = Payload(kind: .text, text: "", id: UUID().uuidString)
        payload.attachments = [badKey, badSize, badID, badType]
        bob.messenger.waiting = [Incoming(from: alice.id, payload: payload)]
        await bob.model.checkInbox()
        XCTAssertNil(lastMessage(bob, outgoing: false), "Nothing left to show: the message is dropped")
        payload = Payload(kind: .text, text: "", id: UUID().uuidString)
        payload.attachments = [badName]
        bob.messenger.waiting = [Incoming(from: alice.id, payload: payload)]
        await bob.model.checkInbox()
        XCTAssertEqual(lastMessage(bob, outgoing: false)?.attachments.first?.pointer.fileName, ".._.._evil.pdf", "No folders, no direction tricks")
        XCTAssertGreaterThanOrEqual(bob.files.fetches, before)
    }

    // MARK: Cleaning up

    func testDeletingForEveryoneTakesTheFileOutOfStorageAndOffBothPhones() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.sendFiles([try picture()], caption: "Oops", to: chatWith(alice).id)
        await settle([alice, bob])
        let sent = try XCTUnwrap(lastMessage(alice, outgoing: true))
        XCTAssertEqual(storage.files.count, 1)
        try await alice.model.deleteForEveryone(sent.id, in: chatWith(alice).id)
        await settle([alice, bob])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(storage.files.isEmpty, "Out of storage at once")
        XCTAssertTrue(alice.files.cached.isEmpty)
        XCTAssertTrue(bob.files.cached.isEmpty, "And off the other phone")
        XCTAssertEqual(chatWith(bob).messages.first { $0.id == sent.id }?.attachments, [])
    }

    func testAMessageThatDisappearsTakesItsFileOffThePhone() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.setTimer(.seconds30, for: chatWith(alice).id)
        await settle([alice, bob])
        bob.model.openChatID = chatWith(bob).id
        alice.model.sendFiles([try picture()], caption: "", to: chatWith(alice).id)
        await settle([alice, bob])
        XCTAssertEqual(bob.files.cached.count, 1)
        clock.addTimeInterval(120)
        bob.model.removeExpired()
        XCTAssertTrue(bob.files.cached.isEmpty)
        XCTAssertTrue(chatWith(bob).messages.allSatisfy { $0.attachments.isEmpty })
    }

    // MARK: Option Z: the sender's phone takes the file back once the message has vanished for everyone

    func testAFileInADisappearingChatComesOutOfStorageAfterTheyHaveReadItAndItVanished() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.setTimer(.hour, for: chatWith(alice).id)
        await settle([alice, bob])
        alice.model.sendFiles([try picture()], caption: "", to: chatWith(alice).id)
        await settle([alice, bob])
        XCTAssertEqual(storage.files.count, 1)
        XCTAssertTrue(alice.model.fileDeletes.isEmpty, "Not read yet: nothing is scheduled, it just waits (45 days at most)")

        bob.model.markRead(chatWith(bob).id)
        await settle([alice, bob])
        XCTAssertEqual(alice.model.fileDeletes.count, 1, "Read: the countdown for the file starts")
        let due = try XCTUnwrap(alice.model.fileDeletes.first?.at)
        XCTAssertEqual(due.timeIntervalSince(clock), 3_600 + 3_600, accuracy: 5, "The message's hour, and an hour's grace")
        alice.model.runFileDeletes(force: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(storage.files.count, 1, "Too early")

        clock.addTimeInterval(2 * 3_600 + 60)
        alice.model.runFileDeletes(force: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(storage.files.isEmpty, "Gone from storage")
        XCTAssertTrue(alice.model.fileDeletes.isEmpty)
    }

    func testNothingIsScheduledWhenTheChatDoesNotDisappear() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.sendFiles([try picture()], caption: "", to: chatWith(alice).id)
        await settle([alice, bob])
        bob.model.markRead(chatWith(bob).id)
        await settle([alice, bob])
        XCTAssertTrue(alice.model.fileDeletes.isEmpty)
        XCTAssertEqual(storage.files.count, 1, "It is kept the normal time")
    }

    func testADeleteThatFailsIsTriedAgain() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.setTimer(.hour, for: chatWith(alice).id)
        await settle([alice, bob])
        alice.model.sendFiles([try picture()], caption: "", to: chatWith(alice).id)
        await settle([alice, bob])
        bob.model.markRead(chatWith(bob).id)
        await settle([alice, bob])
        clock.addTimeInterval(3 * 3_600)
        let token = try XCTUnwrap(alice.model.fileDeletes.first?.token)
        // The wrong secret is refused by storage: the entry stays so it can be tried again.
        alice.model.fileDeletes[0].token = Data(repeating: 0, count: 32)
        alice.model.runFileDeletes(force: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(alice.model.fileDeletes.count, 1)
        alice.model.fileDeletes[0].token = token
        alice.model.runFileDeletes(force: true)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(alice.model.fileDeletes.isEmpty)
    }

    func testPendingDeletesAndFilesSurviveARestart() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.setTimer(.hour, for: chatWith(alice).id)
        await settle([alice, bob])
        alice.model.sendFiles([try picture()], caption: "Kept", to: chatWith(alice).id)
        await settle([alice, bob])
        bob.model.markRead(chatWith(bob).id)
        await settle([alice, bob])
        let reopened = AppModel(backend: UnconnectedBackend(), messenger: alice.messenger, archive: alice.archive,
                                defaults: UserDefaults(suiteName: "reopen-\(UUID().uuidString)")!, now: { self.clock })
        reopened.attachmentService = alice.files
        reopened.finishOnboarding()
        reopened.load()
        XCTAssertEqual(reopened.fileDeletes, alice.model.fileDeletes)
        let message = try XCTUnwrap(reopened.chats.first { $0.groupID == nil }?.messages.first { !$0.attachments.isEmpty })
        XCTAssertEqual(message.attachments.first?.pointer, alice.model.chats[0].messages.first { !$0.attachments.isEmpty }?.attachments.first?.pointer)
        XCTAssertNotNil(message.attachments.first?.deleteToken)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(reopened.chats.first { $0.groupID == nil }?.messages.first { !$0.attachments.isEmpty }?.attachments.first?.state, .ready,
                       "Found on the phone again, no new download")
    }

    func testDeletingTheAccountTakesEveryFileItSentOutOfStorage() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.sendFiles([try picture(), try picture()], caption: "one", to: chatWith(alice).id)
        await settle([alice, bob])
        alice.model.setTimer(.hour, for: chatWith(alice).id)
        alice.model.sendFiles([try picture()], caption: "two", to: chatWith(alice).id)
        await settle([alice, bob])
        XCTAssertEqual(storage.files.count, 3)
        try await alice.model.resetAccount()
        XCTAssertTrue(storage.files.isEmpty, "Every file is gone with the account")
        XCTAssertTrue(alice.model.fileDeletes.isEmpty)
        // Files other people sent are not ours to remove.
        bob.model.sendFiles([try picture()], caption: "from bob", to: chatWith(bob).id)
        await settle([alice, bob])
        XCTAssertEqual(storage.files.count, 1)
    }

    func testDeletingTheAccountDoesNotHangWhenStorageCannotBeReached() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.sendFiles([try picture()], caption: "x", to: chatWith(alice).id)
        await settle([alice, bob])
        storage.files = [:]
        let started = Date()
        try await alice.model.resetAccount()
        XCTAssertLessThan(Date().timeIntervalSince(started), 12)
    }

    // MARK: Groups

    func testAFileInAGroupIsUploadedOnceAndSentToEveryone() async throws {
        let alice = phone("Alice"), bob = phone("Bob"), carol = phone("Carol")
        try await befriend(alice, bob)
        try await befriend(alice, carol)
        let chatID = alice.model.createGroup(name: "Club", members: [try XCTUnwrap(chatWith(alice).contact), try XCTUnwrap(alice.model.chats.compactMap(\.contact).last)])
        await settle([alice, bob, carol])
        for joiner in [bob, carol] { joiner.model.accept(try XCTUnwrap(joiner.model.requests.first { $0.groupState != nil })); await settle([alice, bob, carol]) }
        alice.model.sendFiles([try picture()], caption: "For all", to: chatID)
        await settle([alice, bob, carol], rounds: 8)
        XCTAssertEqual(storage.files.count, 1, "One upload for the whole group")
        for reader in [bob, carol] {
            let message = try XCTUnwrap(reader.model.chats.first { $0.groupID != nil }?.messages.last { !$0.outgoing && !$0.attachments.isEmpty })
            XCTAssertEqual(message.attachments.first?.state, .ready)
            XCTAssertEqual(message.sender?.name, "Alice")
        }
        XCTAssertEqual(bob.model.chats.first { $0.groupID != nil }?.preview, "Alice: For all")
        bob.model.markRead(bob.model.chats.first { $0.groupID != nil }!.id)
        await settle([alice, bob, carol])
        XCTAssertTrue(alice.model.fileDeletes.isEmpty, "Groups never use the early deletion: it would show the server how many people are in them")
    }

    // MARK: Calls

    private func callTelling(_ phones: [Device]) async { await settle(phones, rounds: 8) }

    private func callable(_ names: String...) async throws -> [Device] {
        let phones = names.map { phone($0) }
        for phone in phones { phone.model.allowDirectCalls = true }
        for pair in zip(phones, phones.dropFirst()) { try await befriend(pair.0, pair.1) }
        return phones
    }

    private func platform(_ phone: Device) -> NoCallPlatform {
        let platform = NoCallPlatform()
        phone.model.callManager.platform = platform
        return platform
    }

    func testACallRingsIsAnsweredAndConnectsWithTheSameKeyOnBothSides() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        let ringing = platform(bob), calling = platform(alice)
        try await alice.model.callManager.start(to: bob.id, video: false)
        XCTAssertEqual(alice.model.call?.phase, .calling)
        await callTelling([alice, bob])
        XCTAssertEqual(bob.model.call?.phase, .incoming)
        XCTAssertEqual(bob.model.call?.name, "Alice")
        XCTAssertEqual(ringing.incoming.count, 1, "The system's call screen is told")
        XCTAssertEqual(calling.outgoing.count, 1)

        bob.model.answerCall()
        await callTelling([alice, bob])
        try await Task.sleep(for: .milliseconds(300))
        await callTelling([alice, bob])
        XCTAssertEqual(alice.model.call?.phase, .connected)
        XCTAssertEqual(bob.model.call?.phase, .connected)
        XCTAssertNotNil(alice.model.call?.connectedAt)
        let a = try XCTUnwrap(alice.model.callManager.currentMedia as? LoopbackCallMedia)
        let b = try XCTUnwrap(bob.model.callManager.currentMedia as? LoopbackCallMedia)
        XCTAssertEqual(a.key?.count, 32)
        XCTAssertEqual(a.key, b.key, "Both phones encrypt the media with the same key, which travelled inside the offer")
        XCTAssertFalse(a.relayOnly, "No relay is set up, and direct calls were allowed")
        XCTAssertEqual(calling.connected.count, 1)
        XCTAssertEqual(ringing.connected.count, 1)
        XCTAssertFalse(a.receivedCandidates.isEmpty)

        alice.model.endCall()
        await callTelling([alice, bob])
        XCTAssertNil(alice.model.call)
        XCTAssertNil(bob.model.call)
        XCTAssertTrue(a.closed && b.closed)
        XCTAssertEqual(ringing.ended.count, 1)
        XCTAssertEqual(alice.model.calls.first?.direction, .outgoing)
        XCTAssertEqual(bob.model.calls.first?.direction, .incoming)
        XCTAssertEqual(alice.model.calls.first?.accountID, bob.id, "So it can be called back")
    }

    func testAcceptAndEndGoThroughTheSystemSoTheAudioIsSwitchedOn() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        let system = platform(bob)
        system.confirmsAtOnce = false
        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob])
        let id = try XCTUnwrap(bob.model.call?.id)

        // Tapping Accept on our screen asks the system. Nothing starts until the system says so, because the system is what
        // switches the audio on: answering without it connected the call in silence.
        bob.model.answerCall()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(system.requestedAnswers, [id])
        XCTAssertEqual(bob.model.call?.phase, .incoming, "Not answered yet")
        XCTAssertNil(bob.model.callManager.currentMedia)
        system.onAnswer?(id)
        await callTelling([alice, bob]); try await Task.sleep(for: .milliseconds(300)); await callTelling([alice, bob])
        XCTAssertEqual(bob.model.call?.phase, .connected)

        // The same for End.
        bob.model.endCall()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(system.requestedEnds, [id])
        XCTAssertEqual(bob.model.call?.phase, .connected, "Still up until the system confirms")
        system.onEnd?(id)
        await callTelling([alice, bob])
        XCTAssertNil(bob.model.call)
        XCTAssertNil(alice.model.call)
    }

    func testTheMediaIsBuiltOnlyAfterTheSystemHasSwitchedTheAudioOn() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        let caller = platform(alice), callee = platform(bob)
        caller.holdsAudio = true
        alice.messenger.sent = []
        Task { try? await alice.model.callManager.start(to: bob.id, video: false) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(caller.outgoing.count, 1, "The system's call screen is told first")
        XCTAssertNil(alice.model.callManager.currentMedia, "No audio engine yet: the call audio is not on")
        XCTAssertTrue(alice.messenger.sent.filter { $0.payload.kind == .callOffer }.isEmpty, "And no offer is sent yet")
        caller.releaseAudio()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNotNil(alice.model.callManager.currentMedia)
        XCTAssertEqual(alice.messenger.sent.filter { $0.payload.kind == .callOffer }.count, 1)

        // The same when answering.
        await callTelling([alice, bob])
        callee.holdsAudio = true
        bob.model.answerCall()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(bob.model.callManager.currentMedia, "Not built until the audio is on")
        callee.releaseAudio()
        await callTelling([alice, bob]); try await Task.sleep(for: .milliseconds(300)); await callTelling([alice, bob])
        XCTAssertEqual(bob.model.call?.phase, .connected)
    }

    func testDecliningEndsItForBothAndIsAMissedCallForTheOneCalled() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        try await alice.model.callManager.start(to: bob.id, video: true)
        await callTelling([alice, bob])
        XCTAssertEqual(bob.model.call?.isVideo, true)
        bob.model.endCall()
        await callTelling([alice, bob])
        XCTAssertNil(alice.model.call)
        XCTAssertNil(bob.model.call)
        XCTAssertEqual(bob.model.calls.first?.direction, .missed)
        XCTAssertEqual(alice.model.calls.first?.direction, .outgoing)
    }

    func testTheCallerCancellingStopsTheRing() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        let ringing = platform(bob)
        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob])
        XCTAssertEqual(bob.model.call?.phase, .incoming)
        alice.model.endCall()
        await callTelling([alice, bob])
        XCTAssertNil(bob.model.call)
        XCTAssertEqual(ringing.ended.count, 1)
        XCTAssertEqual(bob.model.calls.first?.direction, .missed)
    }

    func testSomeoneAlreadyOnACallIsToldBusyAndKeepsTheirCall() async throws {
        let p = try await callable("Alice", "Bob", "Carol"), alice = p[0], bob = p[1], carol = p[2]
        try await carol.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob, carol])
        bob.model.answerCall()
        await callTelling([alice, bob, carol]); try await Task.sleep(for: .milliseconds(300)); await callTelling([alice, bob, carol])
        XCTAssertEqual(bob.model.call?.name, "Carol")

        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob, carol])
        XCTAssertNil(alice.model.call, "Alice is told Bob is busy")
        XCTAssertEqual(bob.model.call?.name, "Carol", "Bob's call is not disturbed")
        XCTAssertEqual(bob.model.calls.first?.name, "Alice")
        XCTAssertEqual(bob.model.calls.first?.direction, .missed)
    }

    func testAStrangerOrABlockedPersonCannotRingYou() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        let ringing = platform(bob)
        var signal = CallSignal(id: UUID().uuidString, sdp: "v=0 offer x", video: false, key: Data(repeating: 1, count: 32))
        signal.candidates = nil
        var offer = Payload(kind: .callOffer, call: signal); offer.at = Date().timeIntervalSince1970
        bob.messenger.waiting = [Incoming(from: "stranger", payload: offer)]
        await bob.model.checkInbox()
        XCTAssertNil(bob.model.call)
        XCTAssertTrue(ringing.incoming.isEmpty)

        bob.model.block(chat: chatWith(bob).id)
        offer.call?.id = UUID().uuidString
        bob.messenger.waiting = [Incoming(from: alice.id, payload: offer)]
        await bob.model.checkInbox()
        XCTAssertNil(bob.model.call)
        XCTAssertTrue(ringing.incoming.isEmpty)
    }

    func testAnOfferThatArrivesTooLateIsAMissedCallNotARing() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        let ringing = platform(bob)
        var offer = Payload(kind: .callOffer, call: CallSignal(id: UUID().uuidString, sdp: "v=0 offer x", video: false, key: Data(repeating: 1, count: 32)))
        offer.at = Date().timeIntervalSince1970 - 180
        bob.messenger.waiting = [Incoming(from: alice.id, payload: offer)]
        await bob.model.checkInbox()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(bob.model.call)
        XCTAssertTrue(ringing.incoming.isEmpty)
        XCTAssertEqual(bob.model.calls.first?.direction, .missed)
    }

    func testBadOrOddSignalsAreDroppedBeforeAnythingHappens() throws {
        let id = UUID().uuidString
        let key = Data(repeating: 1, count: 32)
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, sdp: "v=0 ok", video: true, key: key), kind: .callOffer))
        XCTAssertNil(Clean.callSignal(CallSignal(id: "not a uuid", sdp: "v=0 ok", key: key), kind: .callOffer))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: "v=0 ok", key: Data(count: 16)), kind: .callOffer), "A key of the wrong size")
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: "hello", key: key), kind: .callOffer))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: "v=0" + String(repeating: "x", count: 20_000), key: key), kind: .callOffer))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: "v=0 ok"), kind: .callOffer), "An offer needs its key")
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, sdp: "v=0 answer"), kind: .callAnswer))
        let ok = CallCandidate(sdp: "candidate:1 1 udp 1 10.0.0.1 5000 typ host", mLineIndex: 0, mid: "0")
        XCTAssertEqual(Clean.callSignal(CallSignal(id: id, candidates: [ok, CallCandidate(sdp: "evil", mLineIndex: 0, mid: nil)]), kind: .callCandidates)?.candidates, [ok])
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, candidates: []), kind: .callCandidates))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, candidates: [CallCandidate(sdp: "candidate:" + String(repeating: "a", count: 800), mLineIndex: 0, mid: nil)]), kind: .callCandidates))
        XCTAssertEqual(Clean.callSignal(CallSignal(id: id, candidates: Array(repeating: ok, count: 60)), kind: .callCandidates)?.candidates?.count, 24)
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, reason: .hangup), kind: .callEnd))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id), kind: .callEnd))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: "v=0 ok", key: key), kind: .text), "Only for call messages")
        // Things that don't belong with a kind are stripped, not passed on.
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: "v=0 ok", key: key, candidates: [ok], reason: .hangup), kind: .callOffer)?.reason)
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: "v=0 a", key: key), kind: .callAnswer)?.key, "An answer never carries a key")
    }

    func testWithNoRelayAndDirectCallsNotAllowedACallDoesNotStart() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        alice.model.allowDirectCalls = false
        alice.messenger.sent = []
        alice.model.startCall(in: chatWith(alice).id, video: false)
        await callTelling([alice, bob])
        XCTAssertNil(alice.model.call)
        XCTAssertEqual(alice.model.callProblem, CallStartError.needsRelay.errorDescription)
        XCTAssertTrue(alice.messenger.sent.filter { $0.payload.kind == .callOffer }.isEmpty, "Nothing was sent: no address is shown")
        XCTAssertNil(bob.model.call)
    }

    func testWithARelayTheCallGoesOnlyThroughItAndNeedsNoPermissionToShowAddresses() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        alice.model.allowDirectCalls = false
        bob.model.allowDirectCalls = false
        let relay = RelayServer(urls: ["turns:relay.test:443"], username: "1:abc", credential: "secret")
        alice.messenger.relays = [relay]; bob.messenger.relays = [relay]
        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob])
        bob.model.answerCall()
        await callTelling([alice, bob])
        let a = try XCTUnwrap(alice.model.callManager.currentMedia as? LoopbackCallMedia)
        let b = try XCTUnwrap(bob.model.callManager.currentMedia as? LoopbackCallMedia)
        XCTAssertTrue(a.relayOnly && b.relayOnly, "Neither side may connect except through the relay")
        XCTAssertEqual(a.relays, [relay])
        XCTAssertEqual(b.relays, [relay])
    }

    func testTurningTheRelayOffLetsThatPhoneConnectDirectlyAndOnlyThatPhone() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        alice.model.allowDirectCalls = false
        bob.model.allowDirectCalls = false
        alice.model.useRelayForCalls = false
        let relay = RelayServer(urls: ["turns:relay.test:443"], username: "1:abc", credential: "secret")
        alice.messenger.relays = [relay]; bob.messenger.relays = [relay]
        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob])
        bob.model.answerCall()
        await callTelling([alice, bob])
        let a = try XCTUnwrap(alice.model.callManager.currentMedia as? LoopbackCallMedia)
        let b = try XCTUnwrap(bob.model.callManager.currentMedia as? LoopbackCallMedia)
        XCTAssertFalse(a.relayOnly, "Alice chose to connect directly")
        XCTAssertTrue(b.relayOnly, "Bob did not, so Bob's address stays hidden")
    }

    func testOnlyTheProvidersOwnNamesAreAccepted() {
        for host in ["giphy.com", "api.giphy.com", "media0.giphy.com"] { XCTAssertTrue(GifService.isProvider(host), host) }
        for host in ["evilgiphy.com", "giphy.com.example.net", ""] { XCTAssertFalse(GifService.isProvider(host), host) }
        XCTAssertFalse(GifService.isProvider(nil))
    }

    func testWithoutTheMicrophoneACallDoesNotStart() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        alice.model.callManager.permissions = { _ in false }
        alice.messenger.sent = []
        alice.model.startCall(in: chatWith(alice).id, video: false)
        await callTelling([alice, bob])
        XCTAssertNil(alice.model.call)
        XCTAssertEqual(alice.model.callProblem, CallMediaError.microphoneDenied.errorDescription)
        XCTAssertTrue(alice.messenger.sent.filter { $0.payload.kind == .callOffer }.isEmpty)
    }

    func testCallingSomeoneYouHaveNotChattedWithIsRefused() async throws {
        let alice = phone("Alice")
        alice.model.allowDirectCalls = true
        do { try await alice.model.callManager.start(to: "someone", video: false); XCTFail("Should refuse") }
        catch { XCTAssertEqual(error as? CallStartError, .notAllowed) }
    }

    func testBothCallingEachOtherAtOnceMakesOneCall() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        async let a: Void = alice.model.callManager.start(to: bob.id, video: false)
        async let b: Void = bob.model.callManager.start(to: alice.id, video: false)
        _ = try await (a, b)
        await callTelling([alice, bob])
        let phases = [alice.model.call?.phase, bob.model.call?.phase]
        XCTAssertEqual(phases.compactMap { $0 }.filter { $0 == .incoming }.count, 1, "One of them is the person called: \(phases)")
        XCTAssertEqual(phases.compactMap { $0 }.filter { $0 == .calling }.count, 1, "The other is the caller: \(phases)")
        let callee = alice.model.call?.phase == .incoming ? alice : bob
        callee.model.answerCall()
        await callTelling([alice, bob]); try await Task.sleep(for: .milliseconds(300)); await callTelling([alice, bob])
        XCTAssertEqual(alice.model.call?.phase, .connected)
        XCTAssertEqual(bob.model.call?.phase, .connected)
    }

    func testARingWithNoAnswerTimesOutOnBothSidesAsAMissedCall() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        var limits = CallManager.Limits(); limits.ring = 0.6
        alice.model.resetCallManager(limits: limits); bob.model.resetCallManager(limits: limits)
        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob])
        XCTAssertEqual(bob.model.call?.phase, .incoming)
        try await Task.sleep(for: .milliseconds(900))
        await callTelling([alice, bob])
        XCTAssertNil(alice.model.call)
        XCTAssertNil(bob.model.call)
        XCTAssertEqual(bob.model.calls.first?.direction, .missed)
        XCTAssertEqual(alice.model.calls.first?.direction, .outgoing)
    }

    func testADroppedConnectionEndsTheCallAfterAGraceAndComesBackIfItReturns() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        var limits = CallManager.Limits(); limits.reconnect = 0.5
        alice.model.resetCallManager(limits: limits); bob.model.resetCallManager(limits: limits)
        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob]); bob.model.answerCall()
        await callTelling([alice, bob]); try await Task.sleep(for: .milliseconds(300)); await callTelling([alice, bob])
        XCTAssertEqual(alice.model.call?.phase, .connected)
        let media = try XCTUnwrap(alice.model.callManager.currentMedia as? LoopbackCallMedia)
        media.simulate(.disconnected)
        try await Task.sleep(for: .milliseconds(150))
        media.simulate(.connected)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(alice.model.call?.phase, .connected, "It came back in time")
        media.simulate(.disconnected)
        try await Task.sleep(for: .milliseconds(900))
        await callTelling([alice, bob])
        XCTAssertNil(alice.model.call, "It did not come back")
        XCTAssertNil(bob.model.call, "The other side is told")
    }

    func testAFailureInTheMediaEndsTheCallAndTellsTheOtherSide() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob]); bob.model.answerCall()
        await callTelling([alice, bob]); try await Task.sleep(for: .milliseconds(300)); await callTelling([alice, bob])
        let media = try XCTUnwrap(bob.model.callManager.currentMedia as? LoopbackCallMedia)
        media.simulate(.failed("The call's encryption failed"))
        try await Task.sleep(for: .milliseconds(200))
        await callTelling([alice, bob])
        XCTAssertNil(bob.model.call)
        XCTAssertNil(alice.model.call)
    }

    func testSignalsForAnotherCallAreIgnored() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob])
        for kind in [Payload.Kind.callEnd, .callCandidates, .callAnswer] {
            var payload = Payload(kind: kind, call: CallSignal(id: UUID().uuidString, sdp: kind == .callAnswer ? "v=0 x" : nil,
                                                                candidates: kind == .callCandidates ? [CallCandidate(sdp: "candidate:1 1 udp 1 1.1.1.1 1 typ host", mLineIndex: 0, mid: "0")] : nil,
                                                                reason: kind == .callEnd ? .hangup : nil))
            payload.at = Date().timeIntervalSince1970
            bob.messenger.waiting = [Incoming(from: alice.id, payload: payload)]
            await bob.model.checkInbox()
            alice.messenger.waiting = [Incoming(from: bob.id, payload: payload)]
            await alice.model.checkInbox()
        }
        XCTAssertEqual(bob.model.call?.phase, .incoming, "A message about some other call changes nothing")
        XCTAssertEqual(alice.model.call?.phase, .calling)
    }

    func testARingBeforeTheMessageBecomesTheRealCallWhenTheOfferArrives() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        let screen = platform(bob)
        var offer: Payload?
        alice.messenger.sent = []
        try await alice.model.callManager.start(to: bob.id, video: false)
        offer = alice.messenger.sent.first { $0.payload.kind == .callOffer }?.payload
        // Apple's ring comes first. The call is reported at once, with no name.
        bob.messenger.waiting = []
        bob.model.callManager.ringArrived {
            if let offer { bob.messenger.waiting = [Incoming(from: alice.id, payload: offer)] }
            await bob.model.checkInbox()
        }
        XCTAssertEqual(screen.incoming.count, 1, "Reported to the system straight away")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(bob.model.call?.name, "Alice")
        XCTAssertEqual(screen.incoming.count, 1, "The same call on the system's screen")
        XCTAssertEqual(screen.updated, screen.incoming, "It was updated with the name, not reported again")
        XCTAssertEqual(bob.model.call?.id, screen.incoming.first)
    }

    func testAnswerFromTheSystemScreenBeforeTheOfferIsReadIsCarriedOut() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        let screen = platform(bob)
        alice.messenger.sent = []
        try await alice.model.callManager.start(to: bob.id, video: false)
        let offer = try XCTUnwrap(alice.messenger.sent.first { $0.payload.kind == .callOffer }?.payload)
        bob.model.callManager.ringArrived { }
        let placeholder = try XCTUnwrap(screen.incoming.first)
        screen.onAnswer?(placeholder)
        try await Task.sleep(for: .milliseconds(100))
        bob.messenger.waiting = [Incoming(from: alice.id, payload: offer)]
        await bob.model.checkInbox()
        await callTelling([alice, bob]); try await Task.sleep(for: .milliseconds(300)); await callTelling([alice, bob])
        XCTAssertEqual(bob.model.call?.phase, .connected, "Answered on the lock screen, connected once the offer came in")
    }

    func testARingThatNeverGetsItsMessageEndsTheReportedCall() async throws {
        let bob = phone("Bob")
        let screen = platform(bob)
        bob.model.callManager.ringArrived { }
        XCTAssertEqual(screen.incoming.count, 1)
        try await Task.sleep(for: .seconds(8.6))
        XCTAssertEqual(screen.ended, screen.incoming, "Nothing came, so the call on the screen is ended")
        XCTAssertNil(bob.model.call)
    }

    func testARingWhileAlreadyOnACallIsReportedAndEndedAtOnce() async throws {
        let p = try await callable("Alice", "Bob"), alice = p[0], bob = p[1]
        let screen = platform(bob)
        try await alice.model.callManager.start(to: bob.id, video: false)
        await callTelling([alice, bob])
        let before = screen.incoming.count
        bob.model.callManager.ringArrived { }
        XCTAssertEqual(screen.incoming.count, before + 1, "The system requires every ring to be reported")
        XCTAssertEqual(screen.ended.count, 1, "and it is ended at once")
        XCTAssertEqual(bob.model.call?.name, "Alice", "The real call is not disturbed")
    }

    // MARK: Account age on requests

    /// A voucher for an account, signed the way the server signs one (with a key of our own for the test).
    private func voucher(_ key: PrivateKey, for accountID: String, age: String, issuedAt: Date? = nil) -> AgeProof {
        let issued = (issuedAt ?? clock).timeIntervalSince1970.rounded()
        let signature = key.generateSignature(message: AgeProof.message(accountID: accountID, age: age, issuedAt: issued))
        return AgeProof(age: age, issuedAt: issued, signature: Data(signature))
    }

    func testARequestShowsTheSendersAgeWhenTheServersSignatureChecks() async throws {
        let key = PrivateKey.generate()
        AgeProofTrust.override = key.publicKey
        defer { AgeProofTrust.override = nil }
        let alice = phone("Alice"), bob = phone("Bob")
        alice.messenger.voucher = voucher(key, for: alice.id, age: "over_year")
        try await alice.model.sendRequest(to: HandleLookup(name: "Bob", tone: .amber, age: .new, accountID: bob.id), handle: "x.bcdf1234", text: "Hi")
        await settle([alice, bob], rounds: 2)
        let request = try XCTUnwrap(bob.model.requests.first { $0.accountID == alice.id })
        XCTAssertEqual(request.age, .overAYear)
    }

    func testARequestWithNoVoucherOrABadOneShowsNoAge() async throws {
        let key = PrivateKey.generate()
        AgeProofTrust.override = key.publicKey
        defer { AgeProofTrust.override = nil }
        let bob = phone("Bob")
        func send(_ proof: AgeProof?, from id: String) async {
            var payload = Payload(kind: .request, name: "Someone", text: "Hi", ageProof: proof)
            payload.id = nil
            bob.messenger.waiting = [Incoming(from: id, payload: payload)]
            await bob.model.checkInbox()
        }
        let other = PrivateKey.generate()
        let cases: [(String, AgeProof?)] = [
            ("none", nil),
            ("someone else's key", voucher(other, for: "carol-1", age: "over_year")),
            ("another account's voucher", voucher(key, for: "someone-else", age: "over_year")),
            ("too old", voucher(key, for: "carol-3", age: "over_year", issuedAt: clock.addingTimeInterval(-4 * 86_400))),
            ("from the future", voucher(key, for: "carol-4", age: "over_year", issuedAt: clock.addingTimeInterval(3_600))),
            ("not a range", { var p = voucher(key, for: "carol-5", age: "over_year"); p.age = "ancient"; return p }()),
            ("changed range", { var p = voucher(key, for: "carol-6", age: "under_week"); p.age = "over_year"; return p }()),
        ]
        for (index, (name, proof)) in cases.enumerated() {
            let id = ["carol-1", "carol-2", "carol-3", "carol-4", "carol-5", "carol-6", "carol-7"][index]
            await send(proof, from: id)
            XCTAssertEqual(bob.model.requests.first { $0.accountID == id }?.age, .unknown, name)
        }
    }

    func testAVoucherIsBelievedForThreeDaysAndNotLonger() async throws {
        let key = PrivateKey.generate()
        let proof = voucher(key, for: "carol", age: "under_year")
        let now = clock
        XCTAssertEqual(proof.verified(for: "carol", now: now, key: key.publicKey), .underAYear)
        XCTAssertEqual(proof.verified(for: "carol", now: now.addingTimeInterval(3 * 86_400 - 60), key: key.publicKey), .underAYear)
        XCTAssertNil(proof.verified(for: "carol", now: now.addingTimeInterval(3 * 86_400 + 60), key: key.publicKey))
        XCTAssertNil(proof.verified(for: "carol", now: now.addingTimeInterval(-1_000), key: key.publicKey), "Made in the future")
        XCTAssertNil(proof.verified(for: "CAROL-2", now: now, key: key.publicKey))
        XCTAssertEqual(proof.verified(for: "CAROL", now: now, key: key.publicKey), .underAYear, "Capital letters in an ID don't matter")
        XCTAssertNil(proof.verified(for: "carol", now: now, key: nil), "With no key to check against, nothing is believed")
        XCTAssertEqual(Clean.ageProof(proof), proof)
        XCTAssertNil(Clean.ageProof(AgeProof(age: "x", issuedAt: 1, signature: proof.signature)))
        XCTAssertNil(Clean.ageProof(AgeProof(age: "over_year", issuedAt: 1, signature: Data(count: 10))))
    }

    // MARK: Link previews

    private final class FakeWeb: LinkPreviewFetching, @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        var count: Int { lock.withLock { calls } }
        func preview(for url: URL) async -> LinkPreview? {
            lock.withLock { calls += 1 }
            return LinkPreview(url: url.absoluteString, title: "Example page", image: nil)
        }
    }

    func testPreviewsAreOffByDefaultAndThenNothingContactsAWebsite() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        let web = FakeWeb()
        alice.model.previewFetcher = web
        XCTAssertFalse(alice.model.linkPreviewsOn)
        let none = await alice.model.makePreview(for: "see https://example.com/page")
        XCTAssertNil(none)
        XCTAssertEqual(web.count, 0)
        try await befriend(alice, bob)
        // Even if a card is handed in, nothing is sent while the setting is off.
        alice.model.send("see https://example.com/page", to: chatWith(alice).id, preview: LinkPreview(url: "https://example.com/page", title: "x", image: nil))
        await settle([alice, bob])
        XCTAssertNil(chatWith(bob).messages.last?.linkPreview)
        XCTAssertNil(chatWith(alice).messages.last?.linkPreview)
    }

    func testTheSenderMakesTheCardAndTheReaderNeverContactsTheWebsite() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        let aliceWeb = FakeWeb(), bobWeb = FakeWeb()
        alice.model.previewFetcher = aliceWeb
        bob.model.previewFetcher = bobWeb
        alice.model.linkPreviewsOn = true
        bob.model.linkPreviewsOn = true
        try await befriend(alice, bob)
        let text = "look https://example.com/page"
        let card = await alice.model.makePreview(for: text)
        XCTAssertEqual(card?.title, "Example page")
        XCTAssertEqual(aliceWeb.count, 1)
        alice.model.send(text, to: chatWith(alice).id, preview: card)
        await settle([alice, bob])
        XCTAssertEqual(chatWith(bob).messages.last?.linkPreview, card)
        XCTAssertEqual(chatWith(alice).messages.last?.linkPreview, card)
        XCTAssertEqual(bobWeb.count, 0, "The person reading it never contacts the site")
        XCTAssertEqual(aliceWeb.count, 1)
    }

    func testACardForADifferentLinkIsNotShown() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        var payload = Payload(kind: .text, text: "look at https://example.com/safe", id: UUID().uuidString)
        payload.linkPreview = LinkPreview(url: "https://evil.example.net/phish", title: "Your bank", image: nil)
        bob.messenger.waiting = [Incoming(from: alice.id, payload: payload)]
        await bob.model.checkInbox()
        XCTAssertEqual(chatWith(bob).messages.last?.body, .text("look at https://example.com/safe"))
        XCTAssertNil(chatWith(bob).messages.last?.linkPreview)
    }

    func testACardIsKeptAcrossARestart() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        alice.model.linkPreviewsOn = true
        try await befriend(alice, bob)
        let text = "https://example.com/page"
        let card = LinkPreview(url: text, title: "Kept", image: nil)
        alice.model.send(text, to: chatWith(alice).id, preview: card)
        await settle([alice, bob])
        let reopened = AppModel(backend: UnconnectedBackend(), messenger: alice.messenger, archive: alice.archive,
                                defaults: UserDefaults(suiteName: "reopen-\(UUID().uuidString)")!, now: { self.clock })
        reopened.finishOnboarding()
        reopened.load()
        XCTAssertEqual(reopened.chats.first { $0.groupID == nil }?.messages.last?.linkPreview, card)
    }

    // MARK: Profile photos

    private func jpeg(_ side: Int = 192, color: UIColor = .systemTeal) -> Data {
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            color.setFill(); context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }.jpegData(compressionQuality: 0.7)!
    }

    func testAProfilePhotoReachesPeopleWeKnowAndNoOneElse() async throws {
        let alice = phone("Alice"), bob = phone("Bob"), carol = phone("Carol")
        try await befriend(alice, bob)
        let photo = jpeg()
        alice.model.setProfilePhoto(photo)
        await settle([alice, bob, carol])
        XCTAssertEqual(bob.model.photo(for: alice.id), photo)
        XCTAssertNil(carol.model.photo(for: alice.id), "A stranger never gets it")
        XCTAssertEqual(alice.model.profilePhoto, photo)
        alice.model.setProfilePhoto(nil)
        await settle([alice, bob])
        XCTAssertNil(bob.model.photo(for: alice.id), "Taking it away takes it from their phone too")
        XCTAssertNil(alice.model.profilePhoto)
    }

    func testAPhotoWaitsForTheAcceptanceAndThenGoesBothWays() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        let a = jpeg(color: .systemRed), b = jpeg(color: .systemBlue)
        alice.model.setProfilePhoto(a)
        bob.model.setProfilePhoto(b)
        try await alice.model.sendRequest(to: HandleLookup(name: "Bob", tone: .amber, age: .new, accountID: bob.id), handle: "x.bcdf1234", text: "Hi")
        await settle([alice, bob], rounds: 2)
        XCTAssertNil(bob.model.photo(for: alice.id), "Not before they accept: a request carries no photo")
        bob.model.accept(try XCTUnwrap(bob.model.requests.first { $0.accountID == alice.id }))
        await settle([alice, bob], rounds: 4)
        XCTAssertEqual(alice.model.photo(for: bob.id), b)
        XCTAssertEqual(bob.model.photo(for: alice.id), a)
    }

    func testWhenTheyWriteInsteadOfAcceptingOurPhotoGoesToThemToo() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        alice.model.setProfilePhoto(jpeg())
        try await alice.model.sendRequest(to: HandleLookup(name: "Bob", tone: .amber, age: .new, accountID: bob.id), handle: "x.bcdf1234", text: "Hi")
        await settle([alice, bob], rounds: 2)
        alice.messenger.sent = []
        // Bob writes without tapping accept: that counts as a yes.
        alice.messenger.waiting = [Incoming(from: bob.id, payload: Payload(kind: .text, text: "hello", id: UUID().uuidString))]
        await alice.model.checkInbox()
        try await Task.sleep(for: .milliseconds(150))
        let sent = alice.messenger.sent.filter { $0.payload.kind == .profile && $0.payload.avatar != nil }
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.to, bob.id)
    }

    func testAPhotoFromSomeoneWeDoNotKnowOrThatIsNotAPhotoIsIgnored() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        var stranger = Payload(kind: .profile); stranger.avatar = jpeg()
        bob.messenger.waiting = [Incoming(from: "someone-else", payload: stranger)]
        await bob.model.checkInbox()
        XCTAssertNil(bob.model.photo(for: "someone-else"))
        // From a friend, but not a small JPEG: a big picture, a PNG, text.
        let png = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 50)).image { UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 50, height: 50)) }.pngData()!
        for bad in [jpeg(600), png, Data("not a picture".utf8), Data(repeating: 0xFF, count: 40_000)] {
            var payload = Payload(kind: .profile); payload.avatar = bad
            bob.messenger.waiting = [Incoming(from: alice.id, payload: payload)]
            await bob.model.checkInbox()
            XCTAssertNil(bob.model.photo(for: alice.id), "Refused: \(bad.count) bytes")
        }
    }

    func testABlockedPersonsPhotoIsNotKeptAndTheyGetNoneOfOurs() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        bob.model.block(chat: chatWith(bob).id)
        alice.model.setProfilePhoto(jpeg())
        await settle([alice, bob])
        XCTAssertNil(bob.model.photo(for: alice.id))
        bob.model.setProfilePhoto(jpeg(color: .systemPink))
        await settle([alice, bob])
        XCTAssertNil(alice.model.photo(for: bob.id), "A blocked person is not sent anything")
    }

    func testDeletingTheAccountRemovesEveryPhoto() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.setProfilePhoto(jpeg())
        bob.model.setProfilePhoto(jpeg(color: .systemOrange))
        await settle([alice, bob])
        XCTAssertNotNil(alice.model.photo(for: bob.id))
        try await alice.model.resetAccount()
        XCTAssertNil(alice.model.profilePhoto)
        XCTAssertNil(alice.model.photo(for: bob.id))
        XCTAssertTrue(alice.model.avatars.all().isEmpty)
    }

    func testBackupDataCarriesOthersPhotosButNotOurOwn() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        alice.model.setProfilePhoto(jpeg())
        bob.model.setProfilePhoto(jpeg(color: .systemOrange))
        await settle([alice, bob])
        let data = alice.model.backupData
        XCTAssertEqual(Set(data.avatars?.keys ?? [:].keys), [bob.id], "Our own comes back from the account record instead")
    }

    // MARK: Alerts

    func testAnAlertForAFileSaysWhatItIs() {
        let friend = UUID().uuidString.lowercased(), group = UUID().uuidString.lowercased()
        var directory = NotificationDirectory(known: [friend], names: [friend: "Mom"])
        directory.groups = [group: GroupLabel(title: "Club", names: [friend: "Mom"], muted: false)]
        let pointer = AttachmentPointer(id: String(repeating: "aa", count: 16), key: Data(repeating: 1, count: 64), digest: Data(repeating: 2, count: 32),
                                        size: 10, storedSize: AttachmentCipher.storedSize(forFileOf: 10), kind: .image, contentType: "image/jpeg")
        var one = Payload(kind: .text, text: "", id: UUID().uuidString); one.attachments = [pointer]
        XCTAssertEqual(NotificationContent.make(for: [Incoming(from: friend, payload: one)], directory: directory, preview: .full),
                       NotificationText(title: "Mom", body: "Photo"))
        var inGroup = one; inGroup.group = GroupRef(id: group, version: 1, hash: nil)
        XCTAssertEqual(NotificationContent.make(for: [Incoming(from: friend, payload: inGroup)], directory: directory, preview: .full),
                       NotificationText(title: "Club", body: "Mom: Photo"))
        var pdf = pointer; pdf.kind = .file; pdf.fileName = "report.pdf"
        var file = Payload(kind: .text, text: "", id: UUID().uuidString); file.attachments = [pdf]
        XCTAssertEqual(NotificationContent.make(for: [Incoming(from: friend, payload: file)], directory: directory, preview: .full)?.body, "report.pdf")
        XCTAssertEqual(NotificationContent.make(for: [Incoming(from: friend, payload: one)], directory: directory, preview: .nameOnly)?.body, "New message",
                       "With names only, not even the kind of file is shown")
    }
}

// MARK: - Changing a call that is running, and group calls

@MainActor
final class CallFeatureTests: XCTestCase {
    private var mesh = Mesh()

    override func setUp() async throws {
        CallManager.instantNotices = true
        mesh = Mesh()
    }

    private func phone(_ name: String, limits: CallManager.Limits? = nil) -> Phone {
        let messenger = MeshMessenger(mesh: mesh)
        let archive = MemoryArchive()
        let model = AppModel(backend: UnconnectedBackend(), messenger: messenger, archive: archive,
                             defaults: UserDefaults(suiteName: "callfeat-\(UUID().uuidString)")!)
        model.profile.displayName = name
        model.finishOnboarding()
        model.allowDirectCalls = true
        if let limits { model.resetCallManager(limits: limits) }
        return Phone(model: model, messenger: messenger, archive: archive)
    }

    private func settle(_ phones: [Phone], rounds: Int = 8) async {
        for _ in 0..<rounds {
            try? await Task.sleep(for: .milliseconds(25))
            for phone in phones { await phone.model.checkInbox() }
        }
    }

    private func befriend(_ a: Phone, _ b: Phone) async throws {
        try await a.model.sendRequest(to: HandleLookup(name: b.name, tone: .amber, age: .new, accountID: b.id), handle: "x.bcdf1234", text: "Hi")
        await settle([a, b], rounds: 2)
        b.model.accept(try XCTUnwrap(b.model.requests.first { $0.accountID == a.id }))
        await settle([a, b], rounds: 2)
    }

    private func media(_ phone: Phone, with other: Phone? = nil) throws -> LoopbackCallMedia {
        if let other { return try XCTUnwrap(phone.model.callManager.legMedia[other.id] as? LoopbackCallMedia) }
        return try XCTUnwrap(phone.model.callManager.currentMedia as? LoopbackCallMedia)
    }

    /// Alice calls Bob, Bob answers, and both are connected.
    private func connectedPair(video: Bool = false, limits: CallManager.Limits? = nil) async throws -> (Phone, Phone) {
        let alice = phone("Alice", limits: limits), bob = phone("Bob", limits: limits)
        try await befriend(alice, bob)
        try await alice.model.callManager.start(to: bob.id, video: video)
        await settle([alice, bob])
        bob.model.answerCall()
        await settle([alice, bob]); try await Task.sleep(for: .milliseconds(300)); await settle([alice, bob])
        XCTAssertEqual(alice.model.call?.phase, .connected)
        XCTAssertEqual(bob.model.call?.phase, .connected)
        return (alice, bob)
    }

    // MARK: Switching networks

    func testANetworkChangeLooksForANewRouteAndTheOtherPhoneAnswers() async throws {
        let (alice, bob) = try await connectedPair()
        alice.model.callManager.networkChanged()
        await settle([alice, bob])
        let a = try media(alice), b = try media(bob)
        XCTAssertEqual(a.updatesMade.count, 1)
        XCTAssertTrue(a.updatesMade[0].restartRoute)
        XCTAssertFalse(a.updatesMade[0].addVideo)
        XCTAssertEqual(b.updatesAccepted.count, 1)
        XCTAssertTrue(b.updatesAccepted[0].polite, "The phone that was called gives way in a clash")
        XCTAssertEqual(a.updateAnswers.count, 1, "The answer came back and was applied")
        XCTAssertEqual(alice.model.call?.phase, .connected, "Nothing else changes: the call carries on")
        // Either side can do it.
        bob.model.callManager.networkChanged()
        await settle([alice, bob])
        XCTAssertEqual(b.updatesMade.count, 1)
        XCTAssertEqual(a.updatesAccepted.count, 1)
        XCTAssertFalse(a.updatesAccepted[0].polite)
    }

    func testWhenBothPhonesChangeAtOnceTheOneThatCalledKeepsItsOffer() async throws {
        let (alice, bob) = try await connectedPair()
        try media(alice).ignoresUpdates = true   // alice's own offer is in flight, so she sets bob's aside
        alice.messenger.sent = []
        bob.messenger.sent = []
        alice.model.callManager.networkChanged()
        bob.model.callManager.networkChanged()
        await settle([alice, bob])
        XCTAssertTrue(alice.messenger.sent.filter { $0.payload.kind == .callUpdateAnswer }.isEmpty, "Alice set Bob's offer aside")
        XCTAssertEqual(bob.messenger.sent.filter { $0.payload.kind == .callUpdateAnswer }.count, 1, "Bob gave way and answered Alice's")
        XCTAssertEqual(alice.model.call?.phase, .connected)
    }

    func testADroppedConnectionTriesNewRoutesAndComesBack() async throws {
        var limits = CallManager.Limits()
        limits.retryFirst = 0.05; limits.retryEvery = 0.1; limits.reconnect = 5
        let (alice, bob) = try await connectedPair(limits: limits)
        let a = try media(alice)
        a.simulate(.disconnected)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(alice.model.call?.reconnecting, true, "The screen says it is reconnecting")
        try await Task.sleep(for: .milliseconds(250))
        await settle([alice, bob])
        XCTAssertGreaterThanOrEqual(a.updatesMade.count, 2, "It keeps trying new routes")
        a.simulate(.connected)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(alice.model.call?.reconnecting, false)
        XCTAssertEqual(alice.model.call?.phase, .connected)
        let count = a.updatesMade.count
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(a.updatesMade.count, count, "It stops trying once connected")
        XCTAssertNotNil(alice.model.call, "And the call was not ended after the grace time")
    }

    func testAConnectionThatNeverComesBackEndsTheCallForBoth() async throws {
        var limits = CallManager.Limits()
        limits.retryFirst = 0.05; limits.retryEvery = 0.1; limits.reconnect = 0.5
        let (alice, bob) = try await connectedPair(limits: limits)
        try media(alice).simulate(.disconnected)
        try await Task.sleep(for: .milliseconds(900))
        await settle([alice, bob])
        XCTAssertNil(alice.model.call)
        XCTAssertNil(bob.model.call, "The other phone is told")
    }

    func testAConnectionThatFailsAfterWorkingGetsTheSameChanceToComeBack() async throws {
        var limits = CallManager.Limits()
        limits.retryFirst = 0.05; limits.retryEvery = 0.1; limits.reconnect = 5
        let (alice, bob) = try await connectedPair(limits: limits)
        try media(alice).simulate(.failed(CallMediaEvent.connectionFailed))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNotNil(alice.model.call, "A failure of the connection is not the end of a call that was working")
        XCTAssertEqual(alice.model.call?.reconnecting, true)
        _ = bob
    }

    // MARK: Camera and background

    func testTheCameraPausesInTheBackgroundAndTheOtherPersonIsTold() async throws {
        let (alice, bob) = try await connectedPair(video: true)
        XCTAssertEqual(bob.model.call?.participants.first?.cameraOff, false)
        alice.model.callManager.appInBackground(true)
        await settle([alice, bob])
        XCTAssertTrue(try media(alice).cameraPaused)
        XCTAssertEqual(bob.model.call?.participants.first?.cameraOff, true, "Bob sees that the camera is paused, not a frozen picture")
        alice.model.callManager.appInBackground(false)
        await settle([alice, bob])
        XCTAssertFalse(try media(alice).cameraPaused)
        XCTAssertEqual(bob.model.call?.participants.first?.cameraOff, false)
    }

    func testVideoViewsThatAskTooEarlyAreConnectedOnceTheMediaExists() async throws {
        let alice = phone("Alice"), bob = phone("Bob")
        try await befriend(alice, bob)
        let theirs = UIView(), mine = UIView()
        // The call screen opens as soon as the call starts, before its media is built.
        alice.model.callManager.showRemoteVideo(in: theirs)
        alice.model.callManager.showLocalVideo(in: mine)
        try await alice.model.callManager.start(to: bob.id, video: true)
        await settle([alice, bob])
        let media = try media(alice)
        XCTAssertEqual(media.remoteViews, [theirs], "Their picture is drawn in the view that asked early")
        XCTAssertEqual(media.localViews, [mine], "And so is this phone's own")
        // Asking after the media exists connects at once, and nothing is drawn twice.
        let later = UIView()
        alice.model.callManager.showRemoteVideo(in: later)
        XCTAssertEqual(media.remoteViews, [theirs, later])
        XCTAssertEqual(media.localViews.count, 1)
        // The answering side too.
        let answering = UIView()
        bob.model.callManager.showRemoteVideo(in: answering)
        bob.model.answerCall()
        await settle([alice, bob]); try await Task.sleep(for: .milliseconds(300)); await settle([alice, bob])
        XCTAssertEqual(try self.media(bob).remoteViews, [answering])
    }

    func testAFloatingWindowKeepsTheCameraGoingSoNothingIsPaused() async throws {
        let (alice, bob) = try await connectedPair(video: true)
        try media(alice).cameraSurvivesBackground = true
        alice.model.callManager.appInBackground(true)
        await settle([alice, bob])
        XCTAssertFalse(try media(alice).cameraPaused)
        XCTAssertEqual(bob.model.call?.participants.first?.cameraOff, false)
        // If iOS takes it away after all, it is paused and the other person is told.
        alice.model.callManager.cameraInterrupted(true)
        await settle([alice, bob])
        XCTAssertTrue(try media(alice).cameraPaused)
        XCTAssertEqual(bob.model.call?.participants.first?.cameraOff, true)
        alice.model.callManager.appInBackground(false)
        alice.model.callManager.cameraInterrupted(false)
        await settle([alice, bob])
        XCTAssertFalse(try media(alice).cameraPaused)
        XCTAssertEqual(bob.model.call?.participants.first?.cameraOff, false)
    }

    func testAnAudioCallIsLeftAloneInTheBackground() async throws {
        let (alice, bob) = try await connectedPair(video: false)
        alice.messenger.sent = []
        alice.model.callManager.appInBackground(true)
        await settle([alice, bob])
        XCTAssertTrue(alice.messenger.sent.isEmpty, "Nothing to pause, nothing to say")
        XCTAssertFalse(try media(alice).cameraPaused)
    }

    func testReturningDoesNotTurnOnACameraThePersonSwitchedOff() async throws {
        let (alice, bob) = try await connectedPair(video: true)
        alice.model.setCallCamera(off: true)
        await settle([alice, bob])
        XCTAssertEqual(bob.model.call?.participants.first?.cameraOff, true)
        alice.model.callManager.appInBackground(true)
        alice.model.callManager.appInBackground(false)
        await settle([alice, bob])
        XCTAssertEqual(bob.model.call?.participants.first?.cameraOff, true, "Still off: they chose that")
    }

    func testMutingIsShownToTheOtherPerson() async throws {
        let (alice, bob) = try await connectedPair()
        alice.model.setCallMuted(true)
        await settle([alice, bob])
        XCTAssertEqual(bob.model.call?.participants.first?.muted, true)
        alice.model.setCallMuted(false)
        await settle([alice, bob])
        XCTAssertEqual(bob.model.call?.participants.first?.muted, false)
    }

    // MARK: Audio to video

    func testSwitchingAnAudioCallToVideoNeedsTheOtherPersonToAgree() async throws {
        let (alice, bob) = try await connectedPair()
        alice.model.requestCallVideo()
        await settle([alice, bob])
        XCTAssertEqual(alice.model.call?.videoRequest, .toThem)
        XCTAssertEqual(bob.model.call?.videoRequest, .fromThem)
        XCTAssertTrue(try media(alice).updatesMade.isEmpty, "Nothing is sent until they say yes: no camera is shared yet")
        XCTAssertFalse(alice.model.call?.isVideo ?? true)

        bob.model.respondToCallVideo(accept: true)
        await settle([alice, bob])
        XCTAssertEqual(try media(alice).updatesMade.last?.addVideo, true)
        XCTAssertEqual(try media(bob).updatesAccepted.last?.addVideo, true, "Bob sends his camera back")
        XCTAssertEqual(alice.model.call?.isVideo, true)
        XCTAssertEqual(bob.model.call?.isVideo, true)
        XCTAssertNil(alice.model.call?.videoRequest)
        XCTAssertNil(bob.model.call?.videoRequest)
    }

    func testSayingNoToVideoLeavesTheCallAsItWas() async throws {
        let (alice, bob) = try await connectedPair()
        alice.model.requestCallVideo()
        await settle([alice, bob])
        bob.model.respondToCallVideo(accept: false)
        await settle([alice, bob])
        XCTAssertEqual(alice.model.call?.videoDeclined, true)
        XCTAssertNil(alice.model.call?.videoRequest)
        XCTAssertFalse(alice.model.call?.isVideo ?? true)
        XCTAssertTrue(try media(alice).updatesMade.isEmpty)
        XCTAssertFalse(try media(bob).sendsVideo)
    }

    func testTappingVideoAgainTakesTheRequestBack() async throws {
        let (alice, bob) = try await connectedPair()
        alice.model.requestCallVideo()
        await settle([alice, bob])
        XCTAssertEqual(bob.model.call?.videoRequest, .fromThem)
        alice.model.requestCallVideo()
        await settle([alice, bob])
        XCTAssertNil(alice.model.call?.videoRequest, "The one who asked is no longer waiting")
        XCTAssertNil(bob.model.call?.videoRequest, "The question is gone from the other phone")
        XCTAssertFalse(bob.model.call?.videoDeclined ?? true, "It is not a refusal")
        XCTAssertFalse(alice.model.call?.isVideo ?? true)
        XCTAssertTrue(try media(alice).updatesMade.isEmpty)
        // And it can be asked again afterwards.
        alice.model.requestCallVideo()
        await settle([alice, bob])
        XCTAssertEqual(bob.model.call?.videoRequest, .fromThem)
    }

    func testBothAskingForVideoAtOnceIsAgreedWithoutAskingAgain() async throws {
        let (alice, bob) = try await connectedPair()
        alice.model.requestCallVideo()
        bob.model.requestCallVideo()
        await settle([alice, bob]); await settle([alice, bob])
        XCTAssertEqual(alice.model.call?.isVideo, true)
        XCTAssertEqual(bob.model.call?.isVideo, true)
        let offers = try media(alice).updatesMade.filter(\.addVideo).count + (try media(bob).updatesMade.filter(\.addVideo).count)
        XCTAssertEqual(offers, 1, "Only one of them makes the offer")
    }

    func testAnUnrequestedVideoAnswerIsIgnored() async throws {
        let (alice, bob) = try await connectedPair()
        // Bob says yes to a request Alice never made.
        var payload = Payload(kind: .callState, call: CallSignal(id: UUID().uuidString, ask: .accept))
        bob.messenger.waiting = []
        alice.messenger.waiting = [Incoming(from: bob.id, payload: payload)]
        await alice.model.checkInbox()
        XCTAssertTrue(try media(alice).updatesMade.isEmpty)
        XCTAssertFalse(alice.model.call?.isVideo ?? true)
    }

    // MARK: Validation

    func testNewCallMessagesAreCheckedStrictly() {
        let id = UUID().uuidString, group = "group-\(UUID().uuidString)"
        let sdp = "v=0 ok"
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, sdp: sdp), kind: .callUpdate))
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, sdp: sdp), kind: .callUpdateAnswer))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: "hello"), kind: .callUpdate))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id), kind: .callUpdate))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: "v=0" + String(repeating: "x", count: 20_000)), kind: .callUpdate))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: sdp, key: Data(repeating: 1, count: 32)), kind: .callUpdate)?.key, "An update never carries a key")
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, camera: false), kind: .callState))
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, ask: .ask), kind: .callState))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id), kind: .callState), "A state notice has to say something")
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, camera: true, muted: true, ask: .accept), kind: .callEnd)?.camera, "Fields that don't belong are dropped")
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, video: true, group: group), kind: .callInvite))
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, video: true), kind: .callInvite), "An invitation names its group")
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, group: "bad group!"), kind: .callJoin), "Only a plain identifier")
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, group: String(repeating: "a", count: 200)), kind: .callPresent))
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, group: group), kind: .callJoin))
        XCTAssertNotNil(Clean.callSignal(CallSignal(id: id, group: group), kind: .callPresent))
        XCTAssertEqual(Clean.callSignal(CallSignal(id: id, sdp: sdp, video: true, key: Data(repeating: 1, count: 32), group: group), kind: .callOffer)?.group, group)
        XCTAssertNil(Clean.callSignal(CallSignal(id: id, sdp: sdp, video: true, key: Data(repeating: 1, count: 32), group: "no way!"), kind: .callOffer))
        XCTAssertEqual(Clean.callSignal(CallSignal(id: id, reason: .hangup, group: group), kind: .callEnd)?.group, group)
    }

    // MARK: Group calls

    /// Alice makes a group with Bob and Carol, who are not contacts of each other.
    private func trio(limits: CallManager.Limits? = nil) async throws -> (alice: Phone, bob: Phone, carol: Phone, group: String) {
        let alice = phone("Alice", limits: limits), bob = phone("Bob", limits: limits), carol = phone("Carol", limits: limits)
        try await befriend(alice, bob)
        try await befriend(alice, carol)
        func contact(_ other: Phone) throws -> Contact { try XCTUnwrap(alice.model.chats.compactMap(\.contact).first { $0.accountID == other.id }) }
        let chatID = alice.model.createGroup(name: "Book club", members: [try contact(bob), try contact(carol)])
        await settle([alice, bob, carol])
        for joiner in [bob, carol] {
            joiner.model.accept(try XCTUnwrap(joiner.model.requests.first { $0.groupState != nil }))
            await settle([alice, bob, carol])
        }
        return (alice, bob, carol, try XCTUnwrap(alice.model.chat(chatID)?.groupID))
    }

    private func everyone(_ phones: [Phone]) async { await settle(phones, rounds: 10); try? await Task.sleep(for: .milliseconds(300)); await settle(phones, rounds: 10) }

    func testAGroupCallRingsEveryoneAndConnectsEachPairWithItsOwnKey() async throws {
        let (alice, bob, carol, group) = try await trio()
        let screens = [alice, bob, carol].map { phone -> NoCallPlatform in
            let platform = NoCallPlatform(); phone.model.callManager.platform = platform; return platform
        }
        try await alice.model.callManager.startGroup(group, video: false)
        XCTAssertEqual(alice.model.call?.isGroup, true)
        XCTAssertEqual(alice.model.call?.name, "Book club")
        XCTAssertEqual(alice.model.call?.participants.map(\.state), [.ringing, .ringing])
        await settle([alice, bob, carol])
        for phone in [bob, carol] {
            XCTAssertEqual(phone.model.call?.phase, .incoming)
            XCTAssertEqual(phone.model.call?.name, "Book club")
            XCTAssertEqual(phone.model.call?.isGroup, true)
            XCTAssertEqual(phone.model.call?.invitedBy, "Alice")
        }
        XCTAssertEqual(screens[1].incoming.count, 1)
        XCTAssertEqual(screens[2].incoming.count, 1)

        bob.model.answerCall()
        await everyone([alice, bob, carol])
        XCTAssertEqual(alice.model.call?.phase, .connected, "The caller is connected once the first person is")
        XCTAssertEqual(bob.model.call?.phase, .connected)
        XCTAssertEqual(carol.model.call?.phase, .incoming, "Carol has not answered yet")
        let states = alice.model.call?.participants.map(\.state) ?? []
        XCTAssertEqual(states.filter { $0 == .connected }.count, 1)
        XCTAssertEqual(states.filter { $0 == .ringing }.count, 1)

        carol.model.answerCall()
        await everyone([alice, bob, carol])
        for phone in [alice, bob, carol] {
            XCTAssertEqual(phone.model.call?.phase, .connected)
            XCTAssertEqual(phone.model.callManager.legMedia.count, 2, "One connection to each of the other two")
            XCTAssertEqual(phone.model.call?.participants.filter { $0.state == .connected }.count, 2)
        }
        // Each pair shares a key of its own, and the pairs' keys differ.
        let ab = try media(alice, with: bob), ba = try media(bob, with: alice)
        let ac = try media(alice, with: carol), ca = try media(carol, with: alice)
        let bc = try media(bob, with: carol), cb = try media(carol, with: bob)
        XCTAssertEqual(ab.key, ba.key); XCTAssertEqual(ac.key, ca.key); XCTAssertEqual(bc.key, cb.key)
        XCTAssertEqual(Set([ab.key!, ac.key!, bc.key!]).count, 3, "Every pair has a different key")
        XCTAssertEqual(screens.map(\.connected.count), [1, 1, 1], "One call on each phone's system screen")
    }

    func testTheLowerAccountOffersToTheHigherInEveryPair() async throws {
        let (alice, bob, carol, group) = try await trio()
        try await alice.model.callManager.startGroup(group, video: false)
        await settle([alice, bob, carol]); bob.model.answerCall(); carol.model.answerCall()
        await everyone([alice, bob, carol])
        var offerers: [(from: String, to: String)] = []
        for phone in [alice, bob, carol] {
            for sent in phone.messenger.sent where sent.payload.kind == .callOffer { offerers.append((phone.id, sent.to)) }
        }
        XCTAssertEqual(offerers.count, 3, "One offer per pair, never two")
        for pair in offerers { XCTAssertLessThan(pair.from, pair.to) }
    }

    func testSomeoneLeavingEndsOnlyTheirPartAndTheLastToLeaveEndsTheCall() async throws {
        let (alice, bob, carol, group) = try await trio()
        try await alice.model.callManager.startGroup(group, video: false)
        await settle([alice, bob, carol]); bob.model.answerCall(); carol.model.answerCall()
        await everyone([alice, bob, carol])

        bob.model.endCall()
        await everyone([alice, bob, carol])
        XCTAssertNil(bob.model.call)
        XCTAssertEqual(alice.model.call?.phase, .connected, "The others go on")
        XCTAssertEqual(carol.model.call?.phase, .connected)
        XCTAssertEqual(alice.model.callManager.legMedia.count, 1)
        XCTAssertEqual(carol.model.callManager.legMedia.count, 1)

        alice.model.endCall()
        await everyone([alice, bob, carol])
        XCTAssertNil(alice.model.call)
        XCTAssertNil(carol.model.call, "Nobody is left, so it ends")
    }

    func testDecliningAGroupCallOnlyTellsWhoRang() async throws {
        let (alice, bob, carol, group) = try await trio()
        try await alice.model.callManager.startGroup(group, video: false)
        await settle([alice, bob, carol])
        bob.messenger.sent = []
        bob.model.endCall()
        await everyone([alice, bob, carol])
        XCTAssertNil(bob.model.call)
        XCTAssertEqual(bob.messenger.sent.map(\.to), [alice.id], "Only Alice is told")
        XCTAssertEqual(bob.model.calls.first?.direction, .missed)
        XCTAssertEqual(alice.model.call?.participants.map(\.name), ["Carol"], "Alice's call goes on, ringing Carol")
        carol.model.answerCall()
        await everyone([alice, bob, carol])
        XCTAssertEqual(alice.model.call?.phase, .connected)
    }

    func testTheCallerGivingUpStopsTheRingingEverywhere() async throws {
        let (alice, bob, carol, group) = try await trio()
        try await alice.model.callManager.startGroup(group, video: false)
        await settle([alice, bob, carol])
        alice.model.endCall()
        await everyone([alice, bob, carol])
        XCTAssertNil(alice.model.call)
        XCTAssertNil(bob.model.call)
        XCTAssertNil(carol.model.call)
        XCTAssertEqual(bob.model.calls.first?.direction, .missed)
    }

    func testAGroupCallHoldsOnlyAsManyAsTheLimit() async throws {
        var limits = CallManager.Limits(); limits.maxGroup = 2
        let (alice, bob, carol, group) = try await trio(limits: limits)
        try await alice.model.callManager.startGroup(group, video: false)
        await settle([alice, bob, carol]); bob.model.answerCall()
        await everyone([alice, bob, carol])
        carol.model.answerCall()
        await everyone([alice, bob, carol])
        XCTAssertNil(carol.model.call, "The call was full")
        XCTAssertEqual(alice.model.callManager.legMedia.count, 1)
        XCTAssertEqual(alice.model.call?.phase, .connected, "And it was not disturbed")
    }

    func testOnlyMembersOfTheGroupCanJoinOrRingIt() async throws {
        let (alice, bob, carol, group) = try await trio()
        let stranger = phone("Eve")
        try await befriend(alice, stranger)
        try await alice.model.callManager.startGroup(group, video: false)
        await settle([alice, bob, carol, stranger]); bob.model.answerCall()
        await everyone([alice, bob, carol, stranger])
        // Eve is not in the group: her join and her offer are ignored.
        let callID = try XCTUnwrap(self.callID(of: alice))
        for kind in [Payload.Kind.callJoin, .callPresent] {
            var payload = Payload(kind: kind, call: CallSignal(id: callID, group: group))
            payload.at = Date().timeIntervalSince1970
            alice.messenger.waiting = [Incoming(from: stranger.id, payload: payload)]
            await alice.model.checkInbox()
        }
        XCTAssertEqual(alice.model.callManager.legMedia.count, 1, "Only Bob")
        // And an invitation from someone who is not in the group does not ring.
        var invite = Payload(kind: .callInvite, call: CallSignal(id: UUID().uuidString, video: false, group: group))
        invite.at = Date().timeIntervalSince1970
        let dave = phone("Dave")
        dave.model.callManager.platform = NoCallPlatform()
        let ringing = platform(dave)
        dave.messenger.waiting = [Incoming(from: stranger.id, payload: invite)]
        await dave.model.checkInbox()
        XCTAssertNil(dave.model.call)
        XCTAssertTrue(ringing.incoming.isEmpty)
    }

    private func callID(of phone: Phone) -> String? {
        phone.messenger.sent.first { $0.payload.kind == .callInvite }?.payload.call?.id
    }

    private func platform(_ phone: Phone) -> NoCallPlatform {
        let platform = NoCallPlatform()
        phone.model.callManager.platform = platform
        return platform
    }

    func testAMissedGroupCallCanBeJoinedForAWhile() async throws {
        var limits = CallManager.Limits(); limits.ring = 1.2; limits.joinWait = 3
        let (alice, bob, carol, group) = try await trio(limits: limits)
        try await alice.model.callManager.startGroup(group, video: false)
        await settle([alice, bob, carol]); bob.model.answerCall()
        await everyone([alice, bob, carol])
        // Carol let it ring and missed it, but the call is still going.
        try await Task.sleep(for: .milliseconds(1100))
        XCTAssertNil(carol.model.call)
        XCTAssertNotNil(carol.model.callManager.joinableCall(in: group))
        carol.model.joinGroupCall(group)
        await everyone([alice, bob, carol])
        XCTAssertEqual(carol.model.call?.phase, .connected)
        XCTAssertEqual(carol.model.callManager.legMedia.count, 2)
        XCTAssertEqual(alice.model.callManager.legMedia.count, 2)
        XCTAssertNil(carol.model.callManager.joinableCall(in: group), "Joined, so nothing left to join")
    }

    func testJoiningACallThatHasEndedGivesUpQuietly() async throws {
        var limits = CallManager.Limits(); limits.ring = 0.3; limits.joinWait = 0.6
        let (alice, bob, carol, group) = try await trio(limits: limits)
        try await alice.model.callManager.startGroup(group, video: false)
        await settle([alice, bob, carol])
        alice.model.endCall()
        await everyone([alice, bob, carol])
        // Bob still has the invitation on record; the call is over.
        bob.model.callManager.preview(nil)
        XCTAssertNotNil(bob.model.callManager.joinableCall(in: group) ?? bob.model.callManager.joinable[group])
        bob.model.joinGroupCall(group)
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertNil(bob.model.call, "Nobody answered, so the attempt ended by itself")
    }

    func testGroupCallsToAGroupYouAreNotInOrAloneAreRefused() async throws {
        let alice = phone("Alice")
        do { try await alice.model.callManager.startGroup("group-unknown-1234", video: false); XCTFail("No such group") }
        catch { XCTAssertEqual(error as? CallStartError, .notInGroup) }
    }

    func testAGroupCallEndingIsRecordedWithTheGroup() async throws {
        let (alice, bob, carol, group) = try await trio()
        try await alice.model.callManager.startGroup(group, video: false)
        await settle([alice, bob, carol]); bob.model.answerCall()
        await everyone([alice, bob, carol])
        alice.model.endCall()
        await everyone([alice, bob, carol])
        let record = try XCTUnwrap(alice.model.calls.first)
        XCTAssertEqual(record.groupID, group)
        XCTAssertEqual(record.name, "Book club")
        XCTAssertNil(record.accountID)
        XCTAssertEqual(record.direction, .outgoing)
    }
}
