import Foundation

/// How much a message alert shows. Chosen in Settings, read by the notification extension.
enum NotificationPreview: String, CaseIterable, Codable {
    /// Who it is from and what it says.
    case full
    /// Who it is from only.
    case nameOnly
    /// The plain "You have a new message": nothing is read, nothing is looked up.
    case none

    static let key = "notificationPreview"

    static var current: NotificationPreview { current(in: AppGroup.defaults) }

    static func current(in defaults: UserDefaults) -> NotificationPreview {
        defaults.string(forKey: key).flatMap(NotificationPreview.init(rawValue:)) ?? .full
    }

    var title: String {
        switch self {
        case .full: return "Name and message"
        case .nameOnly: return "Name only"
        case .none: return "No name or message"
        }
    }

    var explanation: String {
        switch self {
        case .full: return "Alerts show who wrote and what they said. Your device reads it; Apple and WireDog never see it."
        case .nameOnly: return "Alerts show who wrote, but not what they said."
        case .none: return "Alerts only say you have a new message."
        }
    }
}

/// What the extension may know about people, written by the app whenever chats change.
/// Names only, never messages. Sealed like the other files.
struct NotificationDirectory: Codable, Equatable {
    /// Everyone you chat with, by account, with no names. Lets the extension tell the sender "delivered" even when
    /// alerts are set to show nothing.
    var known: Set<String> = []
    /// People you chat with, by account, with the name you see them under. Left empty when alerts show nothing.
    var names: [String: String] = [:]
    /// People who asked to message you and haven't been accepted: their alerts show no message.
    var requesters: Set<String> = []
    /// Blocked people: nothing about them is shown.
    var blocked: Set<String> = []
    /// Chats you have muted: their alerts make no sound and show nothing about who or what.
    /// Optional so a file saved before this existed still reads.
    var muted: Set<String>? = nil
    /// Your groups, by group ID. Optional so a file saved before groups existed still reads.
    var groups: [String: GroupLabel]? = nil
    /// What still gets through from a muted chat. Optional so a file saved before this existed still reads (all on).
    var whileMuted: WhileMuted? = nil
    /// Whether a reaction to your message alerts. Optional so an older file reads as on.
    var reactionAlerts: Bool? = nil
    /// For a timed mute: when each muted conversation (an account or a group) is heard again. Optional so older files read.
    var mutedUntil: [String: Date]? = nil
    /// This account, so a message that names you can be told from one that doesn't. Optional so older files read.
    var me: String? = nil
}

extension NotificationDirectory {
    /// Whether a conversation is muted at this moment: a timed mute that has run out no longer counts, even if the app hasn't
    /// had a chance to notice.
    func isMuted(_ key: String, group: Bool, at now: Date = Date()) -> Bool {
        let flagged = group ? (groups?[key]?.muted ?? false) : (muted ?? []).contains(key)
        guard flagged else { return false }
        if let until = mutedUntil?[key], until <= now { return false }
        return true
    }
}

/// What a muted chat may still alert for. Chosen in Settings, Notifications, While muted.
struct WhileMuted: Codable, Equatable {
    var calls = true
    var mentions = true
    var replies = true
}

/// What an alert needs to know about a group: its name, who is in it, and whether it is muted.
struct GroupLabel: Codable, Equatable {
    var title: String
    var names: [String: String]
    var muted: Bool
}

struct NotificationDirectoryStore {
    var file: URL
    var vault: LocalVault = .shared

    init(file: URL = AppGroup.directory.appending(path: "Messages/directory.json"), vault: LocalVault = .shared) {
        self.file = file
        self.vault = vault
    }

    func load() -> NotificationDirectory {
        guard let sealed = try? Data(contentsOf: file),
              let plain = try? vault.open(sealed, purpose: file.lastPathComponent),
              let directory = try? JSONDecoder().decode(NotificationDirectory.self, from: plain) else {
            return NotificationDirectory()
        }
        return directory
    }

    func save(_ directory: NotificationDirectory) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sealed = try vault.seal(JSONEncoder().encode(directory), purpose: file.lastPathComponent)
            try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = file
            try url.setResourceValues(values)
        } catch {
            AppLog.error("notifications", "Couldn't save the name list for alerts")
        }
    }

    func clear() { try? FileManager.default.removeItem(at: file) }
}

/// Messages the notification extension has already told the sender about ("delivered"), so the app doesn't tell them
/// again when it opens and finds the same messages. Only the latest few hundred are kept. Sealed like the other files.
struct ReceiptedStore {
    var file: URL
    var vault: LocalVault = .shared
    private let limit = 300

    init(file: URL = AppGroup.directory.appending(path: "Messages/receipted.json"), vault: LocalVault = .shared) {
        self.file = file
        self.vault = vault
    }

    func load() -> [String] {
        guard let sealed = try? Data(contentsOf: file),
              let plain = try? vault.open(sealed, purpose: file.lastPathComponent),
              let ids = try? JSONDecoder().decode([String].self, from: plain) else { return [] }
        return ids
    }

    func add(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let all = Array((load() + ids).suffix(limit))
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sealed = try vault.seal(JSONEncoder().encode(all), purpose: file.lastPathComponent)
            try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = file
            try url.setResourceValues(values)
        } catch {
            AppLog.error("notifications", "Couldn't save the list of delivered notices")
        }
    }

    func clear() { try? FileManager.default.removeItem(at: file) }
}

struct NotificationText: Equatable {
    var title: String
    var body: String
    /// No sound, and it doesn't light the screen: for chats that are muted.
    var quiet = false
}

/// Works out what an alert for newly arrived messages should say. Pure, so it can be tested.
enum NotificationContent {
    static let longestPreview = 180

    /// The one conversation (a group id, or a sender's account) these messages belong to, so the app can tell whether an
    /// alert is for the chat already on screen. Nil when they span several conversations or none.
    static func thread(for items: [Incoming]) -> String? {
        let ids = Set(items.filter { $0.payload.kind.notifies && $0.payload.synced != true }
            .map { $0.payload.group?.id ?? $0.from })
        return ids.count == 1 ? ids.first : nil
    }

    /// Nil means: leave the generic alert as it is.
    static func make(for items: [Incoming], directory: NotificationDirectory,
                     preview: NotificationPreview) -> NotificationText? {
        // The extension reads messages before the app does, so they are cleaned here too.
        let items = items.map { Incoming(from: $0.from, payload: Clean.payload($0.payload)) }
        // What this person's own other device did is not news: no alert for a message they wrote themselves.
        var worthy = items.filter { $0.payload.kind.notifies && $0.payload.synced != true && !directory.blocked.contains($0.from) }
        // A conversation is a group, or a person. A muted one is quiet whatever the alert setting: no sound, and
        // nothing about who or what.
        func conversation(_ item: Incoming) -> String { item.payload.group?.id ?? item.from }
        let exceptions = directory.whileMuted ?? WhileMuted()
        func isMuted(_ item: Incoming) -> Bool {
            let chatMuted = directory.isMuted(conversation(item), group: item.payload.group?.id != nil)
            // Reactions turned off are handled like a muted chat: quiet, nothing shown.
            if item.payload.kind == .react && directory.reactionAlerts == false { return true }
            guard chatMuted else { return false }
            // A reply to something you wrote still alerts, if that is allowed.
            if exceptions.replies, item.payload.kind == .text, item.payload.quoteID != nil, item.payload.quoteMine == false { return false }
            // So does a message that names you, if that is allowed.
            if exceptions.mentions, item.payload.kind == .text, let me = directory.me,
               item.payload.mentions?.contains(where: { $0.id == me }) == true { return false }
            return true
        }
        if !worthy.isEmpty, worthy.allSatisfy(isMuted) {
            return NotificationText(title: "WireDog Messenger", body: "New message", quiet: true)
        }
        worthy = worthy.filter { !isMuted($0) }
        guard preview != .none, let last = worthy.last else { return nil }

        // Several conversations at once: no names, just a count.
        if Set(worthy.map(conversation)).count > 1 {
            return NotificationText(title: "WireDog Messenger", body: "\(worthy.count) new messages")
        }

        // An invitation to a group: who asked, and to what. Nothing is joined until the person says yes.
        if last.payload.kind == .groupInvite {
            guard let state = last.payload.state, directory.known.contains(last.from) else { return nil }
            let inviter = directory.names[last.from] ?? state.member(last.from)?.name
            if preview == .nameOnly || inviter == nil { return NotificationText(title: "Group invite", body: "You have a new group invite") }
            return NotificationText(title: "Group invite", body: "\(inviter!) invited you to \u{201C}\(state.title)\u{201D}")
        }
        // Inside a group: the group's name, then who wrote.
        if let groupID = last.payload.group?.id {
            guard let label = directory.groups?[groupID], let writer = label.names[last.from] else { return nil }
            if preview == .nameOnly { return NotificationText(title: label.title, body: "New message") }
            switch last.payload.kind {
            case .text:
                let text = clean(last.payload.text, limit: longestPreview)
                let files = AttachmentPointer.summary(of: last.payload.attachments ?? [])
                let shown = text.isEmpty ? (files.isEmpty ? "New message" : files) : text
                return NotificationText(title: label.title, body: "\(writer): \(shown)")
            case .edit:
                return NotificationText(title: label.title, body: "\(writer): Edited a message")
            case .react:
                let emoji = clean(last.payload.text, limit: 8)
                return NotificationText(title: label.title, body: emoji.isEmpty ? "\(writer): Reacted to a message" : "\(writer): Reacted \(emoji) to a message")
            default:
                return nil
            }
        }

        switch last.payload.kind {
        case .request:
            // Someone new. The message stays hidden until the request is opened, as on the request screen.
            let name = clean(last.payload.name, limit: 40)
            return NotificationText(title: "Message request",
                                    body: name.isEmpty ? "Someone wants to message you" : "\(name) wants to message you")
        case .accept:
            guard let name = directory.names[last.from] else { return nil }
            return NotificationText(title: name, body: "Accepted your message request")
        default:
            break
        }

        // Anyone else we don't know, or who is still only asking, gets no name and no content.
        guard let name = directory.names[last.from], !directory.requesters.contains(last.from) else {
            if directory.requesters.contains(last.from) {
                return NotificationText(title: "Message request", body: "You have a new message request")
            }
            return nil
        }
        if preview == .nameOnly { return NotificationText(title: name, body: "New message") }

        switch last.payload.kind {
        case .text:
            let text = clean(last.payload.text, limit: longestPreview)
            let files = AttachmentPointer.summary(of: last.payload.attachments ?? [])
            return NotificationText(title: name, body: text.isEmpty ? (files.isEmpty ? "New message" : files) : text)
        case .edit:
            return NotificationText(title: name, body: "Edited a message")
        case .react:
            let emoji = clean(last.payload.text, limit: 8)
            return NotificationText(title: name, body: emoji.isEmpty ? "Reacted to a message" : "Reacted \(emoji) to a message")
        default:
            return nil
        }
    }

    /// How many unread messages these add to the number on the app icon: texts from people you chat with in chats that
    /// are not muted, and new message requests. Matches what the app counts for itself.
    static func newUnread(for items: [Incoming], directory: NotificationDirectory) -> Int {
        var count = 0
        let items = items.map { Incoming(from: $0.from, payload: Clean.payload($0.payload)) }
        for item in items where item.payload.synced != true && !directory.blocked.contains(item.from) {
            switch item.payload.kind {
            case .text:
                guard directory.known.contains(item.from), !directory.requesters.contains(item.from) else { continue }
                if let group = item.payload.group?.id { if directory.isMuted(group, group: true) { continue } }
                else if directory.isMuted(item.from, group: false) { continue }
                count += 1
            case .request:
                if !directory.known.contains(item.from), !directory.requesters.contains(item.from) { count += 1 }
            default:
                break
            }
        }
        return count
    }

    /// The "delivered" notices to send for messages that arrived while the app was closed, by sender: only for texts
    /// from people you chat with, as the app does when it is open.
    static func deliveries(for items: [Incoming], directory: NotificationDirectory) -> [(sender: String, ids: [String])] {
        var order: [String] = []
        var ids: [String: [String]] = [:]
        let items = items.map { Incoming(from: $0.from, payload: Clean.payload($0.payload)) }
        for item in items where item.payload.kind == .text && item.payload.synced != true {
            guard let id = item.payload.id, directory.known.contains(item.from),
                  !directory.blocked.contains(item.from), !directory.requesters.contains(item.from) else { continue }
            if ids[item.from] == nil { order.append(item.from) }
            ids[item.from, default: []].append(id)
        }
        return order.map { ($0, ids[$0]!) }
    }

    /// One line, trimmed, and shortened with an ellipsis. Text from other people is never trusted to be tidy.
    static func clean(_ text: String?, limit: Int) -> String {
        let flat = (text ?? "").split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard flat.count > limit else { return flat }
        return String(flat.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
