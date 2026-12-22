import XCTest
@testable import WireDogMessenger

/// The rules every phone applies to every change to a group.
final class GroupRulesTests: XCTestCase {
    private let alice = UUID().uuidString.lowercased()   // the creator, an admin
    private let bob = UUID().uuidString.lowercased()
    private let carol = UUID().uuidString.lowercased()
    private let dave = UUID().uuidString.lowercased()
    private let outsider = UUID().uuidString.lowercased()

    private func person(_ id: String, _ name: String, _ role: GroupRole = .member) -> GroupPerson {
        GroupPerson(accountID: id, name: name, role: role, deliveryKey: Data(repeating: 1, count: 16))
    }

    private var group: GroupState {
        GroupState(id: UUID().uuidString, version: 1, title: "Book club",
                   members: [person(alice, "Alice", .admin), person(bob, "Bob"), person(carol, "Carol")], timer: nil)
    }

    private func allowed(_ new: GroupState, from old: GroupState, by actor: String) {
        XCTAssertNil(GroupRules.check(old: old, new: new, actor: actor))
    }

    private func refused(_ new: GroupState, from old: GroupState, by actor: String, _ why: GroupViolation) {
        XCTAssertEqual(GroupRules.check(old: old, new: new, actor: actor), why)
    }

    // MARK: Basics

    func testOnlyTheNextVersionOfTheSameGroupFromAMember() {
        let old = group
        allowed(old.renaming("New name"), from: old, by: bob)
        var skipped = old.renaming("x"); skipped.version = 5
        refused(skipped, from: old, by: alice, .notTheNextVersion)
        var same = old.renaming("x"); same.version = old.version
        refused(same, from: old, by: alice, .notTheNextVersion)
        var other = old.renaming("x"); other.id = UUID().uuidString
        refused(other, from: old, by: alice, .differentGroup)
        refused(old.renaming("x"), from: old, by: outsider, .actorIsNotAMember)
    }

    func testTitlesAreOneToEightyCharacters() {
        let old = group
        refused(old.renaming(""), from: old, by: alice, .badTitle)
        refused(old.renaming(String(repeating: "x", count: 81)), from: old, by: alice, .badTitle)
        allowed(old.renaming(String(repeating: "x", count: 80)), from: old, by: alice)
    }

    // MARK: Group roles

    func testByDefaultAnyMemberCanAddPeopleAndEditTheNameAndTimer() {
        let old = group
        allowed(old.adding(person(dave, "Dave")), from: old, by: bob)
        allowed(old.renaming("Renamed"), from: old, by: carol)
        allowed(old.settingTimer(3_600), from: old, by: bob)
    }

    func testAnAdminCanRestrictAddingAndEditingToAdmins() {
        var old = group
        old.permissions = GroupPermissions(addMembers: .admins, editInfo: .admins)
        refused(old.adding(person(dave, "Dave")), from: old, by: bob, .notAllowedToAdd)
        refused(old.renaming("x"), from: old, by: bob, .notAllowedToEditInfo)
        refused(old.settingTimer(60), from: old, by: bob, .notAllowedToEditInfo)
        allowed(old.adding(person(dave, "Dave")), from: old, by: alice)
        allowed(old.renaming("x"), from: old, by: alice)
    }

    func testOnlyAdminsChangePermissions() {
        let old = group
        let locked = old.setting(GroupPermissions(addMembers: .admins, editInfo: .admins))
        refused(locked, from: old, by: bob, .notAllowedToChangePermissions)
        allowed(locked, from: old, by: alice)
    }

    func testOnlyAdminsRemoveOthersAndAnyoneCanLeave() {
        let old = group
        refused(old.removing(carol), from: old, by: bob, .notAllowedToRemove)
        allowed(old.removing(carol), from: old, by: alice)
        allowed(old.removing(bob), from: old, by: bob)
    }

    func testOnlyAdminsChangeRoles() {
        let old = group
        refused(old.setting(role: .admin, for: bob), from: old, by: carol, .notAllowedToChangeRoles)
        refused(old.setting(role: .admin, for: carol), from: old, by: carol, .notAllowedToChangeRoles)
        allowed(old.setting(role: .admin, for: bob), from: old, by: alice)
    }

    func testNobodyCanAddSomeoneAsAnAdmin() {
        let old = group
        var sneaky = old.adding(person(dave, "Dave"))
        sneaky.members[sneaky.members.count - 1].role = .admin
        refused(sneaky, from: old, by: alice, .newMemberMustBeAMember)
    }

    func testTheLastAdminLeavingHandsItToTheLongestMember() {
        var old = group
        old.members = [person(alice, "Alice", .admin), person(bob, "Bob"), person(carol, "Carol")]
        let after = old.removing(alice)
        XCTAssertEqual(after.members.first?.accountID, bob)
        XCTAssertEqual(after.members.first?.role, .admin, "The group is never left without an admin")
        allowed(after, from: old, by: alice)
        // An update that leaves no admin is refused.
        var bad = old.removing(alice)
        bad.members[0].role = .member
        refused(bad, from: old, by: alice, .noAdminLeft)
        // Someone who is not the last admin just leaves.
        XCTAssertEqual(old.removing(bob).members.map(\.accountID), [alice, carol])
    }

    func testAnAdminCanBeDemotedOrRemovedByAnotherAdmin() {
        var old = group
        old.members[1].role = .admin
        allowed(old.setting(role: .member, for: bob), from: old, by: alice)
        allowed(old.removing(bob), from: old, by: alice)
    }

    // MARK: Cheating

    func testNobodyCanChangeAnotherMembersNameOrKey() {
        let old = group
        var renamed = old.refreshing(bob, name: "Not Bob", deliveryKey: nil)
        refused(renamed, from: old, by: carol, .notAllowedToChangeSomeoneElse)
        renamed = old.refreshing(bob, name: "Robert", deliveryKey: Data(repeating: 9, count: 16))
        allowed(renamed, from: old, by: bob)
        refused(renamed, from: old, by: alice, .notAllowedToChangeSomeoneElse)
    }

    func testTheOrderPeopleJoinedInCannotBeRearranged() {
        let old = group
        var shuffled = old.renaming("x")
        shuffled.members = [shuffled.members[1], shuffled.members[0], shuffled.members[2]]
        refused(shuffled, from: old, by: alice, .notAllowedToChangeSomeoneElse)
    }

    func testAGroupHoldsAtMostOneHundred() {
        var old = group
        old.members = (0..<99).map { person($0 == 0 ? alice : UUID().uuidString.lowercased(), "P\($0)", $0 == 0 ? .admin : .member) }
        allowed(old.adding(person(dave, "Dave")), from: old, by: alice)
        var full = old
        full.members.append(person(bob, "Bob"))
        let over = full.adding(person(dave, "Dave"))
        XCTAssertEqual(over.members.count, 101)
        refused(over, from: full, by: alice, .tooManyMembers)
    }

    func testTheSamePersonCannotBeInTwice() {
        let old = group
        var twice = old.adding(person(dave, "Dave"))
        twice.members.append(person(dave, "Dave again"))
        refused(twice, from: old, by: alice, .duplicateMember)
    }

    // MARK: Fingerprints and concurrent changes

    func testTheFingerprintIsTheSameEverywhereAndChangesWithTheState() {
        let one = group
        XCTAssertEqual(one.hash, one.hash)
        XCTAssertNotEqual(one.hash, one.renaming("x").hash)
        XCTAssertEqual(one.hash.count, 32)
        XCTAssertEqual(one.reference.version, 1)
        XCTAssertEqual(one.reference.hash?.count, 16)
    }

    func testOfTwoChangesAtTheSameTimeEveryPhonePicksTheSameOne() {
        let old = group
        let a = old.renaming("Alpha"), b = old.renaming("Beta")
        XCTAssertNotEqual(GroupRules.wins(a, over: b), GroupRules.wins(b, over: a))
        XCTAssertFalse(GroupRules.wins(a, over: a))
    }
}

/// What reaches a phone from outside is cleaned and checked before it is used.
final class GroupInputTests: XCTestCase {
    private let id = UUID().uuidString.lowercased()
    private func state(_ members: [GroupPerson], title: String = "Friends") -> GroupState {
        GroupState(id: UUID().uuidString, version: 1, title: title, members: members, timer: nil)
    }
    private func person(_ name: String = "Sam") -> GroupPerson {
        GroupPerson(accountID: UUID().uuidString.lowercased(), name: name, role: .admin, deliveryKey: nil)
    }

    func testAGoodGroupPasses() {
        let good = state([person()])
        XCTAssertEqual(Clean.groupState(good), good)
    }

    func testNamesAndTitlesAreCleaned() {
        let cleaned = Clean.groupState(state([person("\u{202E}Mo\u{200B}m")], title: "Book\u{0}\u{202E} club"))
        XCTAssertEqual(cleaned?.title, "Book club")
        XCTAssertEqual(cleaned?.members.first?.name, "Mom")
        XCTAssertEqual(Clean.groupState(state([person("\u{200B}")]))?.members.first?.name, "Someone")
    }

    func testBadGroupsAreRefused() {
        XCTAssertNil(Clean.groupState(nil))
        XCTAssertNil(Clean.groupState(state([])), "No members")
        XCTAssertNil(Clean.groupState(state([person()], title: "")))
        XCTAssertNil(Clean.groupState(state([person()], title: String(repeating: "t", count: 500))))
        XCTAssertNil(Clean.groupState(state((0..<101).map { _ in person() })), "Over the size limit")
        var badID = state([person()]); badID.id = "../../x"
        XCTAssertNil(Clean.groupState(badID))
        var farFuture = state([person()]); farFuture.version = 99_999_999
        XCTAssertNil(Clean.groupState(farFuture))
        let twin = person()
        XCTAssertNil(Clean.groupState(state([twin, twin])), "The same account twice")
        var notAnAccount = person(); notAnAccount.accountID = "not-an-account"
        XCTAssertNil(Clean.groupState(state([notAnAccount])))
    }

    func testTimersAndKeysAreMadeSane() {
        var odd = state([person()])
        odd.members[0].deliveryKey = Data(repeating: 1, count: 3)
        odd.timer = .infinity
        let cleaned = Clean.groupState(odd)
        XCTAssertNil(cleaned?.members[0].deliveryKey)
        XCTAssertNil(cleaned?.timer)
        odd.timer = 1e12
        XCTAssertEqual(Clean.groupState(odd)?.timer, 365 * 86_400)
        odd.timer = 0.2
        XCTAssertNil(Clean.groupState(odd)?.timer)
    }

    func testAMessageCarriesAGroupReferenceOnlyIfItIsWellFormed() {
        let state = state([person()])
        var payload = Payload(kind: .text, text: "hi", id: UUID().uuidString)
        payload.group = state.reference
        XCTAssertEqual(Clean.payload(payload).group, state.reference)
        payload.group = GroupRef(id: "nope", version: 1, hash: nil)
        XCTAssertNil(Clean.payload(payload).group)
        payload.group = GroupRef(id: state.id, version: 1, hash: "zz<script>")
        XCTAssertNil(Clean.payload(payload).group?.hash)
        var withState = Payload(kind: .groupInvite)
        withState.state = state
        XCTAssertEqual(Clean.payload(withState).state, state)
        withState.state?.members = []
        XCTAssertNil(Clean.payload(withState).state)
    }
}
