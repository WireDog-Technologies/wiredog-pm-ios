import Foundation

/// Messages that were read and decrypted but not yet handed to the app. The notification extension reads a message
/// to show it, and the app picks it up from here when it opens: a message can only be decrypted once.
/// Sealed with the Keychain key like the other files. Only used while holding the lock.
struct InboundQueue: Codable, Equatable {
    var items: [Incoming] = []
    /// Server IDs of messages already read, so the app and the extension don't both read one.
    var seen: [String] = []

    static let rememberSeen = 500

    mutating func add(_ received: [Incoming], ids: [String]) {
        items += received
        seen = Array((seen + ids).suffix(Self.rememberSeen))
    }

    mutating func drain() -> [Incoming] {
        defer { items = [] }
        return items
    }
}

struct InboundStore {
    var file: URL
    var vault: LocalVault = .shared

    func load() -> InboundQueue {
        guard let sealed = try? Data(contentsOf: file),
              let plain = try? vault.open(sealed, purpose: file.lastPathComponent),
              let queue = try? JSONDecoder().decode(InboundQueue.self, from: plain) else { return InboundQueue() }
        return queue
    }

    func save(_ queue: InboundQueue) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sealed = try vault.seal(JSONEncoder().encode(queue), purpose: file.lastPathComponent)
            try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = file
            try url.setResourceValues(values)
        } catch {
            AppLog.error("messages", "Couldn't save the incoming queue")
        }
    }

    func clear() { try? FileManager.default.removeItem(at: file) }
}
