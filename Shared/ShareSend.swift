import Foundation

/// A chat the Share sheet can send to, written by the app. Sealed like the other files.
struct ShareDestination: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case person, group, notes }
    struct Member: Codable, Equatable {
        var accountID: String
        var deliveryKey: Data?
    }

    /// The chat's own ID in the app.
    var id: UUID
    var kind: Kind
    var name: String
    var tone: AvatarTone
    var accountID: String? = nil
    var group: GroupRef? = nil
    /// For a group: who gets a copy. Blocked people are already left out.
    var members: [Member] = []
    /// How long messages last in this chat, in seconds.
    var expires: TimeInterval? = nil
}

/// What the Share sheet may know: where it can send, and how the app is locked.
struct ShareDirectory: Codable, Equatable {
    var destinations: [ShareDestination] = []
    /// False while the app would not let the person send either (not set up, update required, blocked from use).
    var available = true
    var appLock = false
    var usesPIN = false
    var linkPreviews = false
}

/// A message the Share sheet sent, left for the app to add to its chat.
struct SentShare: Codable, Equatable, Identifiable {
    enum State: String, Codable { case sending, sent, failed }
    struct File: Codable, Equatable {
        var pointer: AttachmentPointer
        var deleteToken: Data
    }

    /// The message's ID.
    var id: UUID
    var chatID: UUID
    var text: String
    var preview: LinkPreview? = nil
    var files: [File] = []
    var expires: TimeInterval? = nil
    var at: Date
    var state = State.sending
    /// For a group: whether each member was reached.
    var members: [String: Bool] = [:]
    /// Accounts that were not sent to because their key changed.
    var keyChanged: [String] = []
}

/// The two things the app and the Share sheet hand each other, in the shared folder.
struct ShareStore {
    var folder: URL = AppGroup.directory.appending(path: "Messages")
    var vault: LocalVault = .shared
    var defaults: UserDefaults = AppGroup.defaults

    /// Set when the duress PIN was entered in the Share sheet: the app finishes erasing when it next runs.
    static let wipeKey = "shareWipeRequested"

    var wipeRequested: Bool {
        get { defaults.bool(forKey: Self.wipeKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.wipeKey) }
    }

    private var directoryFile: URL { folder.appending(path: "share-directory.json") }
    private var sentFolder: URL { folder.appending(path: "Sent") }

    /// Nil when the app has not written one yet, or it can't be read. The Share sheet then sends nothing.
    func directory() -> ShareDirectory? { read(directoryFile) }

    func save(_ directory: ShareDirectory) { write(directory, to: directoryFile) }

    func save(_ record: SentShare) { write(record, to: sentFolder.appending(path: "\(record.id.uuidString).json")) }

    /// Oldest first.
    func records() -> [SentShare] {
        let files = (try? FileManager.default.contentsOfDirectory(at: sentFolder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { read($0) as SentShare? }.sorted { $0.at < $1.at }
    }

    func remove(_ id: UUID) { try? FileManager.default.removeItem(at: sentFolder.appending(path: "\(id.uuidString).json")) }

    func clear() {
        try? FileManager.default.removeItem(at: directoryFile)
        try? FileManager.default.removeItem(at: sentFolder)
    }

    private func read<Value: Decodable>(_ file: URL) -> Value? {
        guard let sealed = try? Data(contentsOf: file),
              let plain = try? vault.open(sealed, purpose: file.lastPathComponent) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: plain)
    }

    private func write<Value: Encodable>(_ value: Value, to file: URL) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let sealed = try vault.seal(JSONEncoder().encode(value), purpose: file.lastPathComponent)
            try sealed.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = file
            try url.setResourceValues(values)
        } catch {
            AppLog.error("share", "Couldn't save what the Share sheet needs")
        }
    }
}

/// Sends from the Share sheet, leaving a record of each message for the app.
@MainActor
struct ShareSender {
    var messenger: Messenger
    var attachments: AttachmentService?
    var store: ShareStore
    var groupSpread: TimeInterval = 1.5

    struct Result: Equatable {
        /// Chats that need nothing more from the Share sheet: sent, or left in the app marked "not sent".
        var handled: Set<UUID> = []
        /// Something is in a chat as "not sent": the person retries it in the app.
        var someNotSent = false
        /// A file could not be uploaded. Nothing was sent to the chats that are not in `handled`.
        var uploadFailed = false
    }

    func send(_ text: String, files: [PickedFile], preview: LinkPreview?, to destinations: [ShareDestination]) async -> Result {
        var result = Result()
        let size = Clean.maxAttachmentsPerMessage
        let batches: [[PickedFile]] = files.isEmpty ? [[]] : stride(from: 0, to: files.count, by: size).map {
            Array(files[$0..<min($0 + size, files.count)])
        }
        for destination in destinations {
            for (index, batch) in batches.enumerated() {
                var record = SentShare(id: UUID(), chatID: destination.id, text: index == 0 ? text : "",
                                       preview: index == 0 && batch.isEmpty ? preview : nil,
                                       expires: destination.expires, at: Date())
                do {
                    for file in batch {
                        guard let attachments else { throw AttachmentError.storageOff }
                        let uploaded = try await attachments.upload(file.url, as: file.description)
                        record.files.append(SentShare.File(pointer: uploaded.pointer, deleteToken: uploaded.deleteToken))
                    }
                } catch {
                    AppLog.error("share", "A file could not be uploaded: \(type(of: error))")
                    for file in record.files {
                        try? await attachments?.delete(id: file.pointer.id, token: file.deleteToken)
                        attachments?.forget(file.pointer)
                    }
                    result.uploadFailed = true
                    // Earlier messages to this chat did go: don't send them twice.
                    if index > 0 { result.handled.insert(destination.id) }
                    return result
                }
                // Saved before sending, so a message is never sent without the app hearing of it.
                store.save(record)
                await deliver(&record, to: destination)
                store.save(record)
                if record.state == .failed || record.members.values.contains(false) { result.someNotSent = true }
            }
            result.handled.insert(destination.id)
        }
        return result
    }

    private func deliver(_ record: inout SentShare, to destination: ShareDestination) async {
        // Notes are for the person alone: nothing is sent to anyone.
        if destination.kind == .notes { record.state = .sent; return }
        var payload = Payload(kind: .text, text: record.text, id: record.id.uuidString, expires: record.expires,
                              linkPreview: record.preview)
        if !record.files.isEmpty { payload.attachments = record.files.map(\.pointer) }
        payload.group = destination.group

        if destination.kind == .person {
            guard let accountID = destination.accountID else { record.state = .failed; return }
            do {
                try await messenger.send(payload, to: accountID)
                record.state = .sent
            } catch {
                AppLog.error("share", "A shared message was not sent: \(type(of: error))")
                record.state = .failed
                if case AccountError.safetyNumberChanged = error { record.keyChanged = [accountID] }
            }
            return
        }

        let spread = groupSpread, message = payload, messenger = self.messenger
        let outcomes = await withTaskGroup(of: (String, Bool, Bool).self, returning: [(String, Bool, Bool)].self) { group in
            for member in destination.members {
                group.addTask { @MainActor in
                    do {
                        try await messenger.send(message, to: member.accountID, spread: spread, deliveryKey: member.deliveryKey)
                        return (member.accountID, true, false)
                    } catch {
                        AppLog.error("share", "A shared group message was not sent to one member: \(type(of: error))")
                        if case AccountError.safetyNumberChanged = error { return (member.accountID, false, true) }
                        return (member.accountID, false, false)
                    }
                }
            }
            var all: [(String, Bool, Bool)] = []
            for await outcome in group { all.append(outcome) }
            return all
        }
        for (accountID, reached, keyChanged) in outcomes {
            record.members[accountID] = reached
            if keyChanged { record.keyChanged.append(accountID) }
        }
        record.state = destination.members.isEmpty || record.members.values.contains(true) ? .sent : .failed
    }
}
