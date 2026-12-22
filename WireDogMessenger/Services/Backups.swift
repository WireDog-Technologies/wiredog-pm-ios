import Foundation

/// Encrypted copies of the chats, kept so a lost phone does not mean lost messages. The key is the Recovery Key,
/// so only its owner can read one.
protocol BackupService {
    /// Whether this phone holds a Recovery Key to lock backups with.
    var hasKey: Bool { get }
    /// Replaces the stored backup with this one.
    func upload(_ data: ArchiveData) async throws
    /// The locked copy as a file, for the person to keep themselves.
    func sealed(_ data: ArchiveData) throws -> Data
    /// The stored backup for these words, or nil if there is none.
    func fetch(words: [String]) async throws -> ArchiveData?
    /// A backup the person kept themselves, opened with their words.
    func open(_ sealed: Data, words: [String]) throws -> ArchiveData
    /// Removes the stored backup.
    func delete() async
    /// Removes the backup stored under other words. True once it is known to be gone.
    func delete(words: [String]) async -> Bool
}

extension BackupService {
    func delete(words: [String]) async -> Bool { true }
}

enum BackupError: LocalizedError, Equatable {
    case noKey
    case tooLarge
    case unreadable

    var errorDescription: String? {
        switch self {
        case .noKey: return "Create a Recovery Key first."
        case .tooLarge: return "The backup is too large."
        case .unreadable: return "That backup couldn't be opened. Check that the Recovery Key is the one it was made with."
        }
    }
}

extension ArchiveData {
    /// What goes in a backup: everything kept on the phone except messages that disappear within a day.
    func forBackup() -> ArchiveData {
        func keeps(_ message: ArchivedMessage) -> Bool { (message.expiresIn ?? .infinity) > 86_400 }
        var copy = self
        copy.waiting = nil
        for index in copy.chats.indices { copy.chats[index].messages.removeAll { !keeps($0) } }
        if var groups = copy.groupChats {
            for index in groups.indices { groups[index].messages.removeAll { !keeps($0) } }
            copy.groupChats = groups
        }
        return copy
    }
}

/// For previews and tests that need no server: backups kept in memory, shared between phones that share a vault.
final class BackupVault: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Data: Data] = [:]
    private var puts = 0
    var failUploads = false

    /// How many backups have been stored, for tests that check nothing was sent when nothing changed.
    var uploads: Int { lock.withLock { puts } }
    func put(_ id: Data, _ sealed: Data) { lock.withLock { stored[id] = sealed; puts += 1 } }
    func get(_ id: Data) -> Data? { lock.withLock { stored[id] } }
    func remove(_ id: Data) { lock.withLock { stored[id] = nil } }
    var count: Int { lock.withLock { stored.count } }
}

struct LocalBackups: BackupService {
    var vault = BackupVault()
    var key: () -> RecoveryKey? = { nil }

    var hasKey: Bool { key() != nil }

    func upload(_ data: ArchiveData) async throws {
        guard let key = key() else { throw BackupError.noKey }
        if vault.failUploads { throw AccountError.unreachable }
        vault.put(key.backupID, try key.sealBackup(JSONEncoder().encode(data)))
    }

    func sealed(_ data: ArchiveData) throws -> Data {
        guard let key = key() else { throw BackupError.noKey }
        return try key.sealBackup(JSONEncoder().encode(data))
    }

    func fetch(words: [String]) async throws -> ArchiveData? {
        guard let key = RecoveryKey(words: words) else { throw AccountError.invalidKey }
        guard let sealed = vault.get(key.backupID) else { return nil }
        return try open(sealed, words: words)
    }

    func open(_ sealed: Data, words: [String]) throws -> ArchiveData {
        guard let key = RecoveryKey(words: words) else { throw AccountError.invalidKey }
        do { return try JSONDecoder().decode(ArchiveData.self, from: try key.openBackup(sealed)) } catch { throw BackupError.unreadable }
    }

    func delete() async { if let key = key() { vault.remove(key.backupID) } }
    func delete(words: [String]) async -> Bool {
        if let key = RecoveryKey(words: words) { vault.remove(key.backupID) }
        return true
    }
}

struct ServerBackups: BackupService {
    let accounts: ServerAccounts
    /// The same place the Recovery Key itself is kept.
    var store: SecretStore = KeychainStore(service: "com.wiredog.messenger.recovery")
    /// For the bytes, which go to the storage service and not to our server.
    var transfers = URLSession(configuration: .ephemeral)
    static let largest = 256 * 1024 * 1024

    private var saved: RecoveryKey? {
        (try? store.load()).flatMap { $0 }.flatMap { $0.count == 32 ? RecoveryKey(entropy: $0) : nil }
    }

    var hasKey: Bool { saved != nil }

    func sealed(_ data: ArchiveData) throws -> Data {
        guard let key = saved else { throw BackupError.noKey }
        return try key.sealBackup(JSONEncoder().encode(data))
    }

    func upload(_ data: ArchiveData) async throws {
        guard let key = saved else { throw BackupError.noKey }
        guard let account = try accounts.savedAccount() else { throw AccountError.noAccount }
        let sealed = try key.sealBackup(JSONEncoder().encode(data))
        guard sealed.count <= Self.largest else { throw BackupError.tooLarge }

        // `restore` shows these are still the account's words: a backup under replaced ones would be no use to anyone.
        struct Slot: Encodable { var backupId: Data; var auth: Data; var size: Int; var restore: Data? }
        struct Address: Decodable { var uploadUrl: URL }
        let who = Slot(backupId: key.backupID, auth: key.backupAuth, size: sealed.count, restore: key.restoreProof)
        let address = try JSONDecoder().decode(Address.self, from: try await accounts.send(
            "POST", "v1/backups/slot", body: try JSONEncoder().encode(who), as: account))

        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wpbackup")
        try sealed.write(to: file, options: .completeFileProtectionUntilFirstUserAuthentication)
        defer { try? FileManager.default.removeItem(at: file) }
        var request = URLRequest(url: address.uploadUrl)
        request.httpMethod = "PUT"
        request.timeoutInterval = 600
        let response: URLResponse
        do { (_, response) = try await transfers.upload(for: request, fromFile: file) }
        catch {
            AppLog.error("backup", "The upload to storage failed: \((error as NSError).domain) \((error as NSError).code)")
            throw AccountError.unreachable
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            AppLog.error("backup", "Storage refused the backup: HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            throw AccountError.unreachable
        }
        _ = try await accounts.send("POST", "v1/backups/commit",
                                    body: try JSONEncoder().encode(Slot(backupId: key.backupID, auth: key.backupAuth, size: 0)), as: account)
        AppLog.info("backup", "A backup was stored")
    }

    func fetch(words: [String]) async throws -> ArchiveData? {
        guard let key = RecoveryKey(words: words) else { throw AccountError.invalidKey }
        struct Who: Encodable { var backupId: Data; var auth: Data }
        let (status, body) = try await accounts.request("POST", "v1/backups/url",
                                                        body: try JSONEncoder().encode(Who(backupId: key.backupID, auth: key.backupAuth)), as: nil)
        if status == 404 { return nil }
        guard (200..<300).contains(status) else { throw accounts.error(for: status) }
        struct Address: Decodable { var downloadUrl: URL; var size: Int }
        let address = try JSONDecoder().decode(Address.self, from: body)
        var request = URLRequest(url: address.downloadUrl)
        request.timeoutInterval = 600
        let (temporary, response) = try await transfers.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let code = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { throw AccountError.unreachable }
        let sealed = try Data(contentsOf: temporary)
        guard sealed.count == address.size else { throw BackupError.unreadable }
        return try open(sealed, words: words)
    }

    func open(_ sealed: Data, words: [String]) throws -> ArchiveData {
        guard let key = RecoveryKey(words: words) else { throw AccountError.invalidKey }
        do { return try JSONDecoder().decode(ArchiveData.self, from: try key.openBackup(sealed)) } catch { throw BackupError.unreadable }
    }

    func delete(words: [String]) async -> Bool {
        guard let key = RecoveryKey(words: words) else { return false }
        return await delete(key)
    }

    func delete() async {
        guard let key = saved else { return }
        _ = await delete(key)
    }

    @discardableResult
    private func delete(_ key: RecoveryKey) async -> Bool {
        guard let account = try? accounts.savedAccount() else { return false }
        struct Who: Encodable { var backupId: Data; var auth: Data }
        guard let body = try? JSONEncoder().encode(Who(backupId: key.backupID, auth: key.backupAuth)) else { return false }
        return (try? await accounts.send("POST", "v1/backups/delete", body: body, as: account)) != nil
    }
}
