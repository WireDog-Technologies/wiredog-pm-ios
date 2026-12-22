import SwiftUI

/// What you sent when you asked someone to chat. Read only: you can't write again until they say yes.
struct SentRequestScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    let id: String

    var body: some View {
        if let request = model.sentRequests.first(where: { $0.id == id }) {
            VStack(spacing: 0) {
                header(request)
                messages(request)
                waitingNotice
            }
            .wdScreen()
        } else {
            // It was accepted or removed while this was open. If they said yes there is a chat with them now, and it opens
            // here: the person was looking at this one, so they are not sent back to the list to find it again.
            Color.clear.wdScreen().task {
                if let chat = model.chats.first(where: { $0.contact?.accountID == id && $0.groupID == nil && !$0.removed }) {
                    router.show(.chat(chat.id))
                } else {
                    router.popToRoot()
                }
            }
        }
    }

    private func header(_ request: AppModel.SentRequest) -> some View {
        HStack(spacing: 4) {
            if let back = router.backAction {
                Button(action: back) {
                    WDIcon(.chevronLeft, 22, weight: .semibold)
                        .frame(minWidth: 36, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(WD.blue)
                .accessibilityLabel("Back")
            }
            HStack(spacing: 8) {
                Avatar(name: request.name, tone: request.tone, size: .small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(request.handle).wdMono(15, .semibold).lineLimit(1).truncationMode(.middle)
                    Text(request.waitingLabel()).wdFont(13).foregroundStyle(WD.text2)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, router.isSplit ? 24 : 8)
        .padding(.trailing, 12)
        .frame(height: router.isSplit ? 68 : 60)
        .overlay(alignment: .bottom) { Rectangle().fill(WD.border).frame(height: 1) }
    }

    private func messages(_ request: AppModel.SentRequest) -> some View {
        let inset: CGFloat = router.isSplit ? 28 : 14
        return GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 4) {
                    Text(day(request.sentAt)).wdFont(13).foregroundStyle(WD.text2).padding(.vertical, 6)
                    if request.message.isEmpty {
                        Text("You sent a request without a message.")
                            .wdFont(15)
                            .foregroundStyle(WD.text2)
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 24)
                    } else {
                        MessageView(
                            message: Message(body: .text(request.message), outgoing: true,
                                             time: request.time, status: .sent),
                            width: proxy.size.width - inset * 2,
                            maxFraction: router.isSplit ? 0.56 : 0.78,
                            showStatus: true,
                            highlighted: false,
                            contactName: request.handle,
                            onVerify: {})
                    }
                }
                .padding(.horizontal, inset)
                .padding(.vertical, 10)
                .frame(minHeight: proxy.size.height, alignment: .top)
            }
        }
    }

    /// Where the message bar would be.
    private var waitingNotice: some View {
        HStack(spacing: 10) {
            Image(systemName: "paperplane").foregroundStyle(WD.text2)
            Text("Message request sent. You can message them once they accept. No answer yet? People can take a while, or may not accept. You can remove this request from the Chats list.")
                .wdFont(14)
                .foregroundStyle(WD.text2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, router.isSplit ? 18 : 34)
        .frame(maxWidth: .infinity)
        .background(WD.bg)
        .overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
    }

    private func day(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? "Today" : date.formatted(date: .abbreviated, time: .omitted)
    }
}

extension AppModel.SentRequest {
    /// "Requested", or once it has waited a while "Requested · 3 days ago". The app is never told whether a request was
    /// delivered, read or declined (that is on purpose), so all it can honestly say is how long it has been waiting.
    func waitingLabel(now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(sentAt))
        switch seconds {
        case ..<3600:
            return "Requested"
        case ..<86_400:
            let hours = Int(seconds / 3600)
            return "Requested · \(hours) hour\(hours == 1 ? "" : "s") ago"
        default:
            let days = Int(seconds / 86_400)
            return "Requested · \(days) day\(days == 1 ? "" : "s") ago"
        }
    }
}
