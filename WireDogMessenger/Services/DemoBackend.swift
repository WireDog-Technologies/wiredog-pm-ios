#if DEMO_DATA
import Foundation

/// Sample content. Nothing here is encrypted or sent anywhere.
struct DemoBackend: MessengerBackend {
    var isAvailable: Bool { true }
    var canSendMessages: Bool { true }
    func snapshot() -> MessengerSnapshot { SampleData.snapshot }
    func recoveryWords() -> [String] { SampleData.recoveryWords }
    var recoveryWordList: [String] { SampleData.recoveryWords + ["market"] }

    func lookUp(handle: String) async -> HandleLookup? {
        try? await Task.sleep(for: .milliseconds(700))
        let slug = handle.split(separator: ".").first.map(String.init) ?? ""
        // "nobody.xxxx0000" shows the not-found state.
        guard !slug.isEmpty, slug != "nobody" else { return nil }
        let known = ["quietriver": "QuietRiver", "braveeagle": "BraveEagle",
                     "maplefox": "MapleFox", "purplecow": "PurpleCow"]
        return HandleLookup(name: known[slug] ?? slug.capitalized,
                            tone: .ocean,
                            age: slug == "braveeagle" ? .overAYear : .new)
    }
}

enum SampleData {
    static let recoveryWords = [
        "maple", "river", "lantern", "orbit", "copper", "meadow", "quartz", "harbor",
        "velvet", "ticket", "jungle", "willow", "anchor", "pepper", "summit", "marble",
        "cactus", "falcon", "ribbon", "thunder", "pillow", "ladder", "canyon", "saffron",
    ]

    static let quietRiver = Contact(name: "QuietRiver", tone: .ocean)
    static let mom = Contact(name: "PlumOtter", nickname: "Mom", tone: .plum)
    static let braveEagle = Contact(name: "BraveEagle", tone: .rust)
    static let mapleFox = Contact(name: "MapleFox", tone: .amber)

    static let momChat = Chat(
        kind: .direct(mom), title: "Mom", tone: .plum, preview: "Ok see you at 6",
        time: "9:41 AM", unread: 2, pinned: true, typing: true,
        messages: [
            Message(body: .text("Did you see the game last night?")),
            Message(body: .text("Best finish all year"), outgoing: true, time: "9:30 AM", status: .read),
            Message(body: .photo(progress: 100)),
            Message(body: .voice(duration: "0:42")),
            Message(body: .text("Ok see you at 6"), outgoing: true, time: "9:41 AM", status: .read),
        ])

    static let quietRiverMessages: [Message] = [
        Message(body: .text("Running 10 min late"), reaction: "👍 1"),
        Message(body: .text("Ok see you at 6"), outgoing: true,
                quote: .init(author: "QuietRiver", text: "Running 10 min late"),
                edited: true, time: "9:41 AM", status: .read),
        Message(body: .photo(progress: 100)),
        Message(body: .voice(duration: "0:42")),
        Message(body: .deleted, outgoing: true),
    ]

    static let quietRiverChat = Chat(
        kind: .direct(quietRiver), title: "QuietRiver", tone: .ocean,
        preview: "Did you see the game last night?", time: "8:50 AM", unread: 1,
        typing: true, messages: quietRiverMessages)

    static let bookClubMembers: [GroupMember] = [
        GroupMember(name: "PurpleCow", tone: .violet, isAdmin: true, isMe: true),
        GroupMember(name: "MapleFox", tone: .amber),
        GroupMember(name: "BraveEagle", tone: .rust, isAdmin: true),
        GroupMember(name: "QuietRiver", tone: .ocean),
    ]

    static let bookClub = Chat(
        kind: .group(members: bookClubMembers, memberCount: 6), title: "Book Club", tone: .pine,
        preview: "MapleFox: Running 10 min late", time: "9:12 AM", pinned: true,
        messages: [
            Message(body: .text("Running 10 min late"), sender: .init(name: "MapleFox", tone: .amber)),
            Message(body: .text("Did you see the game last night?"), sender: .init(name: "BraveEagle", tone: .rust)),
            Message(body: .text("Best finish all year"), sender: .init(name: "QuietRiver", tone: .ocean)),
            Message(body: .text("Ok see you at 6"), outgoing: true, time: "9:41 AM", status: .read),
        ])

    static let chats: [Chat] = [
        momChat,
        bookClub,
        quietRiverChat,
        Chat(kind: .direct(braveEagle), title: "BraveEagle", tone: .rust, preview: "Photo",
             time: "Yesterday", messages: [Message(body: .photo(progress: 100))]),
        Chat(kind: .direct(mapleFox), title: "MapleFox", tone: .amber, preview: "Voice note, 0:42",
             time: "Tuesday", muted: true, messages: [Message(body: .voice(duration: "0:42"))]),
    ]

    static let requests: [MessageRequest] = [
        MessageRequest(name: "QuietRiver", tone: .ocean, age: .new, time: "10:02 AM",
                       preview: "Hi! It is Sam from the book club. Is this your new handle?",
                       firstMessage: "Hi! It is Sam from the book club. Is this your new handle? https://example.com/photos",
                       hasLink: true, hiddenPhotos: 1),
        MessageRequest(name: "Weekend Hikers", tone: .pine, age: .new, time: "Yesterday",
                       preview: "Hey, we're planning Saturday. Join us?",
                       firstMessage: "Hey, we're planning Saturday. Join us?",
                       group: .init(memberCount: 14, invitedBy: "BraveEagle")),
        MessageRequest(name: "CoolMeadow", tone: .plum, age: .overAYear, time: "Monday",
                       preview: "Saw your handle on the flyer",
                       firstMessage: "Saw your handle on the flyer"),
    ]

    static let calls: [CallRecord] = [
        CallRecord(name: "QuietRiver", tone: .ocean, direction: .outgoing, isVideo: true, time: "9:41 AM"),
        CallRecord(name: "Mom", tone: .plum, direction: .missed, isVideo: false, time: "8:15 AM"),
        CallRecord(name: "BraveEagle", tone: .rust, direction: .incoming, isVideo: false, time: "Yesterday"),
        CallRecord(name: "MapleFox", tone: .amber, direction: .outgoing, isVideo: false, time: "Tuesday"),
        CallRecord(name: "Mom", tone: .plum, direction: .missed, isVideo: true, time: "Monday"),
    ]

    static let devices: [LinkedDevice] = [
        LinkedDevice(name: "Alex's iPad", kind: .ipad),
        LinkedDevice(name: "Alex's Mac", kind: .mac),
        LinkedDevice(name: "Alex's iPad mini", kind: .ipad),
        LinkedDevice(name: "Alex's Mac mini", kind: .mac),
        LinkedDevice(name: "Alex's old Mac", kind: .mac),
    ]

    static var snapshot: MessengerSnapshot {
        MessengerSnapshot(chats: chats, requests: requests, calls: calls,
                          devices: Array(devices.prefix(2)),
                          blockedNames: ["SilverFalcon", "TinyLantern"])
    }
}
#endif
