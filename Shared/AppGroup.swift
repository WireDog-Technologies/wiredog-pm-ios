import Foundation

/// The folder the app and its notification extension share, so a message the extension reads is not read twice
/// and the app finds it afterwards. Files here are sealed with the Keychain key (`LocalVault`).
enum AppGroup {
    static let id = "group.com.wiredog.messenger"

    /// Where chats, encryption state and logs live. Falls back to the app's own folder where there is no group
    /// (unit tests without the entitlement, previews).
    static var directory: URL {
        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
            return container.appending(path: "Library/Application Support")
        }
        return URL.applicationSupportDirectory
    }

    /// Set while the account is moving to another phone, so the notification extension collects nothing either.
    static let transferKey = "transferInProgress"
    /// The number on the app's icon, kept here so the notification extension can add to it while the app is closed.
    static let badgeKey = "unreadBadge"

    /// Settings the extension needs to read, such as how much a notification shows.
    static var defaults: UserDefaults { UserDefaults(suiteName: id) ?? .standard }

    /// The files that lived in the app's own folder before the extension existed.
    static let movedFiles = ["Messages/protocol.json", "Messages/chats.json", "Logs/app.log"]

    /// Moves earlier files into the shared folder, once. Safe to call every launch.
    static func migrate(from old: URL = URL.applicationSupportDirectory, to new: URL = AppGroup.directory) {
        guard old.standardizedFileURL != new.standardizedFileURL else { return }
        let manager = FileManager.default
        for name in movedFiles {
            let source = old.appending(path: name), target = new.appending(path: name)
            guard manager.fileExists(atPath: source.path), !manager.fileExists(atPath: target.path) else { continue }
            do {
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.moveItem(at: source, to: target)
            } catch {
                AppLog.error("storage", "Couldn't move \(name) to the shared folder")
            }
        }
    }
}
