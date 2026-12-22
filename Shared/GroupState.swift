import CryptoKit
import Foundation

// A group lives only on its members' phones. The server holds no record of it: members keep their own copy of
// the group's state and tell each other about changes through the sealed one-to-one channel.
// Everything that decides who may change what is in this file, as pure rules every phone applies the same way.

enum GroupRole: String, Codable, Equatable, Hashable {
    case member, admin
}

/// Who may do something in a group: every member, or only admins.
enum GroupWho: String, Codable, Equatable, Hashable {
    case members, admins
}

struct GroupPerson: Codable, Equatable, Hashable {
    var accountID: String
    /// The name this person chose for themselves, never a handle (so members can't look each other up by it).
    var name: String
    var role: GroupRole
    /// What lets other members send to them sealed, without signing in.
    var deliveryKey: Data?
}

struct GroupPermissions: Codable, Equatable, Hashable {
    /// Who may add people. Admins can always.
    var addMembers: GroupWho = .members
    /// Who may change the name, the picture and the disappearing-messages timer. Admins can always.
    var editInfo: GroupWho = .members
}

/// Everything about a group that members must agree on. `version` goes up by one with every change.
struct GroupState: Codable, Equatable, Hashable {
    static let maxMembers = 100
    static let maxTitle = 80

    var id: String
    var version: Int
    var title: String
    /// In the order people joined: the first member left is the next admin if the last admin leaves.
    var members: [GroupPerson]
    /// Disappearing messages for the whole group, in seconds. Nil is off.
    var timer: Double?
    var permissions: GroupPermissions = GroupPermissions()
    /// A fingerprint of the group's picture, if it has one. The picture itself travels with the change, not in the state.
    var photo: String?

    /// What the fingerprint of a picture is: the same on every phone.
    static func photoHash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func member(_ accountID: String) -> GroupPerson? { members.first { $0.accountID == accountID } }
    func isAdmin(_ accountID: String) -> Bool { member(accountID)?.role == .admin }
    func contains(_ accountID: String) -> Bool { member(accountID) != nil }

    /// A fingerprint of the state, the same on every phone. When two changes are made at once, the higher one wins.
    var hash: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: (try? encoder.encode(self)) ?? Data()))
    }

    /// The short form carried by every group message, so a phone can tell it is out of step.
    var reference: GroupRef { GroupRef(id: id, version: version, hash: hash.prefix(8).map { String(format: "%02x", $0) }.joined()) }
}

/// What a group message says about the sender's copy of the group.
struct GroupRef: Codable, Equatable, Hashable {
    var id: String
    var version: Int
    var hash: String?
}

// MARK: - Making a change

/// The ways a group is changed. Each makes the next version of the state; whether it is allowed is `GroupRules`.
extension GroupState {
    private func next(_ change: (inout GroupState) -> Void) -> GroupState {
        var state = self
        change(&state)
        state.version = version + 1
        return state
    }

    func adding(_ person: GroupPerson) -> GroupState {
        next { $0.members.append(GroupPerson(accountID: person.accountID, name: person.name, role: .member,
                                              deliveryKey: person.deliveryKey)) }
    }

    /// Takes a person out, because an admin removed them or they left. If that leaves no admin, the member who
    /// has been in longest becomes one, so a group is never without one.
    func removing(_ accountID: String) -> GroupState {
        next { state in
            state.members.removeAll { $0.accountID == accountID }
            if !state.members.isEmpty, !state.members.contains(where: { $0.role == .admin }) {
                state.members[0].role = .admin
            }
        }
    }

    func setting(role: GroupRole, for accountID: String) -> GroupState {
        next { state in
            guard let index = state.members.firstIndex(where: { $0.accountID == accountID }) else { return }
            state.members[index].role = role
        }
    }

    func renaming(_ title: String) -> GroupState { next { $0.title = title } }
    func settingTimer(_ seconds: Double?) -> GroupState { next { $0.timer = seconds } }
    func settingPhoto(_ hash: String?) -> GroupState { next { $0.photo = hash } }
    func setting(_ permissions: GroupPermissions) -> GroupState { next { $0.permissions = permissions } }

    /// A member's own name or delivery key changed.
    func refreshing(_ accountID: String, name: String?, deliveryKey: Data?) -> GroupState {
        next { state in
            guard let index = state.members.firstIndex(where: { $0.accountID == accountID }) else { return }
            if let name { state.members[index].name = name }
            if let deliveryKey { state.members[index].deliveryKey = deliveryKey }
        }
    }
}

// MARK: - The rules

enum GroupViolation: Error, Equatable {
    case differentGroup
    case notTheNextVersion
    case actorIsNotAMember
    case notAllowedToEditInfo
    case notAllowedToAdd
    case notAllowedToRemove
    case notAllowedToChangeRoles
    case notAllowedToChangePermissions
    case newMemberMustBeAMember
    case notAllowedToChangeSomeoneElse
    case tooManyMembers
    case noAdminLeft
    case badTitle
    case duplicateMember
}

enum GroupRules {
    /// Whether `actor` may turn `old` into `new`. Every phone asks this of every change, so a member who is not
    /// allowed to do something can't get it accepted, however it is sent.
    static func check(old: GroupState, new: GroupState, actor: String) -> GroupViolation? {
        guard new.id == old.id else { return .differentGroup }
        guard new.version == old.version + 1 else { return .notTheNextVersion }
        guard let who = old.member(actor) else { return .actorIsNotAMember }
        let admin = who.role == .admin

        guard (1...GroupState.maxTitle).contains(new.title.count) else { return .badTitle }
        guard new.members.count <= GroupState.maxMembers else { return .tooManyMembers }
        guard Set(new.members.map(\.accountID)).count == new.members.count else { return .duplicateMember }

        if new.title != old.title || new.timer != old.timer || new.photo != old.photo {
            guard admin || old.permissions.editInfo == .members else { return .notAllowedToEditInfo }
        }
        if new.permissions != old.permissions, !admin { return .notAllowedToChangePermissions }

        let oldIDs = Set(old.members.map(\.accountID)), newIDs = Set(new.members.map(\.accountID))
        let added = newIDs.subtracting(oldIDs), removed = oldIDs.subtracting(newIDs)

        if !added.isEmpty {
            guard admin || old.permissions.addMembers == .members else { return .notAllowedToAdd }
            // Nobody can add someone as an admin. Promotion is its own step, by an admin.
            if new.members.contains(where: { added.contains($0.accountID) && $0.role != .member }) { return .newMemberMustBeAMember }
        }
        for id in removed where id != actor && !admin { return .notAllowedToRemove }

        for person in new.members {
            guard let before = old.member(person.accountID) else { continue }
            if before.role != person.role, !admin { return .notAllowedToChangeRoles }
            // Your own name and delivery key are yours to update; nobody else's.
            if (before.name != person.name || before.deliveryKey != person.deliveryKey), person.accountID != actor {
                return .notAllowedToChangeSomeoneElse
            }
        }
        if !new.members.isEmpty, !new.members.contains(where: { $0.role == .admin }) { return .noAdminLeft }
        // The order people joined in is part of the state: only the end may change.
        let kept = old.members.map(\.accountID).filter(newIDs.contains)
        if Array(new.members.map(\.accountID).prefix(kept.count)) != kept { return .notAllowedToChangeSomeoneElse }
        return nil
    }

    /// Of two valid changes made at the same time, every phone picks the same one: the higher fingerprint.
    static func wins(_ candidate: GroupState, over current: GroupState) -> Bool {
        candidate.hash.lexicographicallyPrecedes(current.hash) == false && candidate.hash != current.hash
    }
}
