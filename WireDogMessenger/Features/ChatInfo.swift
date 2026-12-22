import SwiftUI

// MARK: - 12 Chat info

struct ChatInfoScreen: View {
    @Environment(AppModel.self) var model
    @Environment(Router.self) var router
    let chatID: Chat.ID

    @State var editingNickname = false
    @State var nickname = ""
    @State var confirmBlock = false
    @State var reporting = false
    @State var confirmClear = false
    @State var choosingMute = false

    var body: some View {
        if let chat = model.chat(chatID), let contact = chat.contact {
            content(chat, contact)
        } else {
            Color.clear.wdScreen()
        }
    }

    private func content(_ chat: Chat, _ contact: Contact) -> some View {
        VStack(spacing: 0) {
            NavBar(title: "Chat info", backTitle: "Chat", onBack: router.backAction)
            ScrollView {
                VStack(spacing: 12) {
                    identity(chat, contact)
                    nicknameSection(contact)
                    trustSection(chat, contact)
                    settingsSection(chat)
                    ListGroup {
                        DestructiveRow(icon: .trash, title: "Clear chat") { confirmClear = true }
                        DestructiveRow(icon: .block, title: "Block \(contact.shownName)") { confirmBlock = true }
                        DestructiveRow(icon: .flag, title: "Report") { reporting = true }
                    }
                }
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
        .alert("Nickname", isPresented: $editingNickname) {
            TextField("Nickname", text: $nickname)
            Button("Save") {
                model.updateContact(in: chatID) {
                    $0.nickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only you can see this.")
        }
        .wdAlert(isPresented: $confirmBlock,
                 WDAlertContent(logID: "block", title: "Block \(contact.shownName)?",
                                message: "They can't message or call you, and they won't be told. The chat is removed from this device.",
                                confirmTitle: "Block")) {
            router.popToRoot()
            model.block(chat: chatID)
        }
        .bottomSheet(isPresented: $choosingMute) { MuteSheet(chatID: chatID) { choosingMute = false } }
        .wdAlert(isPresented: $confirmClear,
                 WDAlertContent(logID: "clear-chat", title: "Clear this chat?",
                                message: "Every message in this chat is removed from this device. \(contact.shownName) keeps their copies. This can't be undone.",
                                confirmTitle: "Clear Chat")) {
            model.clearChat(chatID)
        }
        .sheet(isPresented: $reporting) {
            ReportSheet(target: .chat(chatID)) {
                // If they were blocked too, the chat is gone.
                if model.chat(chatID) == nil { router.popToRoot() }
            }
            .environment(model)
            .presentationDetents([.large])
            .presentationBackground(WD.bg)
        }
    }

    private func identity(_ chat: Chat, _ contact: Contact) -> some View {
        VStack(spacing: 6) {
            Avatar(name: contact.shownName, tone: chat.tone, size: .medium, photoOf: contact.accountID)
            Text(contact.shownName).wdFont(22, .bold)
            if !contact.nickname.isEmpty {
                Text(contact.name).wdFont(14).foregroundStyle(WD.text2)
            }
        }
        .padding(.top, 2)
    }

    private func nicknameSection(_ contact: Contact) -> some View {
        VStack(spacing: 6) {
            ListGroup {
                Button {
                    nickname = contact.nickname
                    editingNickname = true
                } label: {
                    HStack(spacing: 12) {
                        Text("Nickname").wdFont(14).foregroundStyle(WD.text2).frame(minWidth: 78, alignment: .leading)
                        Text(contact.nickname.isEmpty ? "Add a nickname" : contact.nickname)
                            .wdFont(17)
                            .foregroundStyle(contact.nickname.isEmpty ? WD.text2 : .white)
                        Spacer(minLength: 0)
                        WDIcon(.edit, 18).foregroundStyle(WD.text2)
                    }
                    .listRow(minHeight: 56)
                }
                .buttonStyle(.plain)
            }
            Footnote(text: "Only you can see this.")
        }
    }

    private func trustSection(_ chat: Chat, _ contact: Contact) -> some View {
        ListGroup {
            HStack(spacing: 12) {
                IconTile(icon: .user, color: WD.text2)
                Text("Account age").wdFont(17)
                Spacer(minLength: 0)
                AgeBadge(age: contact.age, text: contact.age.shortLabel, showsIcon: false)
            }
            .listRow()

            if contact.safetyNumberChanged {
                HStack(spacing: 12) {
                    IconTile(icon: .lock, color: WD.yellow)
                    Text("\(contact.shownName)'s safety number didn't match what this device has. Check it with them before sharing anything private.").wdFont(15)
                    Spacer(minLength: 0)
                }
                .listRow()
            } else if let since = contact.keySince {
                HStack(spacing: 12) {
                    IconTile(icon: .lock, color: WD.text2)
                    Text("Encryption key unchanged since \(since.formatted(date: .abbreviated, time: .omitted))").wdFont(15)
                    Spacer(minLength: 0)
                }
                .listRow()
            }

            TransparencyRow(status: model.transparencyStatus(for: contact.accountID))

            Button { router.push(.safetyNumber(chat.id)) } label: {
                HStack(spacing: 12) {
                    IconTile(icon: .shield, color: contact.verified ? WD.green : WD.text2)
                    Text("Verify safety number").wdFont(17)
                    Spacer(minLength: 0)
                    if contact.verified {
                        Text("Verified").wdFont(13, .semibold).foregroundStyle(WD.green)
                    }
                    WDIcon(.chevronRight, 18).foregroundStyle(WD.text2)
                }
                .listRow()
            }
            .buttonStyle(.plain)
        }
    }

    /// "Off", "Always", or when a timed mute ends.
    private func muteValue(_ chat: Chat) -> String {
        guard chat.muted else { return "Off" }
        guard let until = chat.mutedUntil else { return "Always" }
        return "Until " + until.formatted(Calendar.current.isDateInToday(until) ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day().hour().minute())
    }

    private func settingsSection(_ chat: Chat) -> some View {
        ListGroup {
            NavRow(icon: .image, iconColor: WD.text2, title: "Media, links and files") { router.push(.chatMedia(chatID)) }
            NavRow(icon: .timer, iconColor: WD.text2, title: "Disappearing messages",
                   value: chat.disappearing.title) { router.push(.timer(.chat(chatID))) }
            NavRow(icon: .mute, iconColor: WD.text2, title: "Mute", value: muteValue(chat)) { choosingMute = true }
        }
    }
}

// MARK: - 12b Verify safety number

struct SafetyNumberScreen: View {
    @Environment(AppModel.self) var model
    @Environment(Router.self) var router
    let chatID: Chat.ID
    /// Digits to show instead of real ones, for the screen gallery.
    var sampleDigits: [String]? = nil
    /// Opened from the line about an unfinished check.
    var fromKeyCheck = false
    /// A member of the group `chatID`, when there is no chat with them.
    var memberID: String? = nil

    @State private var number: SafetyNumber?
    @State private var scanning = false
    @State private var mismatch = false
    @State private var saidNoMatch = false
    @State private var memberScanMatched = false

    /// Who this screen is about: the person of a chat, or a group member.
    private var subject: Contact? {
        guard let chat = model.chat(chatID) else { return nil }
        guard let memberID else { return chat.contact }
        var member = Contact(accountID: memberID, name: model.keyWarningName(memberID) ?? "Someone", tone: Handle.tone(for: memberID), age: .unknown)
        member.safetyNumberChanged = true
        member.verified = memberScanMatched
        return member
    }

    var body: some View {
        if let contact = subject {
            content(contact)
                .task { number = memberID.map { model.safetyNumber(ofAccount: $0) } ?? model.safetyNumber(for: chatID) }
        } else {
            Color.clear.wdScreen()
        }
    }

    private var digits: [String]? { sampleDigits ?? number?.digits }

    private func content(_ contact: Contact) -> some View {
        VStack(spacing: 0) {
            NavBar(title: "Verify \(contact.shownName)", backTitle: "Back", onBack: router.backAction)
            FillScroll {
                VStack(spacing: 14) {
                    if fromKeyCheck && !contact.verified {
                        Banner(kind: .info,
                               text: "WireDog couldn't finish its automatic check on this chat. Compare this number with \(contact.shownName) to be sure nobody is in between.",
                               margin: 0)
                    }
                    if contact.safetyNumberChanged && !contact.verified {
                        Banner(kind: .warning,
                               text: "\(contact.shownName)'s safety number didn't match what this device has. Check it with them before sharing anything private.",
                               margin: 0)
                    }
                    if mismatch {
                        Banner(kind: .error,
                               text: "That code is not the same. Don't mark them as verified. Compare the numbers another way.",
                               margin: 0)
                    }
                    if let digits {
                        if let number { QRCard(payload: number.qrPayload, side: 208) } else { QRCard(payload: "sample", side: 208) }
                        Text("Scan this on their device, or compare the numbers in person or on a call. If they match, nobody is listening in between.")
                            .wdFont(14)
                            .lineSpacing(3)
                            .foregroundStyle(WD.text2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 300)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 8) {
                            ForEach(Array(digits.enumerated()), id: \.offset) { _, group in Text(group).wdMono(19) }
                        }
                        .padding(.top, 2)
                    } else {
                        Text("There is no safety number yet. It appears once you have sent or received a message in this chat.")
                            .wdFont(16)
                            .lineSpacing(4)
                            .foregroundStyle(WD.textSoft)
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 40)
                    }
                    Spacer(minLength: 0)
                    actions(contact)
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 36)
            }
        }
        .wdScreen()
        .fullScreenCover(isPresented: $scanning) {
            ScannerScreen(title: "Scan their code",
                          message: "Point your camera at the code on their device.",
                          onClose: { scanning = false },
                          onScanned: { code in
                              scanning = false
                              if number?.matches(code) == true {
                                  mismatch = false
                                  saidNoMatch = false
                                  markVerified()
                              } else {
                                  mismatch = true
                              }
                          })
        }
    }

    private func markVerified() {
        if let memberID {
            memberScanMatched = true
            model.setKeyVerified(ofAccount: memberID)
        } else {
            model.setVerified(true, for: chatID)
        }
    }

    @ViewBuilder private func actions(_ contact: Contact) -> some View {
        if digits != nil {
            if contact.verified {
                Pill(background: WD.green.opacity(0.15)) {
                    WDIcon(.checkCircle, 18)
                    Text("Verified")
                }
                .foregroundStyle(WD.green)
                if memberID == nil {
                    Button("Mark as not verified") { model.setVerified(false, for: chatID) }.buttonStyle(.wdSecondary)
                }
            } else {
                Button("Scan their code") { scanning = true }.buttonStyle(.wdPrimary)
                if memberID == nil {
                    Button("Mark as verified") { saidNoMatch = false; markVerified() }.buttonStyle(.wdSecondary)
                }
                // The answer appears where the button was, so it is in view on a small screen.
                if fromKeyCheck && saidNoMatch {
                    Banner(kind: .error, text: "Don't share anything private in this chat. Contact support.", margin: 0)
                    Button("Contact support") { router.show(.supportChat) }.buttonStyle(.wdPrimary)
                } else if fromKeyCheck {
                    Button("They don't match") { saidNoMatch = true }.buttonStyle(.wdSecondary)
                }
            }
        }
        if fromKeyCheck && !contact.verified {
            LinkButton(title: "Not now", size: 16, minHeight: 44) {
                model.dismissKeyCheckLine(chatID)
                router.backAction?()
            }
        }
    }
}
