import SwiftUI

// MARK: - Message info

/// One message on a page of its own: who sent it, exactly when, how far it got, and in a group who has it.
struct MessageInfoScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    let chatID: Chat.ID
    let messageID: Message.ID

    var body: some View {
        if let chat = model.chat(chatID), let message = chat.messages.first(where: { $0.id == messageID }) {
            content(chat, message)
        } else {
            Color.clear.wdScreen()
        }
    }

    // MARK: Who

    private struct Person: Identifiable {
        let id: String
        let name: String
        let tone: AvatarTone
        let photoOf: String?
    }

    private func sender(_ chat: Chat, _ message: Message) -> Person? {
        if message.outgoing { return nil }
        if let sender = message.sender { return Person(id: message.senderID ?? sender.name, name: sender.name, tone: sender.tone, photoOf: message.senderID) }
        guard let contact = chat.contact else { return Person(id: chat.title, name: chat.shownName, tone: chat.tone, photoOf: nil) }
        return Person(id: contact.accountID ?? contact.shownName, name: contact.shownName, tone: contact.tone, photoOf: contact.accountID)
    }

    /// Where each person has got to with a message of ours. With read receipts off, "read" is not shown as it was not told.
    private func recipients(_ chat: Chat, _ message: Message) -> [(status: MessageStatus?, people: [Person])] {
        var entries: [(Person, MessageStatus?)] = []
        if chat.isGroup {
            entries = model.memberStatuses(of: message, in: chat).map {
                (Person(id: $0.person.accountID, name: $0.person.name, tone: Handle.tone(for: $0.person.accountID), photoOf: $0.person.accountID), $0.status)
            }
        } else if let contact = chat.contact {
            entries = [(Person(id: contact.accountID ?? contact.shownName, name: contact.shownName, tone: contact.tone, photoOf: contact.accountID), message.status)]
        }
        func shown(_ status: MessageStatus?) -> MessageStatus? { status == .read && !model.readReceipts ? .delivered : status }
        let order: [MessageStatus?] = [.read, .delivered, .sent, nil, .failed]
        return order.compactMap { wanted in
            let people = entries.filter { shown($0.1) == wanted || (wanted == nil && shown($0.1) == .sending) }.map(\.0)
            return people.isEmpty ? nil : (wanted, people)
        }
    }

    // MARK: Layout

    private func content(_ chat: Chat, _ message: Message) -> some View {
        VStack(spacing: 0) {
            NavBar(title: "Message info", backTitle: "Chat", onBack: router.backAction)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    messageCard(message)
                    if let from = sender(chat, message) { fromSection(from) }
                    if message.outgoing { recipientSections(chat, message) }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
    }

    /// The message as it looks in the chat, with when it was sent or received under it.
    private func messageCard(_ message: Message) -> some View {
        // Only the words (or what the files are) are drawn here: a picture or a voice note is named, not played.
        var shown = message
        shown.quote = nil
        shown.linkPreview = nil
        if case .text(let text) = message.body, text.isEmpty, !message.attachments.isEmpty {
            shown.body = .text(AttachmentPointer.summary(of: message.attachments.map(\.pointer)))
        }
        shown.attachments = []
        let exact = message.sentAt?.formatted(date: .complete, time: .standard) ?? message.time
        return VStack(alignment: .leading, spacing: 16) {
            MessageView(message: shown, width: 330, maxFraction: 1, showStatus: true, chatID: nil)
                .frame(maxWidth: .infinity, alignment: message.outgoing ? .trailing : .leading)
            (Text(message.outgoing ? "Sent " : "Received ").fontWeight(.semibold) + Text(exact))
                .wdFont(15)
                .textSelection(.enabled)
            if message.edited {
                (Text("Edited ").fontWeight(.semibold) + Text(message.editCount == 1 ? "once" : "\(message.editCount) times"))
                    .wdFont(15)
            }
            // How long it lasts, and when it goes once its clock has started: this is where the time is, not on the message.
            if let seconds = message.expiresIn {
                (Text("Disappears ").fontWeight(.semibold)
                    + Text(message.expiresAt.map { "at " + $0.formatted(date: .abbreviated, time: .shortened) }
                           ?? "\(DisappearingTimer(seconds: seconds).label) after it is seen"))
                    .wdFont(15)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WD.card, in: RoundedRectangle(cornerRadius: 22))
        .padding(.top, 8)
    }

    private func fromSection(_ person: Person) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("From").wdFont(17, .semibold).foregroundStyle(WD.text2).padding(.horizontal, 4)
            personRow(person, trailing: nil)
        }
    }

    @ViewBuilder private func recipientSections(_ chat: Chat, _ message: Message) -> some View {
        let groups = recipients(chat, message)
        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title(for: group.status)).wdFont(17, .semibold).foregroundStyle(WD.text2)
                    Spacer(minLength: 0)
                    if let status = group.status, status != .failed { StatusChecks(status: status) }
                }
                .padding(.horizontal, 4)
                VStack(spacing: 2) {
                    ForEach(group.people) { personRow($0, trailing: nil) }
                }
            }
        }
        if !model.readReceipts {
            Text("You have read receipts turned off, so you can't see who has read it, and nobody sees when you read theirs.")
                .wdFont(13).foregroundStyle(WD.text2).padding(.horizontal, 4)
        }
        if chat.isGroup && groups.isEmpty {
            Text("No one else is in this group.").wdFont(15).foregroundStyle(WD.text2).padding(.horizontal, 4)
        }
    }

    private func title(for status: MessageStatus?) -> String {
        switch status {
        case .read?: return "Read by"
        case .delivered?: return "Delivered to"
        case .sent?: return "Sent to"
        case .failed?: return "Not sent to"
        default: return "Waiting for"
        }
    }

    private func personRow(_ person: Person, trailing: String?) -> some View {
        HStack(spacing: 14) {
            Avatar(name: person.name, tone: person.tone, size: .small, photoOf: person.photoOf)
            Text(person.name).wdFont(17).lineLimit(1)
            Spacer(minLength: 0)
            if let trailing { Text(trailing).wdFont(15).foregroundStyle(WD.text2) }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WD.card, in: RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}
