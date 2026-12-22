import CommonCrypto
import CryptoKit
import Foundation

/// What is needed to read an encrypted file, besides the file itself. It travels only inside the sealed message.
struct AttachmentSecrets: Equatable {
    /// 32 bytes for the cipher, then 32 for the check.
    var key: Data
    /// SHA-256 of the whole stored file: a fingerprint the receiver checks before trusting anything in it.
    var digest: Data
    /// How big the stored file is.
    var storedSize: Int
}

enum AttachmentError: Error, Equatable {
    case tooLarge
    case unreadable
    /// The fingerprint, the check or the size is wrong: the file was changed, or isn't the one meant.
    case damaged
    case cipher(Int32)
    /// The file is no longer in storage: it ran out, or its sender took it back.
    case expired
    /// The server has no file storage switched on.
    case storageOff
    /// The storage service said no to the upload.
    case storageRefused
}

/// Encrypts and decrypts files for storage with AES-256 in CBC mode with a random
/// IV, then HMAC-SHA-256 over IV and ciphertext (encrypt, then authenticate). Both keys are 256-bit, so this holds
/// up against a quantum computer. Files are read and written in pieces, so a 100 MB video never sits in memory.
///
///     stored file = IV (16) | AES-256-CBC(file, then zeros up to a standard size) | HMAC (32)
///
/// The zeros hide the real size: files are padded up to the next step in a 5% ladder. The real size travels in
/// the message so the receiver can cut the file back to what it was.
enum AttachmentCipher {
    /// 100 MB.
    static let maxFileBytes = 104_857_600
    private static let chunk = 64 * 1024
    private static let blockSize = 16

    /// The size a file is padded to before encryption: the next step of a 5% ladder, never under 541 bytes.
    static func paddedSize(_ size: Int) -> Int {
        guard size > 541 else { return 541 }
        return Int(floor(pow(1.05, ceil(log(Double(size)) / log(1.05)))))
    }

    /// What the stored file will weigh for a file of this size.
    static func storedSize(forFileOf size: Int) -> Int {
        // IV, then padded data rounded up to whole blocks plus one block of CBC padding, then the check.
        let padded = paddedSize(size)
        return 16 + (padded / blockSize + 1) * blockSize + 32
    }

    // MARK: Encrypting

    static func encrypt(_ input: URL, to output: URL, plainSize: Int? = nil) throws -> AttachmentSecrets {
        let size = try plainSize ?? (try FileManager.default.attributesOfItem(atPath: input.path)[.size] as? Int ?? 0)
        guard size <= maxFileBytes else { throw AttachmentError.tooLarge }
        guard let reader = InputStream(url: input) else { throw AttachmentError.unreadable }

        let key = Data((0..<64).map { _ in UInt8.random(in: 0...255) })
        let iv = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        FileManager.default.createFile(atPath: output.path, contents: nil,
                                       attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }

        let mac = HMAC<SHA256>.init(key: SymmetricKey(data: key.suffix(32)))
        var macState = mac
        var digest = SHA256()
        func emit(_ data: Data) throws {
            try writer.write(contentsOf: data)
            macState.update(data: data)
            digest.update(data: data)
        }

        try emit(iv)
        var cryptor: CCCryptorRef?
        let created = key.prefix(32).withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreate(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, 32, ivBytes.baseAddress, &cryptor)
            }
        }
        guard created == kCCSuccess, let cryptor else { throw AttachmentError.cipher(created) }
        defer { CCCryptorRelease(cryptor) }

        func feed(_ bytes: UnsafeRawBufferPointer) throws {
            var out = [UInt8](repeating: 0, count: CCCryptorGetOutputLength(cryptor, bytes.count, false) + blockSize)
            var moved = 0
            let status = CCCryptorUpdate(cryptor, bytes.baseAddress, bytes.count, &out, out.count, &moved)
            guard status == kCCSuccess else { throw AttachmentError.cipher(status) }
            try emit(Data(out.prefix(moved)))
        }

        reader.open()
        defer { reader.close() }
        var buffer = [UInt8](repeating: 0, count: chunk)
        var read = 0
        while reader.hasBytesAvailable {
            let count = reader.read(&buffer, maxLength: chunk)
            if count < 0 { throw AttachmentError.unreadable }
            if count == 0 { break }
            read += count
            try buffer.withUnsafeBytes { try feed(UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
        }
        guard read == size else { throw AttachmentError.unreadable }
        // The zeros up to the standard size.
        var zeros = paddedSize(size) - size
        let block = [UInt8](repeating: 0, count: chunk)
        while zeros > 0 {
            let step = min(zeros, chunk)
            try block.withUnsafeBytes { try feed(UnsafeRawBufferPointer(rebasing: $0.prefix(step))) }
            zeros -= step
        }
        var tail = [UInt8](repeating: 0, count: blockSize * 2)
        var tailLength = 0
        let finished = CCCryptorFinal(cryptor, &tail, tail.count, &tailLength)
        guard finished == kCCSuccess else { throw AttachmentError.cipher(finished) }
        try emit(Data(tail.prefix(tailLength)))

        // The check goes after, and is covered by the fingerprint but not by itself.
        let tag = Data(macState.finalize())
        try writer.write(contentsOf: tag)
        digest.update(data: tag)
        let storedSize = Int(try writer.offset())
        return AttachmentSecrets(key: key, digest: Data(digest.finalize()), storedSize: storedSize)
    }

    // MARK: Decrypting

    /// Checks the whole stored file first (its fingerprint, its size and its check), and only then decrypts it.
    /// Nothing is written until everything is known to be right. `plainSize` is the real size, to cut off the zeros.
    static func decrypt(_ input: URL, to output: URL, secrets: AttachmentSecrets, plainSize: Int) throws {
        guard secrets.key.count == 64, secrets.digest.count == 32 else { throw AttachmentError.damaged }
        let stored = (try? FileManager.default.attributesOfItem(atPath: input.path)[.size] as? Int) ?? -1
        guard stored == secrets.storedSize, stored >= 16 + 16 + 32, plainSize >= 0, plainSize <= maxFileBytes else { throw AttachmentError.damaged }
        guard stored == storedSize(forFileOf: plainSize) else { throw AttachmentError.damaged }

        // First pass: the fingerprint and the check.
        let encryptedLength = stored - 32
        var digest = SHA256()
        var mac = HMAC<SHA256>.init(key: SymmetricKey(data: secrets.key.suffix(32)))
        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        var remaining = encryptedLength
        while remaining > 0 {
            guard let part = try handle.read(upToCount: min(chunk, remaining)), !part.isEmpty else { throw AttachmentError.unreadable }
            digest.update(data: part)
            mac.update(data: part)
            remaining -= part.count
        }
        guard let tag = try handle.read(upToCount: 32), tag.count == 32 else { throw AttachmentError.unreadable }
        digest.update(data: tag)
        guard Data(digest.finalize()).constantTimeEquals(secrets.digest),
              Data(mac.finalize()).constantTimeEquals(tag) else { throw AttachmentError.damaged }

        // Second pass: decrypt.
        try handle.seek(toOffset: 0)
        guard let iv = try handle.read(upToCount: 16), iv.count == 16 else { throw AttachmentError.unreadable }
        var cryptor: CCCryptorRef?
        let created = secrets.key.prefix(32).withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreate(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, 32, ivBytes.baseAddress, &cryptor)
            }
        }
        guard created == kCCSuccess, let cryptor else { throw AttachmentError.cipher(created) }
        defer { CCCryptorRelease(cryptor) }

        FileManager.default.createFile(atPath: output.path, contents: nil,
                                       attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }
        var written = 0
        func put(_ data: Data) throws {
            // Only what the file really was: the zeros are dropped.
            let keep = min(data.count, plainSize - written)
            if keep > 0 { try writer.write(contentsOf: data.prefix(keep)) }
            written += max(keep, 0)
        }
        remaining = encryptedLength - 16
        while remaining > 0 {
            guard let part = try handle.read(upToCount: min(chunk, remaining)), !part.isEmpty else { throw AttachmentError.unreadable }
            var out = [UInt8](repeating: 0, count: part.count + blockSize)
            var moved = 0
            let status = part.withUnsafeBytes { CCCryptorUpdate(cryptor, $0.baseAddress, part.count, &out, out.count, &moved) }
            guard status == kCCSuccess else { throw AttachmentError.cipher(status) }
            try put(Data(out.prefix(moved)))
            remaining -= part.count
        }
        var tail = [UInt8](repeating: 0, count: blockSize * 2)
        var tailLength = 0
        let finished = CCCryptorFinal(cryptor, &tail, tail.count, &tailLength)
        guard finished == kCCSuccess else { throw AttachmentError.cipher(finished) }
        try put(Data(tail.prefix(tailLength)))
        guard written == plainSize else { throw AttachmentError.damaged }
    }
}

private extension Data {
    /// Comparing in the same time however much matches, so a mismatch gives nothing away.
    func constantTimeEquals(_ other: Data) -> Bool {
        guard count == other.count else { return false }
        return zip(self, other).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
