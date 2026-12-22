import CryptoKit
import Foundation

/// The 24 words that bring an account back. 256 bits of randomness, written with the standard
/// 2,048-word list, plus a checksum so a mistyped word is caught.
///
/// Everything the server holds for recovery is derived from it, so the server can't read it and
/// can't tie it to an account.
struct RecoveryKey: Equatable {
    static let wordCount = 24

    /// 32 random bytes.
    let entropy: Data

    /// The standard English list, in the app bundle.
    static let wordList: [String] = {
        guard let url = Bundle.main.url(forResource: "bip39-english", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }()

    static func generate() -> RecoveryKey {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "No secure random numbers")
        return RecoveryKey(entropy: Data(bytes))
    }

    init(entropy: Data) {
        precondition(entropy.count == 32, "A Recovery Key is 32 bytes")
        self.entropy = entropy
    }

    // MARK: Words

    /// The 256 bits plus the first 8 bits of their hash, read 11 bits at a time.
    func words(list: [String] = RecoveryKey.wordList) -> [String] {
        let bits = [UInt8](entropy) + [Self.checksum(entropy)]
        return (0..<Self.wordCount).map { word in
            var index = 0
            for bit in 0..<11 { index = (index << 1) | Self.bit(bits, word * 11 + bit) }
            return list[index]
        }
    }

    /// Nil unless these are 24 words from the list whose checksum is right.
    init?(words: [String], list: [String] = RecoveryKey.wordList) {
        guard words.count == Self.wordCount, list.count == 2048 else { return nil }
        var position: [String: Int] = [:]
        for (index, word) in list.enumerated() { position[word] = index }

        var bits = [UInt8](repeating: 0, count: 33)
        for (word, spelled) in words.enumerated() {
            guard let index = position[spelled.lowercased()] else { return nil }
            for bit in 0..<11 where (index >> (10 - bit)) & 1 == 1 {
                let place = word * 11 + bit
                bits[place / 8] |= 1 << UInt8(7 - place % 8)
            }
        }
        let entropy = Data(bits[0..<32])
        guard bits[32] == Self.checksum(entropy) else { return nil }
        self.entropy = entropy
    }

    /// The first 8 bits of the key's hash. It catches a mistyped or swapped word.
    private static func checksum(_ entropy: Data) -> UInt8 { Array(SHA256.hash(data: entropy))[0] }

    private static func bit(_ bytes: [UInt8], _ place: Int) -> Int {
        Int((bytes[place / 8] >> UInt8(7 - place % 8)) & 1)
    }

    // MARK: What is made from it

    private func derive(_ purpose: String) -> Data {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: entropy),
                                         salt: Data("wpm-recovery-v1".utf8),
                                         info: Data(purpose.utf8), outputByteCount: 32)
        return key.withUnsafeBytes { Data($0) }
    }

    /// Where the server keeps the record. Only someone with the key can work this out.
    var recordID: Data { derive("record-id") }
    /// Proves to the server that a change to the record is from the key's owner.
    var authSecret: Data { derive("record-auth") }
    /// Shows the server that these are the account's current words. Used for nothing else, so it ties neither the record
    /// nor the backup to the account.
    var restoreProof: Data { derive("restore-proof") }
    private var recordKey: SymmetricKey { SymmetricKey(data: derive("record-key")) }

    // MARK: Backups

    /// Where the server keeps the backup. Different from the record's ID, and just as unguessable.
    var backupID: Data { derive("backup-id") }
    /// Proves a change to the backup is from the key's owner.
    var backupAuth: Data { derive("backup-auth") }
    private var backupKey: SymmetricKey { SymmetricKey(data: derive("backup-key")) }

    /// Compresses, pads (so the size says little about how many messages there are) and locks a backup.
    func sealBackup(_ plaintext: Data) throws -> Data {
        let compressed = try (plaintext as NSData).compressed(using: .zlib) as Data
        var framed = Data("WPB1".utf8)
        withUnsafeBytes(of: UInt64(compressed.count).bigEndian) { framed.append(contentsOf: $0) }
        framed.append(compressed)
        framed.append(Data(count: AttachmentCipher.paddedSize(framed.count) - framed.count))
        guard let sealed = try AES.GCM.seal(framed, using: backupKey, authenticating: backupID).combined else {
            throw SealError.unreadable
        }
        return sealed
    }

    func openBackup(_ sealed: Data) throws -> Data {
        do {
            let framed = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: backupKey, authenticating: backupID)
            guard framed.count >= 12, framed.prefix(4) == Data("WPB1".utf8) else { throw SealError.unreadable }
            let length = framed.subdata(in: 4..<12).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard length <= UInt64(framed.count - 12) else { throw SealError.unreadable }
            return try (framed.subdata(in: 12..<(12 + Int(length))) as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw SealError.unreadable
        }
    }

    enum SealError: Error { case unreadable }

    /// Encrypts a record, padded so its size doesn't say how many contacts there are.
    func seal(_ plaintext: Data) throws -> Data {
        let block = 4096
        var padded = plaintext
        // Trailing spaces are harmless in the JSON record.
        padded.append(Data(repeating: 0x20, count: (block - plaintext.count % block) % block))
        guard let sealed = try AES.GCM.seal(padded, using: recordKey, authenticating: recordID).combined else {
            throw SealError.unreadable
        }
        return sealed
    }

    func open(_ sealed: Data) throws -> Data {
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: recordKey, authenticating: recordID)
        } catch {
            throw SealError.unreadable
        }
    }
}

/// What is kept in the encrypted record on the server: enough for a new phone to become this account.
struct AccountRecord: Codable, Equatable {
    struct Contact: Codable, Equatable {
        var accountID: String
        var name: String
        var nickname: String?
        var tone: AvatarTone
        var age: AccountAge
        /// Their identity key, so a restored device knows it. Optional so older records still open, and left out when
        /// the record would be too big.
        var identityKey: Data? = nil
        /// Their delivery key, so a restored device can tell them its new one without signing in. Optional for the same
        /// reasons, and the first thing left out when the record would be too big.
        var deliveryKey: Data? = nil
    }

    struct Settings: Codable, Equatable {
        var readReceipts: Bool
        var typingIndicators: Bool
        var defaultTimer: String
        var hideInSwitcher: Bool
        var appLock: Bool
        var maximumPrivacy: Bool
    }

    /// The parts that come from how the app is set up. The rest comes from this phone's account.
    struct Content: Codable, Equatable {
        var displayName: String
        var handle: String
        var contacts: [Contact]
        var settings: Settings
        /// Optional so records made before blocking existed still open.
        var blocked: [Blocked]? = nil
        /// Our own profile photo, so a new phone has it. Optional so older records still open.
        var avatar: Data? = nil
    }

    struct Blocked: Codable, Equatable {
        var accountID: String
        var name: String
        var tone: AvatarTone
    }

    var version = 1
    /// The words these replaced, while the backup has not yet been saved again under the new ones. Optional.
    var previousKey: Data? = nil
    var accountID: String
    /// The account's identity key pair. It is what proves a new phone may take the account over.
    var identityKeyPair: Data
    var content: Content
}
