import Foundation

struct ArchivedPerson: Codable, Equatable {
    var name: String
    var tone: AvatarTone
    var age: AccountAge
    /// For a request we sent: the handle we used, and when. Optional so older files still load.
    var handle: String? = nil
    var requestedAt: Date? = nil
    var message: String? = nil
    /// Private label for this person, kept on this phone. Optional so older files still load.
    var nickname: String? = nil
}

struct ArchivedMessage: Codable, Equatable {
    var id: UUID
    var text: String
    var outgoing: Bool
    var time: String
    var status: MessageStatus
    /// For disappearing messages. Optional so older files still load.
    var expiresIn: Double?
    var expiresAt: Date?
    var sentAt: Date?
    /// Reactions, edits and replies. Optional so older files still load.
    var reactions: [Message.Reaction]?
    var editCount: Int?
    var edited: Bool?
    var quote: ArchivedQuote?
    /// A message that was deleted for everyone leaves this line in its place.
    var deleted: Bool?
    /// Set for a line such as "You set disappearing messages to 1 day", which has no text of its own.
    var notice: String?
    /// In a group: who wrote it, and how far ours got with each member. Optional so older files still load.
    var senderID: String? = nil
    var receipts: [String: MessageStatus]? = nil
    var attachments: [ArchivedAttachment]? = nil
    var linkPreview: LinkPreview? = nil
    var mentions: [Mention]? = nil
    /// The warning that a group member's safety number did not match; `senderID` says who.
    var memberWarning: Bool? = nil
}

struct ArchivedAttachment: Codable, Equatable {
    var pointer: AttachmentPointer
    var deleteToken: Data?
    var state: Attachment.State?
}

/// A file to take out of storage at a set time, for a message that has vanished for everyone.
struct PendingFileDelete: Codable, Equatable {
    var id: String
    var token: Data
    var at: Date
}

struct ArchivedQuote: Codable, Equatable {
    var author: String
    var text: String
    /// Optional so older files still load.
    var id: UUID? = nil
}

struct ArchivedChat: Codable, Equatable {
    var id: UUID
    var accountID: String
    var person: ArchivedPerson
    var preview: String
    var time: String
    var unread: Int
    /// Optional so chats saved before these existed still load.
    var pinned: Bool?
    var muted: Bool?
    /// The disappearing-messages timer, by name. Optional so older files still load.
    var disappearing: String?
    /// Safety number checks. Optional so older files still load.
    var verified: Bool?
    var safetyNumberChanged: Bool?
    /// When the phone first saw the key it holds for them. Optional so older files still load.
    var keySince: Date?
    var messages: [ArchivedMessage]
    /// A message started and not sent. Optional so older files still load.
    var draft: String? = nil
    /// Optional so older files still load.
    var mutedUntil: Date? = nil
    var markedUnread: Bool? = nil
    var notes: Bool? = nil
}

struct ArchivedRequest: Codable, Equatable {
    var id: UUID
    var accountID: String
    var person: ArchivedPerson
    var time: String
    var firstMessage: String
    /// For an invitation to a group. Optional so older files still load.
    var groupState: GroupState? = nil
}

/// What a phone keeps of one group: its state, and the chat.
struct GroupRecord: Codable, Equatable {
    struct Buffered: Codable, Equatable {
        var state: GroupState
        var actor: String
    }

    var state: GroupState
    /// The version before this one, kept to settle two changes made at the same moment.
    var previous: GroupState?
    /// Changes that arrived ahead of one they build on, held until it comes.
    var buffered: [Buffered] = []
    /// Who invited us, until we are in the group: they are trusted to tell us what it looks like when they add us.
    var invitedBy: String? = nil
}

struct ArchivedGroupChat: Codable, Equatable {
    var id: UUID
    var record: GroupRecord
    var preview: String
    var time: String
    var unread: Int
    var pinned: Bool?
    var muted: Bool?
    var removed: Bool?
    var messages: [ArchivedMessage]
    var draft: String? = nil
    var mutedUntil: Date? = nil
    var markedUnread: Bool? = nil
    /// Deleted from the list but still a member. Optional so older files still load.
    var hidden: Bool? = nil
}

/// The real chats and requests, as kept on this phone.
/// One line of the call history as it is kept.
struct ArchivedCall: Codable, Equatable {
    var id: UUID
    var name: String
    var tone: AvatarTone
    /// "incoming", "outgoing" or "missed".
    var direction: String
    var isVideo: Bool
    var time: String
    var date: Date
    var accountID: String?
    var groupID: String?
    var duration: Double?
}

struct ArchiveData: Codable, Equatable {
    var chats: [ArchivedChat] = []
    var requests: [ArchivedRequest] = []
    /// People we sent a request to, until they say yes. Keyed by account ID.
    var pending: [String: ArchivedPerson] = [:]
    /// People we have chatted with, kept after a chat is deleted so their next message reopens it.
    /// Optional so files saved before this existed still load.
    var contacts: [String: ArchivedPerson]?
    /// People blocked on this phone. Optional so older files still load.
    var blocked: [BlockedPerson]?
    /// Groups, and the people we have invited who have not yet said yes. Optional so older files still load.
    var groupChats: [ArchivedGroupChat]?
    var invitesSent: [String: [String]]?
    var fileDeletes: [PendingFileDelete]?
    /// Profile photos of the people we know, by account ID. Only in backups: on the phone they are kept apart.
    var avatars: [String: Data]?
    /// The call history. Optional so older files and backups still load.
    var calls: [ArchivedCall]?
    /// Text messages waiting for sign-in to work again, by message ID: the group members still to be sent to (empty for a
    /// chat with one person). Only on this device: never in a backup or sent to a linked device.
    var waiting: [String: [String]]?
}

protocol Archive {
    func load() -> ArchiveData?
    func save(_ data: ArchiveData)
    func clear()
}

/// For previews and tests.
struct NoArchive: Archive {
    func load() -> ArchiveData? { nil }
    func save(_ data: ArchiveData) {}
    func clear() {}
}

/// A file that stays on this phone: protected until first unlock, and left out of backups.
final class FileArchive: Archive {
    var file = AppGroup.directory.appending(path: "Messages/chats.json")
    var vault: LocalVault = .shared
    /// Set when the file exists but couldn't be read right now. Saving then would replace the chats with an empty
    /// list, so nothing is saved until the app is opened again.
    private var unreadableNow = false

    init(file: URL = AppGroup.directory.appending(path: "Messages/chats.json"), vault: LocalVault = .shared) {
        self.file = file
        self.vault = vault
    }

    var setAsideFile: URL { file.appendingPathExtension("unreadable") }

    func load() -> ArchiveData? {
        unreadableNow = false
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let sealed: Data
        do { sealed = try Data(contentsOf: file) } catch {
            // Protected right now, for instance: leave it alone.
            AppLog.error("archive", "Saved chats can't be read right now")
            unreadableNow = true
            return nil
        }
        do {
            return try JSONDecoder().decode(ArchiveData.self, from: try vault.open(sealed, purpose: file.lastPathComponent))
        } catch is VaultError {
            return setAside()
        } catch is DecodingError {
            return setAside()
        } catch {
            // The Keychain can't be read right now.
            AppLog.error("archive", "Saved chats can't be opened right now")
            unreadableNow = true
            return nil
        }
    }

    /// Damaged for good: kept beside the others, never deleted, and the app starts without it.
    private func setAside() -> ArchiveData? {
        AppLog.error("archive", "Saved chats could not be read and were set aside")
        try? FileManager.default.removeItem(at: setAsideFile)
        try? FileManager.default.moveItem(at: file, to: setAsideFile)
        return nil
    }

    func save(_ data: ArchiveData) {
        guard !unreadableNow else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sealed = try vault.seal(JSONEncoder().encode(data), purpose: file.lastPathComponent)
            try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = file
            try url.setResourceValues(values)
        } catch {
            AppLog.error("archive", "Couldn't save chats")
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: file)
    }
}
