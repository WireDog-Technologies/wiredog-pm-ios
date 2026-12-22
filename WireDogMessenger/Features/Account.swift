import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Account data

/// What the person can download about their account. Settings and facts about the account only: no messages, no media,
/// no contacts' names or handles, no keys, no Recovery Key.
struct AccountDataExport: Codable, Equatable {
    struct Device: Codable, Equatable {
        var name: String
        var kind: String
        var number: Int?
        var lastActiveMonth: String?
        var thisDevice: Bool
    }
    struct Settings: Codable, Equatable {
        var readReceipts: Bool
        var typingIndicators: Bool
        var linkPreviews: Bool
        var disappearingMessagesForNewChats: String
        var appLock: Bool
        var hideInAppSwitcher: Bool
        var maximumPrivacyMode: Bool
        var notificationPreview: String
        var callsWhileMuted: Bool
        var mentionsWhileMuted: Bool
        var repliesWhileMuted: Bool
        var encryptedBackups: Bool
    }

    var exportedAt: Date
    var app: String
    var displayName: String
    var handle: String
    var settings: Settings
    var linkedDevices: [Device]
    var chatCount: Int
    var groupCount: Int
    var blockedCount: Int
    var notIncluded = "Messages, media, contacts' names and handles, encryption keys and your Recovery Key are not part of this file."

    /// The same facts as plain, readable lines.
    var text: String {
        func yes(_ on: Bool) -> String { on ? "On" : "Off" }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd HH:mm Z"
        var lines = [
            "WireDog Private Messenger: your account data",
            "Exported: \(day.string(from: exportedAt))",
            app,
            "",
            "ACCOUNT",
            "Display name: \(displayName)",
            "Handle: \(handle)",
            "",
            "SETTINGS",
            "Read receipts: \(yes(settings.readReceipts))",
            "Typing indicators: \(yes(settings.typingIndicators))",
            "Link previews: \(yes(settings.linkPreviews))",
            "Disappearing messages for new chats: \(settings.disappearingMessagesForNewChats)",
            "App lock: \(yes(settings.appLock))",
            "Hide the app in the app switcher: \(yes(settings.hideInAppSwitcher))",
            "Maximum privacy mode: \(yes(settings.maximumPrivacyMode))",
            "What alerts show: \(settings.notificationPreview)",
            "Calls from muted chats: \(yes(settings.callsWhileMuted))",
            "@ mentions in muted chats: \(yes(settings.mentionsWhileMuted))",
            "Replies in muted chats: \(yes(settings.repliesWhileMuted))",
            "Encrypted backups: \(yes(settings.encryptedBackups))",
            "",
            "DEVICES",
        ]
        for device in linkedDevices {
            var line = "\(device.name) (\(device.kind))"
            if device.thisDevice { line += ", this device" }
            if let month = device.lastActiveMonth { line += ", last active \(month)" }
            lines.append(line)
        }
        lines += [
            "",
            "TOTALS",
            "Chats: \(chatCount)",
            "Groups: \(groupCount)",
            "Blocked people: \(blockedCount)",
            "",
            notIncluded,
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    var json: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(self)) ?? Data()
    }
}

extension AppModel {
    var accountDataExport: AccountDataExport {
        AccountDataExport(
            exportedAt: Date(), app: AppConfig.versionLabel,
            displayName: profile.displayName, handle: profile.handle,
            settings: .init(readReceipts: readReceipts, typingIndicators: typingIndicators, linkPreviews: linkPreviewsOn,
                            disappearingMessagesForNewChats: defaultTimer.title, appLock: appLock,
                            hideInAppSwitcher: hideInSwitcher, maximumPrivacyMode: maximumPrivacy,
                            notificationPreview: notificationPreview.title,
                            callsWhileMuted: ringsWhenMuted, mentionsWhileMuted: mentionsWhenMuted,
                            repliesWhileMuted: repliesWhenMuted, encryptedBackups: backupsOn),
            linkedDevices: devices.map {
                .init(name: $0.name, kind: "\($0.kind)", number: $0.number, lastActiveMonth: $0.activeMonth, thisDevice: $0.thisDevice)
            },
            chatCount: chats.filter { $0.groupID == nil && !$0.removed }.count,
            groupCount: chats.filter { $0.groupID != nil && !$0.removed }.count,
            blockedCount: blockedPeople.count)
    }
}

// MARK: - Screens

/// Settings, Account: your data, and deleting the account.
struct AccountScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var confirmDelete = false
    @State private var confirmClear = false
    @State private var confirmSignOut = false
    @State private var needsKey = false
    @State private var signingOut = false
    @State private var choosingExport = false
    @State private var exporting = false
    @State private var exported: URL?
    @State private var showShare = false
    @State private var exportFailed = false
    @State private var failure = ""
    @State private var showFailure = false

    var body: some View {
        SettingsPage(title: "Account", spacing: 8) {
            ListGroup {
                NavRow(title: "Your Account Data") { router.push(.accountData) }
                NavRow(title: exporting ? "Preparing..." : "Export Chats", accessory: .arrowUpRight) { startExport() }
                    .disabled(exporting)
            }
            Footnote(text: "Export a machine-readable JSON copy of your chats. Disappearing messages will not be included.")
            ListGroup {
                NavRow(icon: .user, title: signingOut ? "Signing out..." : "Sign Out", accessory: nil) {
                    if model.isLinkedDevice || model.hasRecoveryKey { confirmSignOut = true } else { needsKey = true }
                }
                .disabled(signingOut)
            }
            .padding(.top, 8)
            Footnote(text: "Signs out of this device and erases what it holds. Your account stays, so you can sign in again later or create a new one here.")
            ListGroup {
                DestructiveRow(icon: .trash, title: "Clear Chat History") { confirmClear = true }
                DestructiveRow(icon: .trash, title: "Delete account") { confirmDelete = true }
            }
            .padding(.top, 8)
        }
        .bottomSheet(isPresented: $choosingExport) { exportSheet }
        .sheet(isPresented: $showShare) { ShareSheet(items: exported.map { [$0] } ?? []) }
        .alert("Couldn't make the export", isPresented: $exportFailed) { Button("OK", role: .cancel) {} }
        .wdAlert(isPresented: $needsKey,
                 WDAlertContent(logID: "recovery-key-first", title: "Create a Recovery Key first",
                                message: "Your Recovery Key is the only way back into this account after you sign out. Create it and save it somewhere safe, then sign out.",
                                confirmTitle: "Create Recovery Key", cancelLast: true)) {
            router.push(.recoveryKey)
        }
        .wdAlert(isPresented: $confirmSignOut,
                 WDAlertContent(logID: "sign-out", title: "Sign out of this device?",
                                message: model.signOutWarning,
                                confirmTitle: "Sign Out", cancelLast: true)) {
            Task {
                guard await model.authorize(reason: "Sign out of this device") else { return }
                signingOut = true
                await model.signOutKeepingAccount()
            }
        }
        .wdAlert(isPresented: $confirmClear,
                 WDAlertContent(logID: "clear-all-history", title: "Clear all chat history?",
                                message: "Every message and file in every chat on this device is deleted. Your chats and contacts stay. Other people keep their copies, and your other devices keep theirs. This can't be undone.",
                                confirmTitle: "Clear all", cancelLast: true)) {
            Task {
                // No ask: it only empties this phone, and the person has just confirmed it.
                model.clearChatHistory()
            }
        }
        .wdAlert(isPresented: $confirmDelete,
                 WDAlertContent(logID: "delete-account", title: "Delete your account?",
                                message: "This removes your account, handle, encrypted backup and the files you sent from our servers, and erases every chat on this device. Your Recovery Key stops working and your other devices lose access. Nobody is told, and your handle can never be used again. This can't be undone.",
                                confirmTitle: "Delete Account", cancelLast: true)) {
            Task {
                guard await model.authorize(reason: "Delete your account", fresh: true) else { return }
                do {
                    try await model.resetAccount()
                } catch {
                    switch error {
                    case AccountError.unauthorized: failure = "Nothing was deleted. Your account couldn't be signed in to. Your chats are safe on this device."
                    case AccountError.server(403) where model.isLinkedDevice: failure = "Nothing was deleted. Only your main device can delete the account."
                    default: failure = error.localizedDescription
                    }
                    showFailure = true
                }
            }
        }
        .wdAlert(isPresented: $showFailure,
                 WDAlertContent(logID: "delete-account-failed", title: "Couldn't delete", message: failure,
                                confirmTitle: "OK", cancelTitle: nil))
    }

    private var exportSheet: some View {
        SheetPanel(bottom: 12) {
            VStack(spacing: 6) {
                Text("Export chats").wdFont(18, .bold)
                Text("The file isn't encrypted. Keep it somewhere safe and delete it when you're done.")
                    .wdFont(14).foregroundStyle(WD.text2).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12).padding(.bottom, 10)
            ListGroup(margin: 0) {
                NavRow(title: "With media", accessory: nil, minHeight: 56) { choosingExport = false; runExport(withMedia: true) }
                NavRow(title: "Without media", accessory: nil, minHeight: 56) { choosingExport = false; runExport(withMedia: false) }
            }
            ListGroup(margin: 0) {
                NavRow(title: "Cancel", accessory: nil, minHeight: 56) { choosingExport = false }
            }
            .padding(.top, 6)
        }
        .foregroundStyle(.white)
    }

    private func startExport() {
        Task {
            guard await model.authorize(reason: "Export your chats") else { return }
            choosingExport = true
        }
    }

    private func runExport(withMedia: Bool) {
        exporting = true
        Task {
            defer { exporting = false }
            do {
                exported = try await model.makeChatsExport(withMedia: withMedia)
                showShare = true
            } catch {
                exportFailed = true
            }
        }
    }
}

/// Settings, Account, Your Account Data: a copy of what WireDog's app knows about the account, as TXT or JSON.
struct AccountDataScreen: View {
    @Environment(AppModel.self) private var model
    @State private var json = false
    @State private var exported: URL?
    @State private var showShare = false
    @State private var failed = false

    var body: some View {
        SettingsPage(title: "Your Account Data", spacing: 8) {
            Footnote(text: "Export your WireDog Private Messenger account data. This data does NOT include any message content.")
            ListGroup {
                formatRow("TXT", selected: !json) { json = false }
                formatRow("JSON", selected: json) { json = true }
            }
            Button("Export") { export() }
                .buttonStyle(.wdPrimary)
                .frame(maxWidth: 420)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            Footnote(text: "Your account data is generated only at the time of export and is NOT stored by WireDog.")
                .padding(.top, 4)
        }
        .sheet(isPresented: $showShare) { ShareSheet(items: exported.map { [$0] } ?? []) }
        .alert("Couldn't make the file", isPresented: $failed) { Button("OK", role: .cancel) {} }
    }

    private func formatRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).wdFont(17)
                Spacer(minLength: 0)
                if selected { WDIcon(.check, 18).foregroundStyle(WD.blue) }
            }
            .listRow()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func export() {
        let data = model.accountDataExport
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd"
        let file = FileManager.default.temporaryDirectory
            .appending(path: "wiredog-account-data-\(stamp.string(from: data.exportedAt)).\(json ? "json" : "txt")")
        do {
            try (json ? data.json : Data(data.text.utf8)).write(to: file, options: [.atomic, .completeFileProtection])
            exported = file
            showShare = true
        } catch {
            failed = true
        }
    }
}

// MARK: - Export chats

/// Your chats as JSON, with or without the photos and files. Messages that disappear are never included.
struct ChatsExport: Codable, Equatable {
    struct Entry: Codable, Equatable {
        var from: String
        var sent: String?
        var text: String
        /// What the files are, in a few words ("Photo", "3 files").
        var attachments: String?
        /// Where each saved file is in the export, when media is included.
        var files: [String]?
        var reactions: [String]?
        var replyingTo: String?
        var edited: Bool?
        var note: Bool?
    }
    struct Chat: Codable, Equatable {
        var name: String
        var isGroup: Bool
        var messages: [Entry]
    }

    var exportedAt: Date
    var app: String
    var includesMedia: Bool
    var chats: [Chat]
    var notIncluded = "Messages that disappear are not included."

    var json: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(self)) ?? Data()
    }
}

extension AppModel {
    /// Writes the export and returns the file to share: a JSON file, or a zip of the JSON and a `media` folder.
    func makeChatsExport(withMedia: Bool) async throws -> URL {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm"
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyyMMdd"
        let name = "wiredog-chats-\(day.string(from: Date()))"
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        let mediaFolder = folder.appending(path: "media", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: withMedia ? mediaFolder : folder, withIntermediateDirectories: true)
        // Protected until the person unlocks the phone for the first time after a restart.
        try fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: folder.path)

        var out: [ChatsExport.Chat] = []
        for chat in chats where !chat.removed && !(chat.contact?.accountID?.hasPrefix("sample:") ?? false) {
            var entries: [ChatsExport.Entry] = []
            // Messages set to disappear are never part of an export.
            for message in chat.messages where message.expiresIn == nil && message.expiresAt == nil {
                let when = message.sentAt.map { stamp.string(from: $0) } ?? (message.time.isEmpty ? nil : message.time)
                let who = message.outgoing ? "You" : (message.sender?.name ?? chat.shownName)
                var entry = ChatsExport.Entry(from: who, sent: when, text: "")
                switch message.body {
                case .text(let text): entry.text = text
                case .photo: entry.attachments = "Photo"
                case .voice: entry.attachments = "Voice message"
                case .deleted: entry.text = "This message was deleted"
                case .safetyNumberChanged: entry.text = "Safety number changed"; entry.note = true
                case .notice(let text): entry.text = text; entry.note = true
                }
                let files = AttachmentPointer.summary(of: message.attachments.map(\.pointer))
                if !files.isEmpty { entry.attachments = files }
                if withMedia, let service = attachmentService {
                    var saved: [String] = []
                    for attachment in message.attachments where service.isCached(attachment.pointer) {
                        guard let source = try? await service.open(attachment.pointer) else { continue }
                        // Photos, videos and voice notes have no file name of their own, so the type says what to call it.
                        let ext = Self.fileExtension(for: attachment.pointer)
                        let file = ext.isEmpty ? attachment.pointer.id : "\(attachment.pointer.id).\(ext)"
                        try? fileManager.removeItem(at: mediaFolder.appending(path: file))
                        // The plain copy `open` made is moved, not copied, so nothing readable is left in temporary storage.
                        if (try? fileManager.moveItem(at: source, to: mediaFolder.appending(path: file))) != nil {
                            saved.append("media/\(file)")
                        } else {
                            try? fileManager.removeItem(at: source)
                        }
                    }
                    if !saved.isEmpty { entry.files = saved }
                }
                if !message.reactions.isEmpty { entry.reactions = message.reactions.map(\.emoji) }
                entry.replyingTo = message.quote.map { "\($0.author): \($0.text)" }
                entry.edited = message.edited ? true : nil
                entries.append(entry)
            }
            out.append(ChatsExport.Chat(name: chat.shownName, isGroup: chat.groupID != nil, messages: entries))
        }
        let export = ChatsExport(exportedAt: Date(), app: AppConfig.versionLabel, includesMedia: withMedia, chats: out)
        let json = folder.appending(path: "chats.json")
        try export.json.write(to: json, options: [.atomic, .completeFileProtection])
        guard withMedia else {
            let single = fileManager.temporaryDirectory.appending(path: "\(name).json")
            try? fileManager.removeItem(at: single)
            try fileManager.moveItem(at: json, to: single)
            try? fileManager.removeItem(at: folder)
            return single
        }
        // The system makes a zip of the folder for us.
        var failure: NSError?
        var zipped: URL?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &failure) { zip in
            let target = fileManager.temporaryDirectory.appending(path: "\(name).zip")
            try? fileManager.removeItem(at: target)
            if (try? fileManager.copyItem(at: zip, to: target)) != nil {
                try? fileManager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
                zipped = target
            }
        }
        try? fileManager.removeItem(at: folder)
        if let zipped { return zipped }
        throw failure ?? CocoaError(.fileWriteUnknown)
    }

    /// The ending a file needs to open: from its own name when it has one, else from what kind of file it is.
    static func fileExtension(for pointer: AttachmentPointer) -> String {
        let named = ((pointer.fileName ?? "") as NSString).pathExtension
        if !named.isEmpty { return named }
        if let type = UTType(mimeType: pointer.contentType), let ext = type.preferredFilenameExtension { return ext }
        switch pointer.kind {
        case .image: return "jpg"
        case .video: return "mov"
        case .voice: return "m4a"
        case .file: return ""
        }
    }

    /// Deletes every message and file in every chat, keeping the chats and the people.
    func clearChatHistory() {
        for index in chats.indices {
            forgetFiles(in: chats[index].messages)
            chats[index].messages = []
            chats[index].preview = ""
            chats[index].time = ""
            chats[index].unread = 0
        }
        AppLog.info("chat", "Chat history cleared")
    }
}


extension AppModel {
    /// What the person is told before signing out, depending on this phone and whether backups are on.
    var signOutWarning: String {
        var text = "Everything on this device is erased. Your account stays on WireDog's servers."
        if isLinkedDevice {
            text += " To use it here again, link this device again from one of your other devices. It stays in their Devices list until you remove it."
        } else {
            text += " To use it again, choose I already have an account and enter your Recovery Key."
        }
        if backupsOn && hasRecoveryKey {
            text += " Your messages are backed up first."
        } else if !isLinkedDevice {
            text += " Your messages are not backed up, so they will be gone unless you turn on backups or save a backup file first."
        }
        return text
    }
}
