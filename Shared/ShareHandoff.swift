import Foundation

/// The things picked in another app's Share sheet, copied into the shared folder while they are being sent.
struct PendingShare {
    struct Item {
        enum Kind { case image, video, file, text }
        var kind: Kind
        /// For a file: its name in the share folder. For text, empty.
        var file: String
        /// The name the person knows it by, for a file. For text: the text or web address itself.
        var name: String
    }

    var id: String
    var items: [Item]
}

enum ShareHandoff {
    /// Copies older than this were left behind (the sheet was closed or stopped) and are thrown away.
    static let keepFor: TimeInterval = 60 * 60

    static var folder: URL { AppGroup.directory.appending(path: "Shares") }

    static func folder(of share: PendingShare) -> URL { folder.appending(path: share.id) }

    static func fileURL(_ item: PendingShare.Item, in share: PendingShare) -> URL {
        folder(of: share).appending(path: item.file)
    }

    /// Starts a share: its folder exists, ready for files.
    static func begin() throws -> PendingShare {
        let share = PendingShare(id: UUID().uuidString, items: [])
        try FileManager.default.createDirectory(at: folder(of: share), withIntermediateDirectories: true)
        return share
    }

    static func clearOld(now: Date = Date()) {
        let manager = FileManager.default
        for url in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let made = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if now.timeIntervalSince(made) > keepFor { try? manager.removeItem(at: url) }
        }
    }

    /// Done with it, sent or cancelled: its copies are deleted.
    static func finish(_ share: PendingShare) {
        try? FileManager.default.removeItem(at: folder(of: share))
    }
}
