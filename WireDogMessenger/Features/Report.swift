import SwiftUI

/// Who is being reported: someone in a chat, or someone who has only sent a request.
enum ReportTarget {
    case chat(Chat.ID)
    case request(MessageRequest)
    /// One member of a group, reported from the group's screen.
    case member(accountID: String, name: String, group: Chat.ID)
}

/// Tells WireDog about an account. Nothing is sent until the button is pressed, and the person
/// chooses whether their last messages go with it.
struct ReportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: ReportTarget
    var onDone: () -> Void

    @State private var reason: ReportReason = .spam
    @State private var note = ""
    @State private var includeMessages = true
    @State private var alsoBlock = true
    @State private var sending = false
    @State private var failure: String?
    @State private var sent = false

    private var name: String {
        switch target {
        case .chat(let id): return model.chat(id)?.shownName ?? "this person"
        case .request(let request): return request.name
        case .member(_, let name, _): return name
        }
    }

    private var messageCount: Int {
        switch target {
        case .chat(let id): return model.messagesToReport(in: id).count
        case .request: return 1
        case .member(let accountID, _, let group): return model.messagesToReport(from: accountID, in: group).count
        }
    }

    /// A request is always blocked as well. A chat can be reported on its own.
    private var blocksToo: Bool {
        if isRequest { return true }
        return alsoBlock
    }

    private var isRequest: Bool {
        if case .request = target { return true }
        return false
    }

    var body: some View {
        Group {
            if sent { confirmation } else { form }
        }
        .foregroundStyle(.white)
        .background(WD.bg.ignoresSafeArea())
    }

    private var form: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Report \(name)").wdFont(22, .bold).lineLimit(1)
                Spacer()
                NavIconButton(icon: .close, label: "Close", size: 22, color: WD.text2) { dismiss() }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            ScrollView {
                VStack(spacing: 10) {
                    Text("Why are you reporting them?")
                        .wdFont(15)
                        .foregroundStyle(WD.textSoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                    ListGroup {
                        ForEach(ReportReason.allCases) { option in
                            Button { reason = option } label: {
                                HStack {
                                    Text(option.title).wdFont(17)
                                    Spacer(minLength: 0)
                                    if reason == option { WDIcon(.check, 22).foregroundStyle(WD.blue) }
                                }
                                .listRow(minHeight: 50)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    TextField("Add a note (optional)", text: $note, axis: .vertical)
                        .lineLimit(1...4)
                        .wdFont(16)
                        .padding(.vertical, 12)
                        .wdField()
                        .padding(.horizontal, 16)
                        .onChange(of: note) { _, text in if text.count > 500 { note = String(text.prefix(500)) } }
                    ListGroup {
                        ToggleRow(title: includeMessageTitle, isOn: $includeMessages, minHeight: 56)
                        if !isRequest { ToggleRow(title: "Also block them", isOn: $alsoBlock, minHeight: 56) }
                    }
                    Footnote(text: footnote)
                    if let failure { Banner(kind: .error, text: failure, margin: 16) }
                }
                .padding(.bottom, 16)
            }
            VStack(spacing: 8) {
                Button(sending ? "Sending..." : (blocksToo ? "Block and report" : "Send report")) {
                    Task { await send() }
                }
                .buttonStyle(.wdPrimary)
                .disabled(sending)
                if failure != nil, blocksToo {
                    LinkButton(title: "Block without reporting") {
                        blockOnly()
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
    }

    private var includeMessageTitle: String {
        messageCount == 1 ? "Include their message" : "Include their last \(messageCount) messages"
    }

    private var footnote: String {
        "WireDog can't read your chats. This sends their account, your reason and note, and only the messages above if you leave that on. WireDog reviews reports; one report on its own doesn't suspend anyone."
    }

    private var confirmation: some View {
        VStack(spacing: 14) {
            Spacer()
            HeroCircle(icon: .checkCircle)
            Text("Report sent").wdFont(24, .bold)
            Text(blocksToo ? "Your report was sent to WireDog and \(name) is blocked."
                           : "Your report was sent to WireDog.")
                .wdFont(16)
                .foregroundStyle(WD.textSoft)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 290)
            Spacer()
            Button("Done") {
                dismiss()
                if blocksToo {
                    switch target {
                    case .chat(let id): model.block(chat: id)
                    case .request(let request): model.block(request)
                    case .member(let accountID, _, let group): model.block(member: accountID, in: group)
                    }
                }
                onDone()
            }
            .buttonStyle(.wdPrimary)
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        failure = nil
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            switch target {
            case .chat(let id):
                // The block waits until "Done": it removes the chat, and the screen under this one with it.
                try await model.report(chat: id, reason: reason, note: trimmed, includeMessages: includeMessages, alsoBlock: false)
            case .request(let request):
                try await model.report(request: request, reason: reason, note: trimmed, includeMessages: includeMessages, blocking: false)
            case .member(let accountID, _, let group):
                try await model.report(member: accountID, in: group, reason: reason, note: trimmed, includeMessages: includeMessages)
            }
            sent = true
        } catch AccountError.unreachable {
            AppLog.error("chat", "Report not sent: no connection")
            failure = "Couldn't reach WireDog. Check your connection and try again."
        } catch AccountError.rateLimited {
            AppLog.error("chat", "Report not sent: too many")
            failure = "You've sent several reports. Try again in a little while."
        } catch {
            AppLog.error("chat", "Report not sent: \(error)")
            failure = "WireDog couldn't accept this report. Try again, or turn off sending messages with it."
        }
    }

    private func blockOnly() {
        switch target {
        case .chat(let id): model.block(chat: id)
        case .request(let request): model.block(request)
        case .member(let accountID, _, let group): model.block(member: accountID, in: group)
        }
        dismiss()
        onDone()
    }
}
