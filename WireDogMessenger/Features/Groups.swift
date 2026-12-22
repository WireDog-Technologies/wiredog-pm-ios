import PhotosUI
import SwiftUI

/// Tap the picture to choose one from the library or the camera, then pick the part that shows. Hands back the finished
/// photo, or nil when it is taken away.
struct GroupPhotoChooser<Label: View>: View {
    var hasPhoto: Bool
    var onChoose: (Data?) -> Void
    @ViewBuilder var label: Label
    @State private var menu = false
    @State private var picking = false
    @State private var taking = false
    @State private var picked: PhotosPickerItem?
    @State private var cropping: CropRequest?
    @State private var failed = false

    var body: some View {
        Button { menu = true } label: { label }
            .buttonStyle(.plain)
            .accessibilityLabel(hasPhoto ? "Change group photo" : "Add group photo")
            .confirmationDialog("Group photo", isPresented: $menu) {
                Button("Choose from library") { picking = true }
                Button("Take a photo") { taking = true }
                if hasPhoto { Button("Remove photo", role: .destructive) { onChoose(nil) } }
                Button("Cancel", role: .cancel) {}
            }
            .photosPicker(isPresented: $picking, selection: $picked, matching: .images)
            .onChange(of: picked) { _, item in
                guard let item else { return }
                picked = nil
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        cropping = CropRequest(image: image)
                    } else { failed = true }
                }
            }
            .fullScreenCover(isPresented: $taking) {
                CameraPicker { image in cropping = CropRequest(image: image) }.ignoresSafeArea()
            }
            .fullScreenCover(item: $cropping) { request in
                AvatarCropper(image: request.image) { result in
                    cropping = nil
                    guard let result else { return }
                    if let photo = MediaPrep.avatar(from: result) { onChoose(photo) } else { failed = true }
                }
            }
            .alert("Couldn't use that photo", isPresented: $failed) { Button("OK", role: .cancel) {} }
    }
}

// MARK: - 13 New group

struct NewGroupScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router

    @State private var name: String
    @State private var selected: [Contact]
    @State private var photo: Data?

    init(name: String = "", selected: [Contact] = []) {
        _name = State(initialValue: name)
        _selected = State(initialValue: selected)
    }

    /// Only people you already chat with can be added.
    private var contacts: [Contact] { model.chats.compactMap(\.contact) }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            navigation
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 16) {
                        GroupPhotoChooser(hasPhoto: photo != nil, onChoose: { photo = $0 }) {
                            if let photo, let image = UIImage(data: photo) {
                                Image(uiImage: image).resizable().scaledToFill()
                                    .frame(width: Avatar.Size.medium.rawValue, height: Avatar.Size.medium.rawValue).clipShape(Circle())
                            } else {
                                Avatar(tone: .pine, size: .medium, icon: .camera, iconSize: 28)
                            }
                        }
                        TextField("Group name", text: $name, prompt: Text("Group name").foregroundStyle(WD.text2))
                            .wdFont(17)
                            .wdField(minHeight: 52)
                    }
                    chips
                    Text("FROM YOUR CHATS").wdFont(13).kerning(0.65).foregroundStyle(WD.text2)
                    ListGroup(margin: 0) {
                        ForEach(contacts) { contact in
                            Button { toggle(contact) } label: { row(contact) }
                                .buttonStyle(.plain)
                        }
                    }
                    Footnote(text: "Groups hold up to 100 people. You can only add people you already chat with. They get an invitation and join when they say yes.",
                             horizontal: 0)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
    }

    private var navigation: some View {
        ZStack {
            Text("New group").wdFont(17, .semibold)
            HStack {
                Button { router.pop() } label: { Text("Cancel").wdFont(17).navButtonFrame() }
                Spacer()
                Button {
                    let id = model.createGroup(name: trimmedName, members: selected, photo: photo)
                    router.popToRoot()
                    router.show(.chat(id))
                } label: {
                    Text("Create").wdFont(17, .semibold).navButtonFrame()
                }
                .disabled(trimmedName.isEmpty || selected.isEmpty)
            }
            .foregroundStyle(WD.blue)
        }
        .padding(.horizontal, 8)
        .frame(height: 48)
    }

    @ViewBuilder private var chips: some View {
        if !selected.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(selected) { contact in
                        Button { toggle(contact) } label: {
                            HStack(spacing: 6) {
                                Text(contact.shownName).wdFont(14)
                                WDIcon(.close, 14)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(WD.secondary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(contact.shownName)")
                    }
                }
            }
        }
    }

    private func row(_ contact: Contact) -> some View {
        let isOn = selected.contains { $0.id == contact.id }
        return HStack(spacing: 12) {
            Avatar(name: contact.shownName, tone: contact.tone, size: .small, photoOf: contact.accountID)
            Text(contact.shownName).wdFont(17)
            Spacer(minLength: 0)
            SelectionDot(isOn: isOn)
        }
        .listRow()
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func toggle(_ contact: Contact) {
        if let index = selected.firstIndex(where: { $0.id == contact.id }) {
            selected.remove(at: index)
        } else {
            selected.append(contact)
        }
    }
}

// MARK: - 15 Group info

extension GroupPerson: Identifiable { var id: String { accountID } }

struct GroupInfoScreen: View {
    @Environment(AppModel.self) var model
    @Environment(Router.self) var router
    let chatID: Chat.ID

    @State var confirmLeave = false
    @State var showAll = false
    @State var adding = false
    @State var renaming = false
    @State var newName = ""
    @State var removing: GroupPerson?
    @State var blocking: GroupPerson?
    @State var reporting: GroupPerson?

    var body: some View {
        if let chat = model.chat(chatID), let id = chat.groupID, let state = model.groups[id]?.state {
            content(chat, state)
        } else {
            Color.clear.wdScreen()
        }
    }

    private func content(_ chat: Chat, _ state: GroupState) -> some View {
        let admin = model.isGroupAdmin(chat)
        return VStack(spacing: 0) {
            NavBar(title: "Group info", backTitle: "Chat", onBack: router.backAction)
            ScrollView {
                VStack(spacing: 10) {
                    VStack(spacing: 6) {
                        if model.canEditInfo(of: chat) {
                            GroupPhotoChooser(hasPhoto: model.avatarImage(for: AppModel.groupPhotoKey(state.id)) != nil,
                                              onChoose: { model.setGroupPhoto($0, for: chat.id) }) {
                                Avatar(tone: chat.tone, size: .medium, icon: .users, iconSize: 32, photoOf: AppModel.groupPhotoKey(state.id))
                            }
                        } else {
                            Avatar(tone: chat.tone, size: .medium, icon: .users, iconSize: 32, photoOf: AppModel.groupPhotoKey(state.id))
                        }
                        Text(chat.title).wdFont(22, .bold).multilineTextAlignment(.center)
                        Text("Group, \(state.members.count) members").wdFont(14).foregroundStyle(WD.text2)
                        if model.canEditInfo(of: chat) {
                            Text("Tap the picture to change it").wdFont(13).foregroundStyle(WD.text2)
                            LinkButton(title: "Change name", size: 15, minHeight: 36) {
                                newName = chat.title
                                renaming = true
                            }
                        }
                    }
                    SectionHeader(title: "Members", top: 8, bottom: 0)
                    members(chat, state, admin: admin)
                    Footnote(text: "Only display names are shown here, never handles. The group exists only on its members' devices: WireDog's server holds no record of it.")
                    options(chat, state, admin: admin)
                    if admin { permissions(chat, state) }
                    ListGroup {
                        DestructiveRow(icon: .close, title: "Leave group") { confirmLeave = true }
                    }
                }
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
        .wdAlert(isPresented: $confirmLeave,
                 WDAlertContent(logID: "leave-group", title: "Leave group?",
                                message: "You won't get new messages from \(chat.title). Everyone in it is told you left.",
                                confirmTitle: "Leave")) {
            router.popToRoot()
            model.leave(group: chatID)
        }
        .alert("Change group name", isPresented: $renaming) {
            TextField("Group name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.rename(group: chatID, to: newName) }
        }
        .wdAlert(isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                 WDAlertContent(logID: "remove-member", title: removing.map { "Remove \($0.name)?" } ?? "Remove?",
                                message: "They will be told, and won't get new messages.",
                                confirmTitle: "Remove")) {
            if let person = removing { model.removeMember(person.accountID, from: chatID) }
            removing = nil
        }
        .wdAlert(isPresented: Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } }),
                 WDAlertContent(logID: "block-member", title: blocking.map { "Block \($0.name)?" } ?? "Block?",
                                message: "You won't get their messages, and they won't get yours. Their earlier messages here are removed from this device. They aren't told, and they stay in the group.",
                                confirmTitle: "Block")) {
            if let person = blocking { model.block(member: person.accountID, in: chatID) }
            blocking = nil
        }
        .sheet(item: $reporting) { person in
            ReportSheet(target: .member(accountID: person.accountID, name: person.name, group: chatID)) { reporting = nil }
                .environment(model)
        }
        .sheet(isPresented: $adding) { AddToGroupSheet(chatID: chatID).environment(model) }
    }

    private func members(_ chat: Chat, _ state: GroupState, admin: Bool) -> some View {
        let me = model.myAccountID
        let people = showAll ? state.members : Array(state.members.prefix(6))
        return ListGroup {
            ForEach(people, id: \.accountID) { person in
                HStack(spacing: 12) {
                    Avatar(name: person.name, tone: Handle.tone(for: person.accountID), size: .xs, photoOf: person.accountID)
                    Text(person.accountID == me ? "\(person.name) (you)" : person.name).wdFont(17)
                    Spacer(minLength: 0)
                    if person.role == .admin { Pill { Text("Admin") } }
                    if model.isBlocked(person.accountID) { Pill { Text("Blocked") } }
                    if person.accountID != me {
                        Menu {
                            if admin {
                                if person.role == .admin {
                                    Button("Make a member") { model.setRole(.member, for: person.accountID, in: chatID) }
                                } else {
                                    Button("Make an admin") { model.setRole(.admin, for: person.accountID, in: chatID) }
                                }
                            }
                            if !model.isBlocked(person.accountID) {
                                Button("Block \(person.name)", role: .destructive) { blocking = person }
                            }
                            Button("Report \(person.name)", role: .destructive) { reporting = person }
                            if admin { Button("Remove from group", role: .destructive) { removing = person } }
                        } label: {
                            Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).foregroundStyle(WD.text2)
                                .frame(width: 36, height: 36).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Actions for \(person.name)")
                    }
                }
                .listRow(minHeight: 48)
            }
            if state.members.count > 6, !showAll {
                Button { showAll = true } label: {
                    HStack {
                        Text("See all \(state.members.count)").wdFont(16).foregroundStyle(WD.blue)
                        Spacer()
                        WDIcon(.chevronRight, 18).foregroundStyle(WD.text2)
                    }
                    .listRow(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func options(_ chat: Chat, _ state: GroupState, admin: Bool) -> some View {
        ListGroup {
            if model.canAddMembers(to: chat) {
                NavRow(icon: .plus, title: "Add members") { adding = true }
            }
            NavRow(icon: .image, iconColor: WD.text2, title: "Media, links and files") { router.push(.chatMedia(chatID)) }
            if model.canEditInfo(of: chat) {
                NavRow(icon: .timer, iconColor: WD.text2, title: "Disappearing messages",
                       value: chat.disappearing.title) { router.push(.timer(.chat(chatID))) }
            } else {
                HStack(spacing: 12) {
                    IconTile(icon: .timer, color: WD.text2)
                    Text("Disappearing messages").wdFont(17)
                    Spacer(minLength: 0)
                    Text(chat.disappearing.title).wdFont(17).foregroundStyle(WD.text2)
                }
                .listRow()
            }
        }
    }

    /// For admins: what other members may do.
    private func permissions(_ chat: Chat, _ state: GroupState) -> some View {
        VStack(spacing: 8) {
            ListGroup {
                ToggleRow(title: "Only admins can add members", isOn: Binding(
                    get: { state.permissions.addMembers == .admins },
                    set: { model.setPermissions(GroupPermissions(addMembers: $0 ? .admins : .members, editInfo: state.permissions.editInfo), for: chatID) }))
                ToggleRow(title: "Only admins can edit the group", isOn: Binding(
                    get: { state.permissions.editInfo == .admins },
                    set: { model.setPermissions(GroupPermissions(addMembers: state.permissions.addMembers, editInfo: $0 ? .admins : .members), for: chatID) }))
            }
            Footnote(text: "Editing means the name and the disappearing-messages timer. Only admins can remove people or make others admins.")
        }
    }
}

/// Pick people you already chat with to invite. They join when they say yes.
struct AddToGroupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let chatID: Chat.ID
    @State private var selected: Set<String> = []

    private var people: [Contact] { model.chat(chatID).map(model.peopleToAdd(to:)) ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Add members").wdFont(17, .semibold)
                HStack {
                    Button("Cancel") { dismiss() }.wdFont(17).foregroundStyle(WD.blue)
                    Spacer()
                    Button("Invite") {
                        model.invite(people.filter { $0.accountID.map(selected.contains) ?? false }, to: chatID)
                        dismiss()
                    }
                    .wdFont(17, .semibold).foregroundStyle(WD.blue).disabled(selected.isEmpty)
                }
            }
            .padding(.horizontal, 16).frame(height: 52)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if people.isEmpty {
                        Footnote(text: "Everyone you chat with is already in this group, or has been invited.", horizontal: 0)
                    } else {
                        ListGroup(margin: 0) {
                            ForEach(people) { contact in
                                Button { toggle(contact) } label: {
                                    HStack(spacing: 12) {
                                        Avatar(name: contact.shownName, tone: contact.tone, size: .small, photoOf: contact.accountID)
                                        Text(contact.shownName).wdFont(17)
                                        Spacer(minLength: 0)
                                        SelectionDot(isOn: contact.accountID.map(selected.contains) ?? false)
                                    }
                                    .listRow()
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        Footnote(text: "They get an invitation, and join when they say yes. You can only invite people you already chat with.", horizontal: 0)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8)
            }
        }
        .wdScreen()
    }

    private func toggle(_ contact: Contact) {
        guard let id = contact.accountID else { return }
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }
}
