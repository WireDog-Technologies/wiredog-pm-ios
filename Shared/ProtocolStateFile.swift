import Foundation

/// The file holding this phone's encryption sessions. They can't be remade: lose them and every conversation
/// stops until the other person starts it again. So a file that can't be read right now is never treated as
/// empty and written over. A file that is truly damaged is set aside, not deleted.
struct ProtocolStateFile {
    var file: URL
    var vault: LocalVault

    /// Nothing there yet gives an empty state. A file that can't be read right now throws, and nothing is touched.
    func read() throws -> ProtocolSnapshot {
        guard FileManager.default.fileExists(atPath: file.path) else { return ProtocolSnapshot() }
        // Protected until first unlock, for instance: try again later.
        let raw = try Data(contentsOf: file)
        do {
            return try JSONDecoder().decode(ProtocolSnapshot.self, from: try vault.open(raw, purpose: file.lastPathComponent))
        } catch is VaultError {
            return setAside()
        } catch is DecodingError {
            return setAside()
        }
    }

    func write(_ snapshot: ProtocolSnapshot) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sealed = try vault.seal(JSONEncoder().encode(snapshot), purpose: file.lastPathComponent)
            try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = file
            try url.setResourceValues(values)
        } catch {
            AppLog.error("messages", "Couldn't save encryption state")
        }
    }

    var setAsideFile: URL { file.appendingPathExtension("unreadable") }

    private func setAside() -> ProtocolSnapshot {
        AppLog.error("messages", "The encryption state could not be read and was set aside")
        try? FileManager.default.removeItem(at: setAsideFile)
        try? FileManager.default.moveItem(at: file, to: setAsideFile)
        return ProtocolSnapshot()
    }
}
