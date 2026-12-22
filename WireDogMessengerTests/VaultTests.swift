import XCTest
@testable import WireDogMessenger

private final class MemoryKey: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

final class VaultTests: XCTestCase {
    private let secret = Data("hello, this is a private message".utf8)

    func testWhatIsSealedIsNotReadableAndComesBack() throws {
        let vault = LocalVault(keyStore: MemoryKey())
        let sealed = try vault.seal(secret, purpose: "chats.json")
        XCTAssertNil(sealed.range(of: secret), "The text must not appear in the file")
        XCTAssertNil(sealed.range(of: Data("private".utf8)))
        XCTAssertEqual(try vault.open(sealed, purpose: "chats.json"), secret)
    }

    func testTheSameTextSealsDifferentlyEachTime() throws {
        let vault = LocalVault(keyStore: MemoryKey())
        XCTAssertNotEqual(try vault.seal(secret, purpose: "a"), try vault.seal(secret, purpose: "a"))
    }

    func testAnotherKeyCannotOpenIt() throws {
        let sealed = try LocalVault(keyStore: MemoryKey()).seal(secret, purpose: "chats.json")
        XCTAssertThrowsError(try LocalVault(keyStore: MemoryKey()).open(sealed, purpose: "chats.json"))
    }

    func testOneFileCannotBePassedOffAsAnother() throws {
        let vault = LocalVault(keyStore: MemoryKey())
        let sealed = try vault.seal(secret, purpose: "chats.json")
        XCTAssertThrowsError(try vault.open(sealed, purpose: "protocol.json"))
    }

    func testTamperingIsCaught() throws {
        let vault = LocalVault(keyStore: MemoryKey())
        var sealed = try vault.seal(secret, purpose: "chats.json")
        sealed[sealed.count - 1] ^= 1
        XCTAssertThrowsError(try vault.open(sealed, purpose: "chats.json"))
    }

    func testAFileFromBeforeSealingStillOpens() throws {
        let plain = Data(#"{"chats":[]}"#.utf8)
        XCTAssertEqual(try LocalVault(keyStore: MemoryKey()).open(plain, purpose: "chats.json"), plain)
    }

    func testTheKeyIsKeptAndReused() throws {
        let store = MemoryKey()
        let sealed = try LocalVault(keyStore: store).seal(secret, purpose: "x")
        XCTAssertEqual(store.data?.count, 32)
        XCTAssertEqual(try LocalVault(keyStore: store).open(sealed, purpose: "x"), secret, "After the app restarts")
    }

    func testDestroyingTheKeyMakesTheFilesUnreadable() throws {
        let store = MemoryKey()
        let vault = LocalVault(keyStore: store)
        let sealed = try vault.seal(secret, purpose: "x")
        vault.destroyKey()
        XCTAssertNil(store.data)
        XCTAssertThrowsError(try vault.open(sealed, purpose: "x"))
    }

    func testTheArchiveIsSealedOnDiskAndReadsBack() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/chats.json")
        let archive = FileArchive(file: file, vault: LocalVault(keyStore: MemoryKey()))
        var data = ArchiveData()
        data.blocked = [BlockedPerson(id: "abc", name: "SecretName", tone: .violet, date: Date())]
        archive.save(data)
        let onDisk = try Data(contentsOf: file)
        XCTAssertNil(onDisk.range(of: Data("SecretName".utf8)), "Names must not be readable on disk")
        XCTAssertEqual(archive.load()?.blocked?.first?.name, "SecretName")
    }

    func testAnOldPlainArchiveIsReadAndThenSealed() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/chats.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = ArchiveData()
        data.blocked = [BlockedPerson(id: "abc", name: "OldName", tone: .violet, date: Date())]
        try JSONEncoder().encode(data).write(to: file)
        let archive = FileArchive(file: file, vault: LocalVault(keyStore: MemoryKey()))
        XCTAssertEqual(archive.load()?.blocked?.first?.name, "OldName")
        archive.save(archive.load()!)
        XCTAssertNil(try Data(contentsOf: file).range(of: Data("OldName".utf8)))
        XCTAssertEqual(archive.load()?.blocked?.first?.name, "OldName")
    }

    func testAnUnreadableArchiveGivesNothingInsteadOfCrashing() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/chats.json")
        let writer = FileArchive(file: file, vault: LocalVault(keyStore: MemoryKey()))
        writer.save(ArchiveData())
        XCTAssertNil(FileArchive(file: file, vault: LocalVault(keyStore: MemoryKey())).load(), "Key lost: start empty")
    }
}
