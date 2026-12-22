#if DEMO_DATA
import SwiftUI

/// Invented people and conversations for the App Store screenshots. Nothing here is encrypted or sent anywhere.
///
/// Open with `-screen store-chats` or `-screen store-chat`. Pictures are read from the folder given by
/// `-storePhotos <path>` (Simulator only reads it from the Mac's disk); a missing one gets a drawn placeholder.
@MainActor
enum StoreData {
    static let noraChatID = UUID()

    static func load(into model: AppModel) {
        for (key, file) in [("store-nora", "nora"), ("store-sam", "sam"),
                            (AppModel.groupPhotoKey("store-dinner"), "sunday-dinner"),
                            (AppModel.groupPhotoKey("store-trail"), "trail-crew")] {
            model.avatars.save(StorePhotos.jpeg(file), for: key)
        }
        model.attachmentService = StorePhotos()
        model.requests = []
        model.chats = [sundayDinner, nora, cosmicOtter, trailCrew, mistyHeron, notes, bookSwap, sam]
    }

    /// A time today, or `daysAgo` days back, so the order and the day labels come out right.
    private static func at(_ hour: Int, _ minute: Int, daysAgo: Int = 0) -> Date {
        let day = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
    }

    private static func said(_ text: String, _ date: Date, mine: Bool = false, from sender: Message.Sender? = nil) -> Message {
        var message = Message(body: .text(text), outgoing: mine, sender: sender, status: .read)
        message.sentAt = date
        return message
    }

    private static func contactChat(_ name: String, id: String, tone: AvatarTone, preview: String, time: String,
                                    messages: [Message]) -> Chat {
        var contact = Contact(name: name, tone: tone)
        contact.accountID = id
        return Chat(kind: .direct(contact), title: name, tone: tone, preview: preview, time: time, messages: messages)
    }

    private static func group(_ title: String, id: String, tone: AvatarTone, members: Int, preview: String,
                              time: String, messages: [Message]) -> Chat {
        var chat = Chat(kind: .group(members: [], memberCount: members), title: title, tone: tone,
                        preview: preview, time: time, messages: messages)
        chat.groupID = id
        return chat
    }

    private static var sundayDinner: Chat {
        var chat = group("Sunday Dinner", id: "store-dinner", tone: .amber, members: 5,
                         preview: "Dad: I'm doing the lasagna. Somebody bring bread", time: "12:21 PM",
                         messages: [said("I'm doing the lasagna. Somebody bring bread", at(12, 21),
                                         from: .init(name: "Dad", tone: .pine))])
        chat.pinned = true
        chat.unread = 2
        return chat
    }

    private static var nora: Chat {
        var photo = Message(body: .text(""), outgoing: true, status: .read)
        photo.sentAt = at(10, 45)
        photo.attachments = [Attachment(pointer: StorePhotos.pointer("guest-room"), state: .ready)]

        var room = said("Even better, the guest room is finally a guest room", at(10, 44), mine: true)
        room.reactions = [.init(emoji: "❤️", mine: false)]

        var chat = contactChat("Nora Bell", id: "store-nora", tone: .plum,
                               preview: "Pulling up to door 4. Blue hatchback, hazards on", time: "12:18 PM",
                               messages: [
            said("Okay, bags are packed. Mostly snacks", at(10, 5)),
            said("As they should be", at(10, 7), mine: true),
            said("Boarding now. Tell me you still have the air mattress", at(10, 42)),
            room,
            photo,
            said("Look at you!! Is that a real lamp?", at(10, 47)),
            said("Two lamps. I'm an adult now", at(10, 48), mine: true),
            said("Landed! Grabbing my bag now", at(12, 14)),
            said("Pulling up to door 4. Blue hatchback, hazards on", at(12, 18), mine: true),
        ])
        chat.id = noraChatID
        chat.pinned = true
        return chat
    }

    private static var trailCrew: Chat {
        group("Trail Crew", id: "store-trail", tone: .pine, members: 6,
              preview: "Priya: Trailhead lot fills by 8, let's carpool", time: "9:12 AM",
              messages: [said("Trailhead lot fills by 8, let's carpool", at(9, 12), from: .init(name: "Priya", tone: .rust))])
    }

    // Two people still on the name the app shuffled for them, with the plain initial for a picture.
    private static var cosmicOtter: Chat {
        contactChat("CosmicOtter", id: "store-otter", tone: .amber, preview: "Still on for coffee Thursday?",
                    time: "11:30 AM", messages: [said("Still on for coffee Thursday?", at(11, 30))])
    }

    private static var mistyHeron: Chat {
        var note = Message(body: .voice(duration: "0:18"))
        note.sentAt = at(8, 40)
        var chat = contactChat("MistyHeron", id: "store-heron", tone: .ocean, preview: "Voice message",
                               time: "8:40 AM", messages: [note])
        chat.unread = 1
        return chat
    }

    private static var notes: Chat {
        var chat = contactChat("My Notes", id: "store-notes", tone: .pine,
                               preview: "Passport, charger, the good headphones", time: "Yesterday",
                               messages: [said("Passport, charger, the good headphones", at(18, 3, daysAgo: 1), mine: true)])
        chat.isNotes = true
        return chat
    }

    private static var bookSwap: Chat {
        group("Book Swap", id: "store-books", tone: .violet, members: 4,
              preview: "Jonah: Finished it at 2am. No regrets", time: "Tuesday",
              messages: [said("Finished it at 2am. No regrets", at(7, 15, daysAgo: 4), from: .init(name: "Jonah", tone: .slate))])
    }

    private static var sam: Chat {
        contactChat("Sam Okafor", id: "store-sam", tone: .rust, preview: "That paint color is perfect", time: "Monday",
                    messages: [said("That paint color is perfect", at(16, 30, daysAgo: 5), mine: true)])
    }
}

/// Serves the screenshot pictures where real ones would come from storage.
struct StorePhotos: AttachmentService {
    private static let names = ["guest-room"]

    static func jpeg(_ name: String) -> Data {
        if let folder = UserDefaults.standard.string(forKey: "storePhotos") {
            let url = URL(fileURLWithPath: folder).appending(path: "\(name).jpg")
            if let image = UIImage(contentsOfFile: url.path), let data = image.jpegData(compressionQuality: 0.9) { return data }
        }
        return placeholder(name)
    }

    private static func placeholder(_ name: String) -> Data {
        let size = CGSize(width: 800, height: 600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor(red: 0.24, green: 0.33, blue: 0.45, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            ("\(name)\n.jpg" as NSString).draw(
                in: CGRect(x: 0, y: 210, width: size.width, height: 200),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 76), .foregroundColor: UIColor.white,
                                 .paragraphStyle: style])
        }
    }

    static func pointer(_ name: String) -> AttachmentPointer {
        let index = names.firstIndex(of: name) ?? 0
        let data = jpeg(name)
        let image = UIImage(data: data)
        return AttachmentPointer(id: String(format: "%032x", index + 1), key: Data(), digest: Data(), size: data.count,
                                 storedSize: 0, kind: .image, contentType: "image/jpeg",
                                 width: image.map { Int($0.size.width) }, height: image.map { Int($0.size.height) })
    }

    func open(_ pointer: AttachmentPointer) async throws -> URL {
        let index = (Int(pointer.id, radix: 16) ?? 1) - 1
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
        try Self.jpeg(Self.names[index]).write(to: url)
        return url
    }

    func isCached(_ pointer: AttachmentPointer) -> Bool { true }
    func fetch(_ pointer: AttachmentPointer) async throws -> URL { try await open(pointer) }
    func upload(_ url: URL, as description: AttachmentDescription) async throws -> UploadedFile { throw AttachmentError.storageOff }
    func delete(id: String, token: Data) async throws {}
    func forget(_ pointer: AttachmentPointer) {}
}
#endif
