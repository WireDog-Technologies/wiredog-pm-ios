import CryptoKit
import Foundation

/// Seals the files this app keeps on the phone (chats and encryption state).
///
/// iOS already protects them until first unlock and leaves them out of backups. This adds a second lock:
/// the files are encrypted with a random key that lives only in the Keychain of this phone, so a copy of the
/// files alone, from a file extraction or a stray copy, is unreadable.
enum VaultError: Error {
    /// The file is not something this phone's key can open: damaged, or sealed under a key that is gone.
    case unreadable
}

final class LocalVault: @unchecked Sendable {
    static let shared = LocalVault()

    private static let header = Data("WPM1".utf8)
    private let keyStore: SecretStore
    private let lock = NSLock()
    private var cached: SymmetricKey?

    init(keyStore: SecretStore = KeychainStore(service: "com.wiredog.messenger.vault")) {
        self.keyStore = keyStore
    }

    private func key() throws -> SymmetricKey {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        if let saved = try keyStore.load(), saved.count == 32 {
            cached = SymmetricKey(data: saved)
        } else {
            let fresh = SymmetricKey(size: .bits256)
            try keyStore.save(fresh.withUnsafeBytes { Data($0) })
            cached = fresh
        }
        return cached!
    }

    /// `purpose` (the file's name) is bound in, so one sealed file can't be passed off as another.
    func seal(_ plain: Data, purpose: String) throws -> Data {
        let box = try AES.GCM.seal(plain, using: try key(), authenticating: Data(purpose.utf8))
        return Self.header + box.combined!
    }

    /// Opens a sealed file. A file from before sealing existed is plain JSON; it is returned as it is,
    /// and the next save seals it.
    func open(_ file: Data, purpose: String) throws -> Data {
        guard file.starts(with: Self.header) else { return file }
        // A Keychain that can't be read right now (before first unlock) throws its own error from `key()`:
        // that is "try later", not "damaged".
        let key = try key()
        do {
            let box = try AES.GCM.SealedBox(combined: file.dropFirst(Self.header.count))
            return try AES.GCM.open(box, using: key, authenticating: Data(purpose.utf8))
        } catch {
            throw VaultError.unreadable
        }
    }

    /// Forgets the key. Anything sealed with it can never be read again.
    func destroyKey() {
        lock.lock()
        defer { lock.unlock() }
        cached = nil
        try? keyStore.delete()
    }
}
