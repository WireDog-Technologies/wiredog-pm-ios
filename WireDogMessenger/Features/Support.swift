import CryptoKit
import SwiftUI
import UIKit

// MARK: - The conversation with WireDog support

struct SupportMessage: Codable, Identifiable, Equatable {
    var id = UUID()
    var fromSupport: Bool
    var text: String
    var date: Date
    /// The server's number for a reply, so only newer ones are asked for.
    var serverID: Int?
}

/// The puzzle the server asks for before a support message: a number that, after its challenge, gives a hash that starts with
/// that many zero bits.
enum SupportPuzzle {
    static func solve(challenge: Data, bits: Int) -> UInt64 {
        var counter: UInt64 = 0
        while true {
            var hasher = SHA256()
            hasher.update(data: challenge)
            var big = counter.bigEndian
            withUnsafeBytes(of: &big) { hasher.update(bufferPointer: $0) }
            if zeroBits(Array(hasher.finalize())) >= bits { return counter }
            counter += 1
        }
    }

    static func zeroBits(_ digest: [UInt8]) -> Int {
        var bits = 0
        for byte in digest {
            if byte == 0 { bits += 8; continue }
            return bits + byte.leadingZeroBitCount
        }
        return bits
    }
}

enum SupportError: Error {
    case offline
    case refused(Int)

    var message: String {
        switch self {
        case .offline: return "Couldn't reach WireDog. Check your connection and try again."
        case .refused(429): return "Too many messages right now. Try again in a little while."
        case .refused: return "WireDog couldn't take the message. Try again, or send it by email instead."
        }
    }
}

/// What a person wrote to WireDog support, and the replies. By default nothing in it says who they are: the phone makes a
/// random secret, sends it with the message, and collects replies by showing it again. It holds no account, address or
/// push token. If the person chooses "Let WireDog see my account", the message is signed in, for that conversation only.
/// Everything is kept on this phone alone and erased with the account, a sign-out or a wipe.
@Observable
@MainActor
final class SupportDesk {
    static let shared = SupportDesk()

    private struct Saved: Codable {
        var messages: [SupportMessage] = []
        var sharesAccount = false
        var unread = 0
    }

    private(set) var messages: [SupportMessage] = []
    private(set) var sharesAccount = false
    private(set) var unread = 0
    /// Where a review of a marked device stands, from the server: requested, approved or cleared.
    private(set) var deviceReview: String?
    /// Set when the app starts. Nil when the build has no server.
    @ObservationIgnored var accounts: ServerAccounts?
    @ObservationIgnored private var secretStore: SecretStore = KeychainStore(service: "com.wiredog.messenger.support")
    @ObservationIgnored private var checking = false

    init() { load() }

    var exists: Bool { !messages.isEmpty }
    var last: SupportMessage? { messages.last }

    // MARK: Sending

    /// Sends a message. Anonymous unless `shareAccount` is on, and then it stays on for the rest of the conversation.
    func send(_ text: String, topic: String, shareAccount: Bool, log: String? = nil, deviceReview: Bool = false) async throws {
        guard let accounts else { throw SupportError.offline }
        let secret = try secret()
        var body: [String: Any] = [
            "secret": secret.base64EncodedString(), "topic": topic, "text": text, "appVersion": AppConfig.versionLabel,
        ]
        if let log, !log.isEmpty { body["log"] = log }
        if deviceReview { body["deviceReview"] = true }
        let shared = shareAccount || sharesAccount
        let account = shared ? (try? accounts.savedAccount()) ?? nil : nil
        do {
            // A small puzzle first. It takes a fraction of a second, and longer only while the server is being flooded.
            let (puzzleStatus, puzzleData) = try await accounts.request("GET", "v1/support/puzzle", body: nil, as: nil)
            guard (200..<300).contains(puzzleStatus) else { throw SupportError.refused(puzzleStatus) }
            struct Puzzle: Decodable { var challenge: String; var bits: Int }
            guard let puzzle = try? JSONDecoder().decode(Puzzle.self, from: puzzleData), let challenge = Data(base64Encoded: puzzle.challenge) else {
                throw SupportError.offline
            }
            let counter = await Task.detached(priority: .userInitiated) { SupportPuzzle.solve(challenge: challenge, bits: min(puzzle.bits, 26)) }.value
            body["puzzle"] = ["challenge": puzzle.challenge, "counter": Int(counter)]
            let (status, _) = try await accounts.request("POST", "v1/support", body: JSONSerialization.data(withJSONObject: body), as: account)
            guard (200..<300).contains(status) else { throw SupportError.refused(status) }
        } catch let error as SupportError {
            throw error
        } catch {
            throw SupportError.offline
        }
        messages.append(SupportMessage(fromSupport: false, text: text, date: Date()))
        if shared { sharesAccount = true }
        save()
        AppLog.info("support", "Message sent to WireDog")
    }

    // MARK: Replies

    /// Asks for replies newer than the last one seen. Quiet when there is no conversation or no connection.
    func check() async {
        guard exists || deviceReview != nil, !checking, let accounts, let secret = try? secretStore.load(), secret.count == 32 else { return }
        checking = true
        defer { checking = false }
        var body: [String: Any] = ["secret": secret.base64EncodedString()]
        if let seen = messages.compactMap(\.serverID).max() { body["after"] = seen }
        guard let data = try? JSONSerialization.data(withJSONObject: body),
              let (status, answer) = try? await accounts.request("POST", "v1/support/replies", body: data, as: nil),
              (200..<300).contains(status),
              let found = try? JSONDecoder().decode(Replies.self, from: answer) else { return }
        if found.deviceReview != deviceReview { deviceReview = found.deviceReview }
        for reply in found.replies where !messages.contains(where: { $0.serverID == reply.id }) {
            messages.append(SupportMessage(fromSupport: true, text: reply.text, date: Date(), serverID: reply.id))
            unread += 1
        }
        save()
    }

    private struct Replies: Decodable {
        struct Reply: Decodable { var id: Int; var text: String }
        var replies: [Reply]
        var deviceReview: String?
    }

    /// After staff approved a review of this device: sends a fresh device token so the server can clear Apple's mark.
    func clearDevice(tokens: DeviceTokenSource) async -> Bool {
        guard let accounts, let secret = try? secretStore.load(), secret.count == 32, let info = await tokens.token(),
              let body = try? JSONSerialization.data(withJSONObject: [
                "secret": secret.base64EncodedString(), "deviceToken": info.token, "deviceSandbox": info.sandbox,
              ]),
              let (status, _) = try? await accounts.request("POST", "v1/support/device-clear", body: body, as: nil),
              (200..<300).contains(status) else { return false }
        deviceReview = "cleared"
        AppLog.info("support", "This device's mark was cleared")
        return true
    }

    /// Deletes the conversation here and asks WireDog to delete its copy too. If WireDog can't be reached the copy here
    /// still goes, and the server removes its own after 90 days.
    func deleteConversation() async {
        if let accounts, let secret = try? secretStore.load(), secret.count == 32,
           let body = try? JSONSerialization.data(withJSONObject: ["secret": secret.base64EncodedString()]) {
            _ = try? await accounts.request("POST", "v1/support/delete", body: body, as: nil)
        }
        reset()
        AppLog.info("support", "Support conversation deleted")
    }

    func markRead() {
        guard unread > 0 else { return }
        unread = 0
        save()
    }

    // MARK: Keeping

    private func secret() throws -> Data {
        if let saved = try secretStore.load(), saved.count == 32 { return saved }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else { throw SupportError.offline }
        let made = Data(bytes)
        try secretStore.save(made)
        return made
    }

    private static var fileURL: URL { URL.applicationSupportDirectory.appending(path: "support-thread.json") }

    private func load() {
        guard let data = try? Data(contentsOf: Self.fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        messages = saved.messages
        sharesAccount = saved.sharesAccount
        unread = saved.unread
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(messages: messages, sharesAccount: sharesAccount, unread: unread)) else { return }
        do {
            try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
            var url = Self.fileURL
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            AppLog.error("support", "Couldn't save the support conversation")
        }
    }

    /// The conversation and its secret removed from this phone.
    func reset() {
        try? FileManager.default.removeItem(at: Self.fileURL)
        try? secretStore.delete()
        messages = []
        sharesAccount = false
        unread = 0
    }
}

extension ContactReason {
    /// What the server calls each topic.
    var serverValue: String {
        switch self {
        case .notWorking: return "not_working"
        case .question: return "question"
        case .feature: return "feature"
        case .feedback: return "feedback"
        case .other: return "other"
        }
    }
}

extension LogStore {
    /// The log as text for a support message, the newest lines if it is long.
    func supportText() -> String {
        let text = lines().joined(separator: "\n")
        return text.count > 140_000 ? String(text.suffix(140_000)) : text
    }
}

// MARK: - Who it is

/// The WireDog dog on the brand's dark blue, used wherever the support account appears.
struct SupportAvatar: View {
    var size: CGFloat = 64

    var body: some View {
        ZStack {
            Circle().fill(Color(hex: 0x1B3A66))
            Image("LogoVPN").resizable().scaledToFit()
                .padding(size * 0.1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Shown next to the support account's name so people know it is the real WireDog support.
struct VerifiedBadge: View {
    var size: CGFloat = 18

    var body: some View {
        Image(systemName: "checkmark.seal.fill")
            .font(.system(size: size))
            .foregroundStyle(WD.blue)
            .accessibilityLabel("Verified")
    }
}

extension View {
    /// The confirmation for deleting the support conversation, from the chat or the chat list.
    func supportDeleteAlert(isPresented: Binding<Bool>, onDeleted: @escaping () -> Void = {}) -> some View {
        wdAlert(isPresented: isPresented,
                WDAlertContent(logID: "delete-support-chat", title: "Delete this conversation?",
                               message: "It is removed from this device, and WireDog is asked to delete its copy too. You won't see a reply that hasn't arrived yet. This can't be undone.",
                               confirmTitle: "Delete", cancelLast: true)) {
            Task {
                await SupportDesk.shared.deleteConversation()
                onDeleted()
            }
        }
    }
}

// MARK: - The chat

struct SupportChatScreen: View {
    @Environment(Router.self) private var router
    private let desk = SupportDesk.shared
    @State private var draft = ""
    @State private var sending = false
    @State private var failure = ""
    @State private var showFailure = false
    @State private var confirmDelete = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "WireDog Support", backTitle: "Chats", onBack: router.backAction) {
                Menu {
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete conversation", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 22)).foregroundStyle(WD.blue)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("More")
            }
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 8) {
                        VStack(spacing: 6) {
                            SupportAvatar(size: 72)
                            HStack(spacing: 6) {
                                Text("WireDog Support").wdFont(20, .bold)
                                VerifiedBadge()
                            }
                            Text("Official WireDog support").wdFont(14).foregroundStyle(WD.text2)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("WireDog Support, verified official support account")
                        .padding(.top, 4).padding(.bottom, 12)
                        // The lock sits in the sentence, at its start.
                        (Text(Image(systemName: "lock.fill")) + Text(" ") + Text(desk.sharesAccount
                             ? "You've shared your account details. We still don't have your name, phone or email."
                             : "This conversation isn't linked to your account."))
                        .wdFont(13)
                        .foregroundStyle(WD.text2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 10)
                        ForEach(desk.messages) { message in
                            bubble(message).id(message.id)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 12)
                }
                .refreshable { await desk.check() }
                .onChange(of: desk.messages.count) { _, _ in
                    if let id = desk.messages.last?.id { withAnimation { scroll.scrollTo(id, anchor: .bottom) } }
                }
                .onAppear {
                    if let id = desk.messages.last?.id { scroll.scrollTo(id, anchor: .bottom) }
                }
            }
            composer
        }
        .wdScreen()
        .task {
            desk.markRead()
            await desk.check()
            desk.markRead()
        }
        .alert("Couldn't send", isPresented: $showFailure) { Button("OK", role: .cancel) {} } message: { Text(failure) }
        .supportDeleteAlert(isPresented: $confirmDelete) { router.popToRoot() }
    }

    private func bubble(_ message: SupportMessage) -> some View {
        let outgoing = !message.fromSupport
        return VStack(alignment: outgoing ? .trailing : .leading, spacing: 2) {
            Text(message.text).wdFont(16)
                .padding(.horizontal, 13).padding(.vertical, 9)
                .background(outgoing ? ChatAppearance.shared.outgoingStyle : ChatAppearance.shared.incomingStyle, in: bubbleShape(outgoing: outgoing))
                .textSelection(.enabled)
            Text(message.date.formatted(date: .abbreviated, time: .shortened)).wdFont(12).foregroundStyle(WD.text2)
                .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($typing)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(WD.card, in: RoundedRectangle(cornerRadius: 20))
            Button { Task { await send() } } label: {
                WDIcon(.send, 20, weight: .bold)
                    .frame(width: 40, height: 40)
                    .background(canSend ? WD.blue : WD.card, in: Circle())
                    .foregroundStyle(canSend ? .white : WD.text2)
            }
            .disabled(!canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .padding(.bottom, 4)
        .background(WD.bg)
        .overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
    }

    private var canSend: Bool { !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.count <= 4000 }

    private func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        sending = true
        defer { sending = false }
        do {
            try await desk.send(text, topic: "other", shareAccount: false)
            draft = ""
        } catch let error as SupportError {
            failure = error.message; showFailure = true
        } catch {
            failure = SupportError.offline.message; showFailure = true
        }
    }
}

/// The row at the top of the chat list once someone has written to support.
struct SupportRow: View {
    private let desk = SupportDesk.shared

    var body: some View {
        HStack(spacing: 14) {
            SupportAvatar(size: Avatar.Size.medium.rawValue)
            VStack(spacing: 4) {
                // Whole top line as the choice, so "WD Support" is used only when the full line is wider than the row.
                ViewThatFits(in: .horizontal) {
                    titleLine("WireDog Support")
                    titleLine("WD Support")
                }
                HStack(spacing: 8) {
                    Text(desk.last?.text ?? "").wdFont(17).foregroundStyle(WD.text2).lineLimit(1)
                    Spacer(minLength: 0)
                    if desk.unread > 0 { UnreadBadge(count: desk.unread) }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func titleLine(_ name: String) -> some View {
        HStack(spacing: 6) {
            Text(name).wdFont(20, .semibold).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            VerifiedBadge(size: 17)
            Spacer(minLength: 8)
            if let last = desk.last {
                Text(last.date.formatted(date: .abbreviated, time: .omitted)).wdFont(14).foregroundStyle(WD.text2)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}
