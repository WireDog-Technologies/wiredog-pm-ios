import CommonCrypto
import CryptoKit
import XCTest
@testable import WireDogMessenger

final class AttachmentCipherTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func file(_ bytes: Int, pattern: UInt8? = nil) throws -> (url: URL, data: Data) {
        let data = pattern.map { Data(repeating: $0, count: bytes) } ?? Data((0..<bytes).map { _ in UInt8.random(in: 0...255) })
        let url = folder.appending(path: UUID().uuidString)
        try data.write(to: url)
        return (url, data)
    }

    private func roundTrip(_ size: Int) throws {
        let (input, original) = try file(size)
        let stored = folder.appending(path: "stored-\(UUID().uuidString)")
        let secrets = try AttachmentCipher.encrypt(input, to: stored)
        XCTAssertEqual(secrets.storedSize, try Data(contentsOf: stored).count, "size \(size)")
        XCTAssertEqual(secrets.storedSize, AttachmentCipher.storedSize(forFileOf: size), "size \(size)")
        let out = folder.appending(path: "out-\(UUID().uuidString)")
        try AttachmentCipher.decrypt(stored, to: out, secrets: secrets, plainSize: size)
        XCTAssertEqual(try Data(contentsOf: out), original, "size \(size)")
    }

    func testFilesOfEverySortComeBackExactly() throws {
        for size in [0, 1, 15, 16, 17, 540, 541, 542, 1_000, 65_535, 65_536, 65_537, 131_072, 1_000_000] { try roundTrip(size) }
    }

    func testABigFileIsHandledInPieces() throws { try roundTrip(6 * 1024 * 1024 + 123) }

    func testTheStoredFileIsNotTheFileAndNotTheSameTwice() throws {
        let (input, original) = try file(5_000, pattern: 0x41)
        let a = folder.appending(path: "a"), b = folder.appending(path: "b")
        let one = try AttachmentCipher.encrypt(input, to: a), two = try AttachmentCipher.encrypt(input, to: b)
        XCTAssertNotEqual(try Data(contentsOf: a), try Data(contentsOf: b))
        XCTAssertNotEqual(one.key, two.key)
        XCTAssertEqual(one.key.count, 64)
        XCTAssertNil(try Data(contentsOf: a).range(of: Data(repeating: 0x41, count: 32)), "A plain repeating pattern doesn't show through")
        XCTAssertEqual(original.count, 5_000)
    }

    func testStoredFilesOfNearbySizesLookTheSame() throws {
        // The standard sizes: a file a few bytes bigger usually weighs the same once stored.
        let sizes = (0..<30).map { 100_000 + $0 * 20 }
        let stored = Set(sizes.map(AttachmentCipher.storedSize(forFileOf:)))
        XCTAssertLessThan(stored.count, 5, "Thirty sizes in a 600-byte span fall into a few steps")
        for size in [1_000, 50_000, 3_000_000, 90_000_000] {
            let padded = AttachmentCipher.paddedSize(size)
            XCTAssertGreaterThanOrEqual(padded, size)
            XCTAssertLessThanOrEqual(Double(padded), Double(size) * 1.05 + 1, "At most 5% extra")
        }
        XCTAssertEqual(AttachmentCipher.paddedSize(1), 541)
        XCTAssertGreaterThanOrEqual(AttachmentCipher.paddedSize(AttachmentCipher.maxFileBytes), AttachmentCipher.maxFileBytes)
        XCTAssertLessThanOrEqual(AttachmentCipher.storedSize(forFileOf: AttachmentCipher.maxFileBytes), 110_200_000,
                                 "The largest file fits what the server will accept")
    }

    func testTheFormatIsTheStandardOneAndCanBeCheckedWithoutOurCode() throws {
        let (input, original) = try file(3_000)
        let stored = folder.appending(path: "s")
        let secrets = try AttachmentCipher.encrypt(input, to: stored)
        let bytes = try Data(contentsOf: stored)
        // The check: HMAC-SHA-256 over everything before it, with the second half of the key.
        let tag = bytes.suffix(32), body = bytes.dropLast(32)
        XCTAssertEqual(Data(HMAC<SHA256>.authenticationCode(for: body, using: SymmetricKey(data: secrets.key.suffix(32)))), tag)
        XCTAssertEqual(Data(SHA256.hash(data: bytes)), secrets.digest)
        // The cipher: AES-256-CBC with the IV in front, decrypted here in one go by the system.
        let iv = body.prefix(16), cipherText = body.dropFirst(16)
        var out = [UInt8](repeating: 0, count: cipherText.count + 16)
        var moved = 0
        let status = secrets.key.prefix(32).withUnsafeBytes { k in
            iv.withUnsafeBytes { i in
                cipherText.withUnsafeBytes { c in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, 32, i.baseAddress, c.baseAddress, cipherText.count, &out, out.count, &moved)
                }
            }
        }
        XCTAssertEqual(status, CCCryptorStatus(kCCSuccess))
        let plain = Data(out.prefix(moved))
        XCTAssertEqual(plain.prefix(original.count), original)
        XCTAssertTrue(plain.dropFirst(original.count).allSatisfy { $0 == 0 }, "Zeros up to the standard size")
        XCTAssertEqual(plain.count, AttachmentCipher.paddedSize(3_000))
    }

    func testAnyChangeToTheStoredFileIsCaughtAndNothingIsWritten() throws {
        let (input, _) = try file(10_000)
        let stored = folder.appending(path: "s")
        let secrets = try AttachmentCipher.encrypt(input, to: stored)
        let good = try Data(contentsOf: stored)
        for position in [0, 5, 16, 2_000, good.count - 33, good.count - 32, good.count - 1] {
            var bad = good
            bad[position] ^= 0x01
            let damaged = folder.appending(path: "bad-\(position)"), out = folder.appending(path: "out-\(position)")
            try bad.write(to: damaged)
            XCTAssertThrowsError(try AttachmentCipher.decrypt(damaged, to: out, secrets: secrets, plainSize: 10_000), "byte \(position)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), "Nothing is written for a file that fails the check")
        }
        for changed in [good.dropLast(1), good + Data([0]), good.dropFirst(1), Data()] {
            let url = folder.appending(path: "len-\(changed.count)"), out = folder.appending(path: "o-\(changed.count)")
            try Data(changed).write(to: url)
            XCTAssertThrowsError(try AttachmentCipher.decrypt(url, to: out, secrets: secrets, plainSize: 10_000), "length \(changed.count)")
        }
    }

    func testTheWrongKeyFingerprintOrSizeIsRefused() throws {
        let (input, _) = try file(10_000)
        let stored = folder.appending(path: "s"), out = folder.appending(path: "o")
        let secrets = try AttachmentCipher.encrypt(input, to: stored)
        var wrongKey = secrets; wrongKey.key = Data((0..<64).map { _ in UInt8.random(in: 0...255) })
        XCTAssertThrowsError(try AttachmentCipher.decrypt(stored, to: out, secrets: wrongKey, plainSize: 10_000))
        var wrongDigest = secrets; wrongDigest.digest = Data(repeating: 1, count: 32)
        XCTAssertThrowsError(try AttachmentCipher.decrypt(stored, to: out, secrets: wrongDigest, plainSize: 10_000))
        var shortKey = secrets; shortKey.key = Data(repeating: 1, count: 32)
        XCTAssertThrowsError(try AttachmentCipher.decrypt(stored, to: out, secrets: shortKey, plainSize: 10_000))
        XCTAssertThrowsError(try AttachmentCipher.decrypt(stored, to: out, secrets: secrets, plainSize: 9_000), "A size that doesn't fit the file")
        XCTAssertThrowsError(try AttachmentCipher.decrypt(stored, to: out, secrets: secrets, plainSize: -1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func testAFileOverTheLimitIsRefused() throws {
        let (input, _) = try file(10)
        XCTAssertThrowsError(try AttachmentCipher.encrypt(input, to: folder.appending(path: "x"),
                                                         plainSize: AttachmentCipher.maxFileBytes + 1)) {
            XCTAssertEqual($0 as? AttachmentError, .tooLarge)
        }
    }

    func testAFileThatIsNotThereIsAnError() {
        XCTAssertThrowsError(try AttachmentCipher.encrypt(folder.appending(path: "missing"), to: folder.appending(path: "x")))
    }
}
