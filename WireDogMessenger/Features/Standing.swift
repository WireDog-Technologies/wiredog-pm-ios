import SwiftUI

// MARK: - Where an account stands

/// What the server says about this account: fine, suspended for a while, or banned.
enum AccountStanding: Equatable {
    case ok
    case suspended(reason: String, until: Date)
    case banned(reason: String, deleteOn: String?)

    /// The reason in words a person can read.
    static func reasonText(_ reason: String) -> String {
        switch reason {
        case "spam": return "spam"
        case "scam": return "scams or fraud"
        case "harassment": return "harassment or threats"
        case "illegal": return "illegal content"
        default: return "breaking WireDog's Terms"
        }
    }
}

/// What the phone keeps once it has seen that the account was banned. It stays after the server deletes the account a week
/// later, so the person is still told why instead of seeing a sign-out. It lives in this phone's Keychain only and is never
/// sent anywhere. Choosing "Erase this phone's data" is what removes it.
struct BanNote: Codable, Equatable {
    var reason: String
    var deleteOn: String?
    var date: Date

    static func load(from store: SecretStore) -> BanNote? {
        (try? store.load()).flatMap { $0 }.flatMap { try? JSONDecoder().decode(BanNote.self, from: $0) }
    }

    func save(to store: SecretStore) {
        if let data = try? JSONEncoder().encode(self) { try? store.save(data) }
    }
}

@MainActor
protocol StandingFetching {
    func fetch() async throws -> AccountStanding
}

@MainActor
struct ServerStanding: StandingFetching {
    let accounts: ServerAccounts
    var deviceTokens: DeviceTokenSource = NoDeviceTokens()

    func fetch() async throws -> AccountStanding {
        guard let account = try accounts.savedAccount(), account.accountID != nil else { throw AccountError.noAccount }
        struct Answer: Decodable { var state: String; var reason: String?; var until: String?; var deleteOn: String?; var deviceFlag: String? }
        var data = try await accounts.send("GET", "v1/account/status", body: nil, as: account)
        var answer = try JSONDecoder().decode(Answer.self, from: data)
        // A banned account's device is marked through Apple the next time it connects: the server asks for a device token, the
        // phone makes one, and asks again. The token is used once and kept by no one.
        if answer.state == "banned", answer.deviceFlag == "needed", let device = await deviceTokens.token() {
            let (status, again) = try await accounts.request("GET", "v1/account/status", body: nil, as: account,
                                                             headers: ["Device-Check-Token": device.token, "Device-Check-Sandbox": device.sandbox ? "1" : "0"])
            if (200..<300).contains(status), let next = try? JSONDecoder().decode(Answer.self, from: again) { answer = next; data = again }
        }
        switch answer.state {
        case "banned": return .banned(reason: answer.reason ?? "other", deleteOn: answer.deleteOn)
        case "suspended":
            let until = answer.until.flatMap { ISO8601DateFormatter.withFraction.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
            return .suspended(reason: answer.reason ?? "other", until: until ?? Date().addingTimeInterval(86_400))
        default: return .ok
        }
    }
}

private extension ISO8601DateFormatter {
    static let withFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

extension AppModel {
    /// Asks the server how this account stands. Quiet when offline: what is known stays.
    func refreshStanding() async {
        guard phase == .main, let service = standingService else { return }
        do {
            apply(standing: try await service.fetch())
        } catch let error as AccountError where error == .signedOut || error == .unauthorized {
            // If it was a ban, the note is already saved and the screen stays.
            signInWasRefused(error)
        } catch {
            AppLog.error("account", "Couldn't check the account's standing: \(type(of: error))")
        }
    }

    func apply(standing new: AccountStanding) {
        standing = new
        switch new {
        case .banned(let reason, let deleteOn):
            let note = BanNote(reason: reason, deleteOn: deleteOn, date: ban?.date ?? Date())
            if ban != note { AppLog.info("account", "This account is banned") }
            ban = note
            note.save(to: banStore)
        case .ok, .suspended:
            // A ban that staff lifted: the account answers again, so the screen goes.
            if ban != nil {
                ban = nil
                try? banStore.delete()
                AppLog.info("account", "The ban was lifted")
            }
            if case .suspended = new { AppLog.info("account", "This account is suspended") }
        }
    }

    /// "Erase this phone's data" on the ban screen: everything here goes, and so does the note.
    func eraseAfterBan() {
        ban = nil
        standing = .ok
        try? banStore.delete()
        finishMovingAway()
    }

    /// Why a suspended account can't send, in a sentence, or nil when it can.
    var suspensionNote: String? {
        guard case .suspended(_, let until) = standing, until > Date() else { return nil }
        return "Your account is suspended until \(until.formatted(date: .abbreviated, time: .omitted)), so you can't send messages. You can still read your chats."
    }
}

// MARK: - Screens

/// A suspension, at the top of the chat list.
struct SuspendedBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if case .suspended(let reason, let until) = model.standing, until > Date() {
            HStack(alignment: .top, spacing: 10) {
                WDIcon(.warning, 22).foregroundStyle(WD.yellow).padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your account is suspended").wdFont(15, .semibold)
                    Text("Until \(until.formatted(date: .abbreviated, time: .omitted)), for \(AccountStanding.reasonText(reason)). You can read your chats, but you can't send messages, start chats or call.")
                        .wdFont(14).foregroundStyle(WD.textSoft)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(WD.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Shown over everything once the account is banned, and after the server has deleted it. The person can appeal, anonymously
/// through the support chat, or erase this phone's data to leave.
struct BannedScreen: View {
    @Environment(AppModel.self) private var model
    private let desk = SupportDesk.shared
    @State private var appeal = ""
    @State private var sending = false
    @State private var failure: String?
    @State private var confirmErase = false
    @FocusState private var typing: Bool

    private var note: BanNote { model.ban ?? BanNote(reason: "other", deleteOn: nil, date: Date()) }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Spacer(minLength: 24)
                HeroCircle(icon: .block, color: WD.redText, background: WD.red.opacity(0.16))
                Text("Your account has been banned").wdFont(26, .bold).multilineTextAlignment(.center)
                Text("It was banned for \(AccountStanding.reasonText(note.reason)).")
                    .wdFont(17).foregroundStyle(WD.textSoft).multilineTextAlignment(.center)
                Text(note.deleteOn.map { "You can't send or receive messages. Your account will be deleted on \($0)." }
                     ?? "You can't send or receive messages. Your account has been deleted.")
                    .wdFont(15).foregroundStyle(WD.text2).multilineTextAlignment(.center)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Think this is a mistake?").wdFont(17, .semibold)
                    Text("Write to WireDog. It isn't linked to your account, and a reply appears below.")
                        .wdFont(14).foregroundStyle(WD.text2)
                    ForEach(desk.messages) { message in
                        Text(message.text).wdFont(15)
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(message.fromSupport ? WD.card : WD.blue.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                            .frame(maxWidth: .infinity, alignment: message.fromSupport ? .leading : .trailing)
                    }
                    TextField("Your message", text: $appeal, axis: .vertical)
                        .lineLimit(2...6)
                        .focused($typing)
                        .padding(12)
                        .background(WD.card, in: RoundedRectangle(cornerRadius: 12))
                    if let failure { Text(failure).wdFont(14).foregroundStyle(WD.redText) }
                    Button(sending ? "Sending..." : "Send appeal") { Task { await sendAppeal() } }
                        .buttonStyle(.wdPrimary)
                        .disabled(sending || appeal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(16)
                .background(WD.card.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))

                LinkButton(title: "Erase this device's data") { confirmErase = true }
                    .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WD.bg.ignoresSafeArea())
        .foregroundStyle(.white)
        .task {
            await desk.check()
        }
        .refreshable { await desk.check() }
        .wdAlert(isPresented: $confirmErase,
                 WDAlertContent(logID: "erase-device", title: "Erase this device's data?",
                                message: "Everything WireDog holds on this device is erased, including your chats and keys. The ban stays on record with WireDog. This can't be undone.",
                                confirmTitle: "Erase")) {
            model.eraseAfterBan()
        }
    }

    private func sendAppeal() async {
        typing = false
        sending = true
        defer { sending = false }
        failure = nil
        do {
            try await desk.send(appeal.trimmingCharacters(in: .whitespacesAndNewlines), topic: "other", shareAccount: false)
            appeal = ""
        } catch let error as SupportError {
            failure = error.message
        } catch {
            failure = SupportError.offline.message
        }
    }
}

/// A marked device can't make an account. The person can ask for a review through the anonymous support chat, and once
/// staff approve it the phone clears the mark itself.
struct DeviceBlockedScreen: View {
    @Environment(AppModel.self) private var model
    private let desk = SupportDesk.shared
    @State private var message = ""
    @State private var sending = false
    @State private var failure: String?
    @State private var clearing = false
    @State private var cleared = false
    @FocusState private var typing: Bool

    private var requested: Bool { desk.deviceReview != nil }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Spacer(minLength: 24)
                HeroCircle(icon: cleared ? .checkCircle : .block, color: cleared ? WD.green : WD.redText,
                           background: (cleared ? WD.green : WD.red).opacity(0.16))
                Text(cleared ? "This device is cleared" : "This device can't create an account")
                    .wdFont(26, .bold).multilineTextAlignment(.center)
                Text(cleared
                     ? "You can create a WireDog account on this device again."
                     : "A WireDog account that was used on this device was banned, so this device can't make a new one. If this is a mistake, you can ask for a review. It isn't linked to your account.")
                    .wdFont(16).foregroundStyle(WD.textSoft).multilineTextAlignment(.center)

                if cleared {
                    Button("Continue") { model.deviceBlocked = false }.buttonStyle(.wdPrimary)
                } else if desk.deviceReview == "approved" {
                    VStack(spacing: 10) {
                        Text("Your review was approved.").wdFont(17, .semibold)
                        Button(clearing ? "Clearing..." : "Clear this device") { Task { await clear() } }
                            .buttonStyle(.wdPrimary).disabled(clearing)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(requested ? "Your review request is with WireDog." : "Ask for a review").wdFont(17, .semibold)
                        Text(requested ? "Check back here. This screen updates when it is approved."
                                       : "Say what happened. Don't include your name or anything private.")
                            .wdFont(14).foregroundStyle(WD.text2)
                        ForEach(desk.messages) { item in
                            Text(item.text).wdFont(15)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .background(item.fromSupport ? WD.card : WD.blue.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                                .frame(maxWidth: .infinity, alignment: item.fromSupport ? .leading : .trailing)
                        }
                        TextField("Your message", text: $message, axis: .vertical)
                            .lineLimit(2...6).focused($typing)
                            .padding(12).background(WD.card, in: RoundedRectangle(cornerRadius: 12))
                        Button(sending ? "Sending..." : "Send") { Task { await send() } }
                            .buttonStyle(.wdPrimary)
                            .disabled(sending || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(16)
                    .background(WD.card.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
                }
                if let failure { Text(failure).wdFont(14).foregroundStyle(WD.redText).multilineTextAlignment(.center) }
                if !cleared { LinkButton(title: "Back") { model.deviceBlocked = false }.padding(.top, 4) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WD.bg.ignoresSafeArea())
        .foregroundStyle(.white)
        .task {
            while !Task.isCancelled {
                await desk.check()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    private func send() async {
        typing = false
        sending = true
        defer { sending = false }
        failure = nil
        do {
            try await desk.send(message.trimmingCharacters(in: .whitespacesAndNewlines), topic: "other", shareAccount: false, deviceReview: true)
            message = ""
            await desk.check()
        } catch let error as SupportError {
            failure = error.message
        } catch {
            failure = SupportError.offline.message
        }
    }

    private func clear() async {
        clearing = true
        defer { clearing = false }
        failure = nil
        if await desk.clearDevice(tokens: AppDeviceTokens()) { cleared = true }
        else { failure = "Couldn't clear this device right now. Try again in a little while." }
    }
}
