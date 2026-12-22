import Foundation

/// Temporary files hold readable copies: an opened photo, an export, a video being prepared. They are removed as soon as they
/// are finished with, and whatever is left is cleared here, so nothing readable stays on the phone for long.
enum TempFiles {
    /// When this launch of the app began (set the first time it is asked, which is at the start).
    static let launch = Date()

    /// Removes what an earlier launch left behind. Nothing from this launch is touched, so nothing that is open, being sent
    /// or being saved can go.
    static func clearOld() {
        clear(olderThan: launch)
    }

    /// Removes everything: signing out, being removed from the account, and the duress PIN. Also what the Share extension
    /// handed over and the app has not taken yet.
    static func clearAll() {
        clear(olderThan: nil)
        let manager = FileManager.default
        for url in (try? manager.contentsOfDirectory(at: ShareHandoff.folder, includingPropertiesForKeys: nil)) ?? [] {
            try? manager.removeItem(at: url)
        }
    }

    /// Removes one file the person has finished with.
    static func remove(_ url: URL) {
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.path
        guard url.standardizedFileURL.path.hasPrefix(temporary) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func clear(olderThan cutoff: Date?) {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey]
        for url in (try? manager.contentsOfDirectory(at: manager.temporaryDirectory, includingPropertiesForKeys: keys)) ?? [] {
            if let cutoff {
                let values = try? url.resourceValues(forKeys: Set(keys))
                let newest = max(values?.creationDate ?? .distantPast, values?.contentModificationDate ?? .distantPast)
                guard newest < cutoff else { continue }
            }
            try? manager.removeItem(at: url)
        }
    }
}
