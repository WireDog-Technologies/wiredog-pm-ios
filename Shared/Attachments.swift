import CryptoKit
import Foundation

/// What a message carries to say "there is a file, here is how to get it and open it". It travels only inside the
/// sealed message, so the server never sees the key or what the file is.
struct AttachmentPointer: Codable, Equatable, Hashable {
    enum Kind: String, Codable { case image, video, voice, file }

    /// The file's random name in storage: 32 hex characters.
    var id: String
    /// 64 bytes: the cipher key, then the check key.
    var key: Data
    /// A fingerprint of the stored file, checked before it is opened.
    var digest: Data
    /// The real size of the file, before it was padded.
    var size: Int
    var storedSize: Int
    var kind: Kind
    var contentType: String
    var fileName: String?
    var width: Int?
    var height: Int?
    /// For a voice note, in seconds.
    var duration: Double?
    /// A tiny blurred picture, shown while the file is fetched. A few hundred bytes.
    var preview: Data?
    /// A photo or video that can be opened once, by the person it is for. Optional so older messages still load.
    var viewOnce: Bool?
    /// For a voice note: how loud it is along its length, about 40 values from 0 to 255, for drawing its wave. Optional so
    /// older messages still load.
    var waveform: Data?

    var secrets: AttachmentSecrets { AttachmentSecrets(key: key, digest: digest, storedSize: storedSize) }

    /// A stand-in shown while a file is still being uploaded, before it has a name in storage.
    static func placeholder(for description: AttachmentDescription, size: Int) -> AttachmentPointer {
        AttachmentPointer(id: "", key: Data(), digest: Data(), size: size, storedSize: 0, kind: description.kind,
                          contentType: description.contentType, fileName: description.fileName, width: description.width,
                          height: description.height, duration: description.duration, preview: description.preview,
                          viewOnce: description.viewOnce ? true : nil, waveform: description.waveform)
    }

    /// In a few words, for the chat list and for alerts: "Photo", "3 photos", "Voice message", "report.pdf".
    static func summary(of pointers: [AttachmentPointer]) -> String {
        guard let first = pointers.first else { return "" }
        if pointers.count == 1 {
            // A view-once picture says so, and says nothing about what is in it.
            if first.viewOnce == true, first.kind == .image || first.kind == .video {
                return first.kind == .video ? "View-once video" : "View-once photo"
            }
            switch first.kind {
            case .image: return "Photo"
            case .video: return "Video"
            case .voice: return "Voice message"
            case .file: return first.fileName ?? "File"
            }
        }
        return pointers.allSatisfy({ $0.kind == .image }) ? "\(pointers.count) photos" : "\(pointers.count) files"
    }
}

extension Clean {
    static let maxAttachmentsPerMessage = 10
    static let maxPreviewBytes = 4_096

    /// A file name from someone else: one line, no folders, a sane length.
    static func fileName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let swapped = raw.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_")
        guard var cleaned = name(swapped, limit: 120) else { return nil }
        // A name made only of dots is not a name.
        if cleaned.allSatisfy({ $0 == "." }) { cleaned = "file" }
        return cleaned
    }

    /// File pointers from outside: only well-formed ones, at most ten, every size and name checked.
    static func attachments(_ raw: [AttachmentPointer]?) -> [AttachmentPointer]? {
        guard let raw, !raw.isEmpty else { return nil }
        var seen = Set<String>()
        var clean: [AttachmentPointer] = []
        for pointer in raw.prefix(maxAttachmentsPerMessage) {
            guard pointer.id.count == 32, pointer.id.allSatisfy({ $0.isHexDigit && !$0.isUppercase }), seen.insert(pointer.id).inserted,
                  pointer.key.count == 64, pointer.digest.count == 32,
                  (0...AttachmentCipher.maxFileBytes).contains(pointer.size),
                  // The stored size follows from the size, so a pointer that disagrees with itself is not believed.
                  pointer.storedSize == AttachmentCipher.storedSize(forFileOf: pointer.size),
                  pointer.contentType.count <= 100,
                  pointer.contentType.range(of: "^[a-z0-9][a-z0-9.+-]*/[a-z0-9][a-z0-9.+-]*$", options: .regularExpression) != nil
            else { continue }
            var made = pointer
            made.fileName = fileName(pointer.fileName)
            made.width = pointer.width.flatMap { (1...20_000).contains($0) ? $0 : nil }
            made.height = pointer.height.flatMap { (1...20_000).contains($0) ? $0 : nil }
            made.duration = pointer.duration.flatMap { seconds($0) }.flatMap { (0...86_400).contains($0) ? $0 : nil }
            if let preview = pointer.preview, preview.count > maxPreviewBytes { made.preview = nil }
            // A wave is a few dozen values; anything longer is not one.
            if let wave = pointer.waveform, wave.count > 64 || pointer.kind != .voice { made.waveform = nil }
            clean.append(made)
        }
        return clean.isEmpty ? nil : clean
    }
}

/// A file the sender has put in storage, and the secret that lets only them delete it early.
struct UploadedFile: Equatable {
    var pointer: AttachmentPointer
    var deleteToken: Data
}

/// What the app knows about a file when it makes a pointer for it.
struct AttachmentDescription: Equatable {
    var kind: AttachmentPointer.Kind
    var contentType: String
    var fileName: String?
    var width: Int?
    var height: Int?
    var duration: Double?
    var preview: Data?
    /// Sent to be opened once (a photo or a video only).
    var viewOnce = false
    /// A voice note's wave, drawn in the chat (see `AttachmentPointer.waveform`).
    var waveform: Data? = nil
}

protocol AttachmentService {
    /// Encrypts the file, puts it in storage and returns the pointer to send. The file at `url` is not changed.
    func upload(_ url: URL, as description: AttachmentDescription) async throws -> UploadedFile
    /// Makes sure the stored (still scrambled) file is on this phone, and where. Throws `.expired` once it is gone.
    func fetch(_ pointer: AttachmentPointer) async throws -> URL
    /// Takes a file out of storage early. Needs the secret from when it was uploaded.
    func delete(id: String, token: Data) async throws
    /// Whether the file is already on this phone.
    func isCached(_ pointer: AttachmentPointer) -> Bool
    /// Opens a fetched file into a temporary plain copy. The caller removes it when done.
    func open(_ pointer: AttachmentPointer) async throws -> URL
    /// Forgets the local copy of a file.
    func forget(_ pointer: AttachmentPointer)
}

/// The phone's copy of files it has sent or fetched, still scrambled: nothing readable is kept on disk.
struct AttachmentCache {
    var folder: URL = AppGroup.directory.appending(path: "Attachments")

    func url(for id: String) -> URL { folder.appending(path: "\(id).enc") }

    func has(_ pointer: AttachmentPointer) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url(for: pointer.id).path)[.size] as? Int) == pointer.storedSize
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = folder
        try url.setResourceValues(values)
    }

    func store(_ file: URL, as id: String) throws {
        try prepare()
        let target = url(for: id)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: file, to: target)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: target.path)
    }

    func remove(_ id: String) { try? FileManager.default.removeItem(at: url(for: id)) }
}

/// Talks to our server for addresses and to the storage service for the bytes.
struct ServerAttachments: AttachmentService {
    let accounts: ServerAccounts
    var cache = AttachmentCache()
    /// For the bytes, which go to the storage service and not to our server.
    var transfers = URLSession(configuration: .ephemeral)

    func upload(_ url: URL, as description: AttachmentDescription) async throws -> UploadedFile {
        guard let account = try accounts.savedAccount() else { throw AccountError.noAccount }
        let scrambled = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).enc")
        defer { try? FileManager.default.removeItem(at: scrambled) }
        let plainSize = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let secrets = try AttachmentCipher.encrypt(url, to: scrambled, plainSize: plainSize)

        struct Slot: Decodable {
            var id: String
            var uploadUrl: URL
            var deleteToken: Data
        }
        let body = try JSONSerialization.data(withJSONObject: ["size": secrets.storedSize])
        let (slotStatus, slotData) = try await accounts.request("POST", "v1/attachments", body: body, as: account)
        guard (200..<300).contains(slotStatus) else {
            AppLog.error("attachments", "The server refused an upload address: HTTP \(slotStatus)")
            throw slotStatus == 503 ? AttachmentError.storageOff : accounts.error(for: slotStatus)
        }
        let slot = try JSONDecoder().decode(Slot.self, from: slotData)

        var request = URLRequest(url: slot.uploadUrl)
        request.httpMethod = "PUT"
        request.timeoutInterval = 600
        let response: URLResponse
        do { (_, response) = try await transfers.upload(for: request, fromFile: scrambled) }
        catch {
            AppLog.error("attachments", "The upload to storage failed: \((error as NSError).domain) \((error as NSError).code)")
            throw AccountError.unreachable
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            AppLog.error("attachments", "Storage refused the upload: HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
            throw AttachmentError.storageRefused
        }
        try cache.store(scrambled, as: slot.id)
        let pointer = AttachmentPointer(
            id: slot.id, key: secrets.key, digest: secrets.digest, size: plainSize, storedSize: secrets.storedSize,
            kind: description.kind, contentType: description.contentType, fileName: description.fileName,
            width: description.width, height: description.height, duration: description.duration, preview: description.preview,
            viewOnce: description.viewOnce ? true : nil, waveform: description.waveform)
        AppLog.info("attachments", "A file was uploaded")
        return UploadedFile(pointer: pointer, deleteToken: slot.deleteToken)
    }

    func fetch(_ pointer: AttachmentPointer) async throws -> URL {
        if cache.has(pointer) { return cache.url(for: pointer.id) }
        let body = try JSONSerialization.data(withJSONObject: ["id": pointer.id])
        let (status, data) = try await accounts.request("POST", "v1/attachments/url", body: body, as: nil)
        if status == 404 { throw AttachmentError.expired }
        guard (200..<300).contains(status) else { throw accounts.error(for: status) }
        struct Address: Decodable { var downloadUrl: URL }
        let address = try JSONDecoder().decode(Address.self, from: data)

        var request = URLRequest(url: address.downloadUrl)
        request.timeoutInterval = 600
        let (temporary, response) = try await transfers.download(for: request)
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw AccountError.unreachable }
        if code == 404 { throw AttachmentError.expired }
        guard (200..<300).contains(code) else { throw AccountError.unreachable }
        // Before it is kept: right size, right fingerprint.
        guard (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? Int) == pointer.storedSize,
              try Self.fingerprint(temporary) == pointer.digest else {
            try? FileManager.default.removeItem(at: temporary)
            throw AttachmentError.damaged
        }
        try cache.store(temporary, as: pointer.id)
        return cache.url(for: pointer.id)
    }

    func delete(id: String, token: Data) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "token": token.base64EncodedString()])
        let (status, _) = try await accounts.request("POST", "v1/attachments/delete", body: body, as: nil)
        // Already gone is as good as deleted.
        guard (200..<300).contains(status) || status == 404 else { throw accounts.error(for: status) }
    }

    func open(_ pointer: AttachmentPointer) async throws -> URL {
        let stored = try await fetch(pointer)
        let plain = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(pointer.fileName ?? "file")")
        try AttachmentCipher.decrypt(stored, to: plain, secrets: pointer.secrets, plainSize: pointer.size)
        // A picture or file opened to look at is readable only while the phone is unlocked. (A voice note or video may keep
        // playing as the screen locks, so those are left as they were.)
        if pointer.kind == .image || pointer.kind == .file {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: plain.path)
        }
        return plain
    }

    func forget(_ pointer: AttachmentPointer) { if !pointer.id.isEmpty { cache.remove(pointer.id) } }

    func isCached(_ pointer: AttachmentPointer) -> Bool { cache.has(pointer) }

    static func fingerprint(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let part = try handle.read(upToCount: 64 * 1024), !part.isEmpty { hash.update(data: part) }
        return Data(hash.finalize())
    }
}
