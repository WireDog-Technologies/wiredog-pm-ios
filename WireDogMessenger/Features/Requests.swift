import SwiftUI

// MARK: - 10a Message requests

struct RequestListScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "Message requests", backTitle: "Chats", onBack: router.backAction)
            if model.requests.isEmpty {
                EmptyStateView(icon: .users, title: "No message requests",
                               message: "When someone uses your handle to say hello, it shows up here first.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.requests) { request in
                            Button { router.push(.request(request.id)) } label: { row(request) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 8)
                }
            }
        }
        .wdScreen()
    }

    private func row(_ request: MessageRequest) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Avatar(name: request.name, tone: request.tone, icon: request.group == nil ? nil : .users, iconSize: 24,
                   photoOf: request.groupState.map { AppModel.groupPhotoKey($0.id) })
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(request.name).wdFont(17, .semibold).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(request.time).wdFont(13).foregroundStyle(WD.text2)
                }
                Text(request.preview).wdFont(15).foregroundStyle(WD.textSoft).lineLimit(1)
                AgeBadge(age: request.age, showsIcon: false, small: true).padding(.top, 2)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 10b and 16 Single request

struct RequestScreen: View {
    @Environment(AppModel.self) var model
    @Environment(Router.self) var router
    let request: MessageRequest

    @State private var reporting = false

    var body: some View {
        VStack(spacing: 0) {
            header
            messages
            actions
        }
        .wdScreen()
        .sheet(isPresented: $reporting) {
            ReportSheet(target: .request(request)) { router.popToRoot() }
                .environment(model)
                .presentationDetents([.large])
                .presentationBackground(WD.bg)
        }
    }

    // MARK: Header

    private var header: some View {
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
            Text("Message request").wdFont(17, .semibold)
            Spacer(minLength: 0)
        }
        .padding(.leading, router.isSplit ? 24 : 8)
        .padding(.trailing, 12)
        .frame(height: router.isSplit ? 68 : 60)
        .overlay(alignment: .bottom) { Rectangle().fill(WD.border).frame(height: 1) }
    }

    /// Who is asking: the photo, what they want and how old the account is.
    @ViewBuilder private var profile: some View {
        VStack(spacing: 10) {
            if let group = request.group {
                Avatar(tone: request.tone, size: .large, icon: .users, iconSize: 40,
                       photoOf: request.groupState.map { AppModel.groupPhotoKey($0.id) })
                Text(request.name).wdFont(24, .bold)
                Text("Group, \(group.memberCount) members").wdFont(14).foregroundStyle(WD.text2)
                ViewThatFits {
                    HStack(spacing: 8) { invitedBy(group) }
                    VStack(spacing: 8) { invitedBy(group) }
                }
            } else {
                Avatar(name: request.name, tone: request.tone, size: .large)
                Text("\(request.name) wants to chat").wdFont(24, .bold)
                Text("via your handle").wdFont(14).foregroundStyle(WD.text2)
                AgeBadge(age: request.age)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    @ViewBuilder private func invitedBy(_ group: MessageRequest.GroupInvite) -> some View {
        Text("Invited by \(group.invitedBy)").wdFont(14).foregroundStyle(WD.textSoft)
        AgeBadge(age: request.age)
    }

    // MARK: The message, as it will look in the chat

    private var messages: some View {
        let inset: CGFloat = router.isSplit ? 28 : 14
        return GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 6) {
                    profile
                    Text("Today").wdFont(13).foregroundStyle(WD.text2).padding(.vertical, 6)
                    // Verbatim text: no link detection until the request is accepted.
                    MessageView(
                        message: Message(body: .text(request.firstMessage), time: request.time),
                        width: proxy.size.width - inset * 2,
                        maxFraction: router.isSplit ? 0.56 : 0.78,
                        showStatus: false,
                        highlighted: false,
                        contactName: request.name,
                        onVerify: {})
                    if request.group != nil { note(.eyeOff, "Media and links stay hidden until you accept.") }
                    if request.hasLink { note(.link, "Links aren't clickable until you accept.") }
                    if request.hiddenPhotos > 0 {
                        note(.eyeOff, request.hiddenPhotos == 1 ? "1 photo hidden until you accept."
                                                                : "\(request.hiddenPhotos) photos hidden until you accept.")
                    }
                }
                .padding(.horizontal, inset)
                .padding(.vertical, 10)
                .frame(minHeight: proxy.size.height, alignment: .top)
            }
        }
    }

    private func note(_ icon: Icon, _ text: String) -> some View {
        HStack(spacing: 8) {
            WDIcon(icon, 16)
            Text(text).wdFont(13)
            Spacer(minLength: 0)
        }
        .foregroundStyle(WD.text2)
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }

    // MARK: Where the message box would be

    private var actions: some View {
        VStack(spacing: 8) {
            Button(request.group == nil ? "Accept" : "Accept and join") {
                let id = model.accept(request)
                router.popToRoot()
                router.show(.chat(id))
            }
            .buttonStyle(.wdPrimary)
            HStack(spacing: 8) {
                Button("Delete") {
                    model.delete(request)
                    router.popToRoot()
                }
                .buttonStyle(.wdSecondary)
                Button {
                    reporting = true
                } label: {
                    IconLabel(title: "Block and report", icon: .flag)
                }
                .buttonStyle(.wdDestructive)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, router.isSplit ? 18 : 34)
        .background(WD.bg)
        .overlay(alignment: .top) { Rectangle().fill(WD.border).frame(height: 1) }
    }
}
