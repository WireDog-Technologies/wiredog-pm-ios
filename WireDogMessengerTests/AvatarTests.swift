import XCTest
@testable import WireDogMessenger

/// A secret store that lives in memory, so each test gets its own vault key.
final class MemoryKeyStore: SecretStore {
    private var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

final class AvatarTests: XCTestCase {
    private func image(_ w: CGFloat, _ h: CGFloat, color: UIColor = .systemTeal) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { context in
            color.setFill(); context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))
        }
    }

    func testOnlyASmallJPEGIsAPhoto() {
        let good = image(192, 192).jpegData(compressionQuality: 0.7)!
        XCTAssertTrue(AvatarPhoto.isValid(good))
        XCTAssertFalse(AvatarPhoto.isValid(Data()))
        XCTAssertFalse(AvatarPhoto.isValid(Data("hello".utf8)))
        XCTAssertFalse(AvatarPhoto.isValid(image(192, 192).pngData()!), "A PNG is not accepted")
        XCTAssertFalse(AvatarPhoto.isValid(image(900, 900).jpegData(compressionQuality: 0.7)!), "Too many pixels")
        XCTAssertFalse(AvatarPhoto.isValid(good + Data(repeating: 0, count: 40_000)), "Too many bytes")
        XCTAssertFalse(AvatarPhoto.isValid(Data(good.prefix(20))), "A cut-off file")
    }

    func testPayloadsCarryOnlyValidPhotos() {
        var payload = Payload(kind: .profile)
        payload.avatar = image(100, 100).jpegData(compressionQuality: 0.5)
        XCTAssertNotNil(Clean.payload(payload).avatar)
        payload.avatar = Data("junk".utf8)
        XCTAssertNil(Clean.payload(payload).avatar)
    }

    func testMakingAPhotoCropsTheMiddleSquareAndKeepsItSmall() throws {
        let made = try XCTUnwrap(MediaPrep.avatar(from: image(1_000, 500)))
        XCTAssertLessThanOrEqual(made.count, 24_000)
        XCTAssertTrue(AvatarPhoto.isValid(made))
        let result = try XCTUnwrap(UIImage(data: made))
        XCTAssertEqual(result.size.width * result.scale, 192, accuracy: 1)
        XCTAssertEqual(result.size.height * result.scale, 192, accuracy: 1)
        let tall = try XCTUnwrap(MediaPrep.avatar(from: image(300, 900)))
        XCTAssertTrue(AvatarPhoto.isValid(tall))
        XCTAssertNil(MediaPrep.avatar(from: UIImage()))
    }

    func testTheFileStoreKeepsPhotosSealedAndPerPerson() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileAvatars(folder: folder, vault: LocalVault(keyStore: MemoryKeyStore()))
        let one = image(192, 192).jpegData(compressionQuality: 0.7)!, two = image(192, 192, color: .red).jpegData(compressionQuality: 0.7)!
        store.save(one, for: "ann")
        store.save(two, for: "bob")
        XCTAssertEqual(store.photo(for: "ann"), one)
        XCTAssertEqual(store.photo(for: "bob"), two)
        XCTAssertNil(store.photo(for: "cy"))
        XCTAssertEqual(store.all(), ["ann": one, "bob": two])
        // On disk it is sealed: neither the picture nor the name of the person is readable.
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let bytes = try Data(contentsOf: file)
            XCTAssertNil(bytes.range(of: Data([0xFF, 0xD8, 0xFF])))
            XCTAssertNil(bytes.range(of: Data("ann".utf8)))
            XCTAssertFalse(file.lastPathComponent.contains("ann"))
        }
        store.save(two, for: "ann")
        XCTAssertEqual(store.photo(for: "ann"), two, "A new photo replaces the old")
        store.remove("ann")
        XCTAssertNil(store.photo(for: "ann"))
        XCTAssertEqual(store.all().keys.sorted(), ["bob"])
        store.clear()
        XCTAssertTrue(store.all().isEmpty)
    }

    func testAnotherPhonesVaultCannotReadTheFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        FileAvatars(folder: folder, vault: LocalVault(keyStore: MemoryKeyStore())).save(image(192, 192).jpegData(compressionQuality: 0.7)!, for: "ann")
        let other = FileAvatars(folder: folder, vault: LocalVault(keyStore: MemoryKeyStore()))
        XCTAssertNil(other.photo(for: "ann"))
        XCTAssertTrue(other.all().isEmpty)
    }
}
