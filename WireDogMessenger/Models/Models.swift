import Foundation

/// How long messages in a chat last. No length means they stay.
struct DisappearingTimer: Hashable, Identifiable {
    var seconds: TimeInterval?

    static let off = DisappearingTimer(seconds: nil)
    static let seconds30 = DisappearingTimer(seconds: 30)
    static let minutes5 = DisappearingTimer(seconds: 5 * 60)
    static let hour = DisappearingTimer(seconds: 60 * 60)
    static let hours8 = DisappearingTimer(seconds: 8 * 60 * 60)
    static let day = DisappearingTimer(seconds: 24 * 60 * 60)
    static let week = DisappearingTimer(seconds: 7 * 24 * 60 * 60)
    /// A month is 30 days.
    static let month = DisappearingTimer(seconds: 30 * 24 * 60 * 60)

    /// The ready-made choices, shortest first.
    static let presets: [DisappearingTimer] = [.seconds30, .minutes5, .hour, .hours8, .day, .week, .month]

    /// The longest a custom time can be: a year.
    static let longest: TimeInterval = 365 * 24 * 60 * 60

    /// Nil, zero and anything under a second mean off. Anything longer than a year is a year.
    init(seconds: TimeInterval?) {
        guard let seconds, seconds >= 1 else {
            self.seconds = nil
            return
        }
        self.seconds = min(seconds.rounded(), Self.longest)
    }

    var id: String { stored }
    var isOff: Bool { seconds == nil }
    /// Neither off nor one of the ready-made choices.
    var isCustom: Bool { !isOff && !Self.presets.contains(self) }

    /// "30 seconds", "8 hours", "1 month", "3 days".
    var label: String {
        guard let seconds else { return "off" }
        if self == .month { return "1 month" }
        let length = Int(seconds)
        for (size, unit) in [(604_800, "week"), (86_400, "day"), (3_600, "hour"), (60, "minute"), (1, "second")]
        where length % size == 0 {
            let count = length / size
            return "\(count) \(unit)\(count == 1 ? "" : "s")"
        }
        return "\(length) seconds"
    }

    var title: String { isOff ? "Off" : label }

    /// How it is saved: "off", or the length in seconds.
    var stored: String { seconds.map { String(Int($0)) } ?? "off" }

    /// Reads what `stored` wrote, and the names older versions used.
    init(stored: String?) {
        switch stored {
        case nil, "off": self.init(seconds: nil)
        case "seconds30": self.init(seconds: 30)
        case "minutes5": self.init(seconds: 300)
        case "hour": self.init(seconds: 3_600)
        case "day": self.init(seconds: 86_400)
        case "week": self.init(seconds: 604_800)
        case let text?: self.init(seconds: TimeInterval(text))
        }
    }
}

enum MessageStatus: String, CaseIterable, Codable {
    /// On its way to the server. Shown as a clock.
    case sending
    /// The server has it: one check.
    case sent
    /// It reached the other person's phone: two checks.
    case delivered
    /// They have seen it: two filled checks.
    case read
    /// The message could not be sent.
    case failed

    var label: String {
        switch self {
        case .sending: return "Sending"
        case .failed: return "Not sent"
        default: return rawValue.capitalized
        }
    }

    /// Statuses only move forward. A late "delivered" never undoes "read".
    var rank: Int {
        switch self {
        case .failed, .sending: return 0
        case .sent: return 1
        case .delivered: return 2
        case .read: return 3
        }
    }

    func advanced(to other: MessageStatus) -> MessageStatus { other.rank > rank ? other : self }
}

struct Contact: Identifiable, Hashable {
    var id = UUID()
    /// The account behind this person, once messages are real.
    var accountID: String? = nil
    var name: String
    /// Private label that never leaves this device.
    var nickname: String = ""
    var tone: AvatarTone
    var age: AccountAge = .overAYear
    /// When this phone first saw the encryption key it holds for this person, or last accepted a new one.
    var keySince: Date? = Date()
    var verified = false
    var safetyNumberChanged = false
    var blocked = false

    var shownName: String { nickname.isEmpty ? name : nickname }
}

struct GroupMember: Identifiable, Hashable {
    var id = UUID()
    /// The account, for a real group.
    var accountID: String? = nil
    var name: String
    var tone: AvatarTone
    var isAdmin = false
    var isMe = false
}

struct Message: Identifiable, Hashable {
    enum Body: Hashable {
        case text(String)
        /// Download progress, 0 to 100.
        case photo(progress: Int)
        case voice(duration: String)
        case deleted
        case safetyNumberChanged
        /// A line in the chat that is not a message, such as "You set disappearing messages to 1 day".
        case notice(String)
    }

    struct Quote: Hashable {
        var author: String
        var text: String
        /// The message being answered, when this phone knows it (so a tap on the quote can go to it).
        var id: UUID? = nil
    }

    struct Reaction: Codable, Hashable {
        var emoji: String
        /// True for the reaction on this phone's side.
        var mine: Bool
        /// In a group: which member made it. Nil in a chat with one person.
        var by: String? = nil
    }

    /// What goes under the bubble: each emoji once, with how many people chose it when it is more than one.
    var reactionLabel: String? {
        guard !reactions.isEmpty else { return reaction }
        var counts: [(emoji: String, count: Int)] = []
        for reaction in reactions {
            if let index = counts.firstIndex(where: { $0.emoji == reaction.emoji }) {
                counts[index].count += 1
            } else {
                counts.append((reaction.emoji, 1))
            }
        }
        return counts.map { $0.count > 1 ? "\($0.emoji) \($0.count)" : $0.emoji }.joined(separator: "  ")
    }

    struct Sender: Hashable {
        var name: String
        var tone: AvatarTone
    }

    var id = UUID()
    var body: Body
    var outgoing = false
    /// Set for incoming group messages.
    var sender: Sender? = nil
    var quote: Quote? = nil
    /// Old sample text such as "👍 1". Real reactions are in `reactions`.
    var reaction: String? = nil
    /// One reaction per person per message. In a chat of two that is at most two.
    var reactions: [Reaction] = []
    /// How many times it has been edited. Edits stop at 10, the common limit.
    var editCount = 0
    var edited = false
    var time: String = ""
    var status: MessageStatus = .sent
    /// How long it lasts once its clock starts, if disappearing messages were on.
    var expiresIn: TimeInterval? = nil
    /// When it goes. Nil until its clock starts: when it is sent, or when the other person opens it.
    var expiresAt: Date? = nil
    /// When we sent it. Used for the 24 hours in which "Delete for everyone" is allowed.
    var sentAt: Date? = nil
    /// In a group: who wrote an incoming message.
    var senderID: String? = nil
    /// In a group: how far our message got with each member. `status` is what they add up to.
    var receipts: [String: MessageStatus] = [:]
    /// Photos, files and voice notes sent with it. The text (which may be empty) is the caption.
    var attachments: [Attachment] = []
    /// A card for a web address in the text, made on the sender's phone.
    var linkPreview: LinkPreview? = nil
    /// In a group: members named in the text.
    var mentions: [Mention] = []

    /// A line in the chat that is not a message ("You set disappearing messages to 1 day"), dated so the day dividers know where it falls.
    static func notice(_ text: String, at date: Date = Date()) -> Message {
        var message = Message(body: .notice(text), time: "")
        message.sentAt = date
        return message
    }
}

/// A file on a message, and where it has got to on this phone.
struct Attachment: Identifiable, Hashable {
    enum State: String, Codable, Hashable {
        /// Ours, going up.
        case uploading
        /// Theirs, not fetched yet (too big to fetch on its own, or not started).
        case waiting
        case downloading
        case ready
        case failed
        /// Gone from storage: it ran out, or the sender took it back.
        case expired
    }

    var pointer: AttachmentPointer
    var state: State
    /// Ours only: the secret that lets us take the file out of storage early.
    var deleteToken: Data? = nil
    /// Names the file on screen before it has a name in storage.
    var localID = UUID().uuidString

    var id: String { pointer.id.isEmpty ? localID : pointer.id }
}

/// How long a chat is muted for.
enum MuteLength: CaseIterable, Identifiable {
    case eightHours, oneDay, oneWeek, always

    var id: Self { self }

    var label: String {
        switch self {
        case .eightHours: return "For 8 hours"
        case .oneDay: return "For 1 day"
        case .oneWeek: return "For 1 week"
        case .always: return "Until I turn it off"
        }
    }

    /// Nil means with no end.
    var seconds: TimeInterval? {
        switch self {
        case .eightHours: return 8 * 3_600
        case .oneDay: return 24 * 3_600
        case .oneWeek: return 7 * 24 * 3_600
        case .always: return nil
        }
    }
}

struct Chat: Identifiable, Hashable {
    enum Kind: Hashable {
        case direct(Contact)
        case group(members: [GroupMember], memberCount: Int)
    }

    var id = UUID()
    var kind: Kind
    var title: String
    var tone: AvatarTone
    var preview: String = ""
    var time: String = ""
    var unread = 0
    var pinned = false
    var muted = false
    /// A timed mute: when it ends. Nil with `muted` on means muted until turned off.
    var mutedUntil: Date? = nil
    /// Marked as unread by the person, so it shows a dot until opened (nothing new has to have arrived).
    var markedUnread = false
    /// The person's own notes: a chat with no one else in it, kept on this phone.
    var isNotes = false
    /// A group chat the person deleted from the list. They are still in the group, so it comes back when someone writes.
    var hidden = false
    /// What was being typed in this chat when the person left it.
    var draft = ""
    var typing = false
    /// In a group: who is typing now, shown as circles beside the typing bubble. Not saved.
    var typers: [Typer] = []
    var typingNames: [String] { typers.map(\.name) }

    struct Typer: Hashable {
        var name: String
        var tone: AvatarTone
    }
    /// When the last thing happened in this chat, for putting the newest on top of the list.
    var lastActivity: Date { messages.last(where: { $0.sentAt != nil })?.sentAt ?? .distantPast }
    var disappearing: DisappearingTimer = .off
    var messages: [Message] = []
    /// For a real group: which one. Nil for a chat with one person.
    var groupID: String? = nil
    /// The group has taken us out, or we have left it: nothing more is sent to it.
    var removed = false

    var contact: Contact? {
        if case .direct(let contact) = kind { return contact }
        return nil
    }

    var isGroup: Bool { contact == nil }

    /// How far our last message got, shown on the chat's row. Nil when the last message came from the other
    /// person, or the chat is empty. Notices (such as a timer change) are not messages.
    var lastSentStatus: MessageStatus? {
        guard let last = messages.last(where: {
            if case .notice = $0.body { return false }
            if case .safetyNumberChanged = $0.body { return false }
            return true
        }), last.outgoing else { return nil }
        if case .deleted = last.body { return nil }
        return last.status
    }

    var shownName: String { contact?.shownName ?? title }

    var memberCount: Int {
        if case .group(_, let count) = kind { return count }
        return 2
    }

    var members: [GroupMember] {
        if case .group(let members, _) = kind { return members }
        return []
    }

    var isAdmin: Bool { members.contains { $0.isMe && $0.isAdmin } }
}

/// Someone blocked on this phone. Kept so they can be shown, and unblocked.
struct BlockedPerson: Codable, Equatable, Identifiable {
    /// The account. Blocking is by account, not by name.
    var id: String
    var name: String
    var tone: AvatarTone
    var date: Date
}

struct MessageRequest: Identifiable, Hashable {
    /// The account that wrote, once messages are real.
    var accountID: String? = nil
    struct GroupInvite: Hashable {
        var memberCount: Int
        var invitedBy: String
    }

    var id = UUID()
    var name: String
    var tone: AvatarTone
    var age: AccountAge
    var time: String
    var preview: String
    /// Shown as plain text: links are never tappable before accepting.
    var firstMessage: String
    var hasLink = false
    var hiddenPhotos = 0
    var group: GroupInvite? = nil
    /// For an invitation to a real group: the group as it stood.
    var groupState: GroupState? = nil
}

struct CallRecord: Identifiable, Hashable {
    enum Direction { case incoming, outgoing, missed }

    var id = UUID()
    var name: String
    var tone: AvatarTone
    var direction: Direction
    var isVideo: Bool
    var time: String
    /// Who it was with, to call them back. Nil for sample calls and group calls.
    var accountID: String? = nil
    /// For a call to a group, which one.
    var groupID: String? = nil
    /// How long it was connected, in seconds. Nil for a call that never connected.
    var duration: TimeInterval? = nil
    /// When it happened, so the list can say which day, and keeps its order after a restart.
    var date = Date()

    /// The time for today's calls, the day (Yesterday, a weekday, a date) for older ones.
    var whenText: String {
        Calendar.current.isDateInToday(date) ? time : DayLabel.text(for: date)
    }
}

struct LinkedDevice: Identifiable, Hashable {
    enum Kind { case iphone, ipad, mac }

    var id = UUID()
    var name: String
    var kind: Kind
    /// Its number on the account (1 is the phone the account was made on). Nil for sample devices.
    var number: Int? = nil
    /// This is the device in your hand.
    var thisDevice = false
    /// The month it last connected, like "2026-12".
    var activeMonth: String? = nil
}

struct Profile: Equatable {
    var displayName: String
    var handle: String
}

enum DeviceAlert: Equatable {
    case newDeviceLinked(kind: String)
    case oldestSignedOut(name: String)
}

enum ListLoadState: String, CaseIterable {
    case loaded, loading, failed
}
