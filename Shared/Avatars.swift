import CryptoKit
import Foundation

/// Profile photos kept on this phone: our own, and those of the people we know. Never leaves the phone except
/// inside an encrypted message to someone who knows us.
protocol AvatarStoring {
    func photo(for id: String) -> Data?
    func save(_ data: Data, for id: String)
    func remove(_ id: String)
    func all() -> [String: Data]
    func clear()
}

final class MemoryAvatars: AvatarStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: Data] = [:]
    func photo(for id: String) -> Data? { lock.withLock { stored[id] } }
    func save(_ data: Data, for id: String) { lock.withLock { stored[id] = data } }
    func remove(_ id: String) { lock.withLock { stored[id] = nil } }
    func all() -> [String: Data] { lock.withLock { stored } }
    func clear() { lock.withLock { stored = [:] } }
}

/// One sealed file for each person, in the app's private folder and left out of device backups.
final class FileAvatars: AvatarStoring, @unchecked Sendable {
    var folder = AppGroup.directory.appending(path: "Avatars")
    var vault: LocalVault = .shared
    private struct Entry: Codable { var id: String; var photo: Data }

    init(folder: URL? = nil, vault: LocalVault = .shared) {
        if let folder { self.folder = folder }
        self.vault = vault
    }

    private func file(_ id: String) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(name).avatar")
    }

    func photo(for id: String) -> Data? {
        guard let sealed = try? Data(contentsOf: file(id)), let plain = try? vault.open(sealed, purpose: "avatar"),
              let entry = try? JSONDecoder().decode(Entry.self, from: plain), entry.id == id else { return nil }
        return entry.photo
    }

    func save(_ data: Data, for id: String) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let sealed = try vault.seal(JSONEncoder().encode(Entry(id: id, photo: data)), purpose: "avatar")
            let url = file(id)
            try sealed.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable = url
            try? mutable.setResourceValues(values)
        } catch {
            AppLog.error("avatar", "A photo could not be saved")
        }
    }

    func remove(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }

    func all() -> [String: Data] {
        var result: [String: Data] = [:]
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "avatar" {
            guard let sealed = try? Data(contentsOf: url), let plain = try? vault.open(sealed, purpose: "avatar"),
                  let entry = try? JSONDecoder().decode(Entry.self, from: plain) else { continue }
            result[entry.id] = entry.photo
        }
        return result
    }

    func clear() { try? FileManager.default.removeItem(at: folder) }
}
