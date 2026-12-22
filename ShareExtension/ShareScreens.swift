import SwiftUI
import UIKit

/// What the share window shows: the lock, who gets it, then a look at it with a message, and send.
struct ShareRoot: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        ZStack {
            WD.bg.ignoresSafeArea()
            switch model.stage {
            case .loading: ProgressView().tint(.white)
            case .notice(let text): ShareNotice(text: text) { model.cancel() }
            case .locked(let usesPIN):
                if usesPIN { SharePINScreen(model: model) } else { ShareLockScreen(model: model) }
            case .choosing, .sending:
                if model.previewing { SharePreview(model: model).transition(.move(edge: .trailing)) }
                else { ShareRecipients(model: model).transition(.move(edge: .leading)) }
            }
        }
        .foregroundStyle(.white)
        .tint(WD.blue)
        .animation(.easeOut(duration: 0.25), value: model.previewing)
        .preferredColorScheme(.dark)
    }
}

private struct CloseButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            WDIcon(.close, 20).frame(width: 52, height: 52).background(WD.card, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Cancel")
    }
}

private struct ShareNotice: View {
    let text: String
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            HStack { Spacer(); CloseButton(action: onClose) }.padding(.horizontal, 16).padding(.top, 14)
            Spacer()
            Image("LogoMessenger").resizable().scaledToFit().frame(width: 120, height: 120).accessibilityHidden(true)
            Text(text).wdFont(17).multilineTextAlignment(.center).padding(.horizontal, 32)
            Spacer()
        }
    }
}

// MARK: - Lock

private struct ShareLockScreen: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        ZStack {
            Image("LogoMessenger").resizable().scaledToFit().frame(width: 200, height: 200)
                .accessibilityLabel("WireDog Private Messenger, locked")
            VStack {
                HStack { Spacer(); CloseButton { model.cancel() } }.padding(.horizontal, 16).padding(.top, 14)
                Spacer()
                if model.failedToUnlock {
                    Button { Task { await model.unlockWithDevice() } } label: {
                        Text("Unlock").wdFont(17, .semibold).foregroundStyle(WD.linkGradient).frame(minWidth: 44, minHeight: 48)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 32)
                }
            }
        }
    }
}

private struct SharePINScreen: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                HStack {
                    Button("Cancel") { model.cancel() }.wdFont(17).foregroundStyle(WD.blue)
                    Spacer()
                }
                .frame(height: 44)
                Image("LogoMessenger").resizable().scaledToFit().frame(width: 90, height: 90).accessibilityHidden(true)
                Text("Enter your PIN").wdFont(24, .bold)
                if !model.pinMessage.isEmpty {
                    Text(model.pinMessage).wdFont(14).foregroundStyle(WD.redText).multilineTextAlignment(.center).frame(maxWidth: 300)
                }
                PINPad(entry: $model.pinEntry, length: model.pinLength)
                // Only for a PIN saved before the number of digits was kept: it has to be sent by hand.
                if model.pinLength == nil {
                    Button { model.submitPIN() } label: {
                        Text("OK").wdFont(17, .semibold).foregroundStyle(WD.ink)
                            .frame(maxWidth: 360, minHeight: 50).background(WD.blue, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.pinEntry.count < AppPIN.shortest)
                }
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: model.pinEntry) { _, now in
            guard let length = model.pinLength, now.count == length else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(120))
                if model.pinEntry.count == length { model.submitPIN() }
            }
        }
    }
}

// MARK: - Who gets it

private struct ShareAvatar: View {
    let destination: ShareDestination
    let photo: UIImage?

    var body: some View {
        Circle()
            .fill(destination.tone.color)
            .frame(width: 48, height: 48)
            .overlay {
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFill().frame(width: 48, height: 48).clipShape(Circle())
                } else {
                    switch destination.kind {
                    case .notes: WDIcon(.edit, 22)
                    case .group: WDIcon(.users, 22)
                    case .person: Text(String(destination.name.prefix(1)).uppercased()).font(.system(size: 18, weight: .bold))
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

private struct ShareRecipients: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Choose Recipients").wdFont(20, .semibold)
                HStack { Spacer(); CloseButton { model.cancel() } }
            }
            .padding(.horizontal, 16).padding(.top, 14)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(WD.text2)
                TextField("Search", text: $model.query).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            .padding(.horizontal, 16).frame(height: 48)
            .background(WD.card, in: Capsule())
            .padding(.horizontal, 16).padding(.vertical, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recent Chats").wdFont(20, .semibold).foregroundStyle(WD.text2).padding(.horizontal, 20).padding(.top, 8)
                    let chats = model.destinations
                    if chats.isEmpty {
                        Text(model.query.isEmpty ? "No chats yet." : "No chats found").wdFont(16).foregroundStyle(WD.text2)
                            .frame(maxWidth: .infinity).padding(.top, 30)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(chats) { chat in
                                row(chat)
                                if chat.id != chats.last?.id { Rectangle().fill(WD.border).frame(height: 1).padding(.leading, 74) }
                            }
                        }
                        .background(WD.card, in: RoundedRectangle(cornerRadius: 24))
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 20)
            }
            bottomBar
        }
    }

    private func row(_ chat: ShareDestination) -> some View {
        let on = model.chosen.contains(chat.id)
        return Button {
            if let index = model.chosen.firstIndex(of: chat.id) { model.chosen.remove(at: index) } else { model.chosen.append(chat.id) }
        } label: {
            HStack(spacing: 14) {
                ShareAvatar(destination: chat, photo: chat.accountID.flatMap { model.photos[$0] })
                Text(chat.name).wdFont(18).lineLimit(1)
                Spacer(minLength: 8)
                ZStack {
                    Circle().strokeBorder(on ? WD.blue : WD.text2, lineWidth: 2)
                    if on { Circle().fill(WD.blue); WDIcon(.check, 14, weight: .bold).foregroundStyle(.white) }
                }
                .frame(width: 30, height: 30)
            }
            .padding(.horizontal, 16).frame(height: 66).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var bottomBar: some View {
        let none = model.chosen.isEmpty
        return HStack {
            Text(none ? "Choose a recipient" : model.chosenNames)
                .wdFont(18).foregroundStyle(none ? WD.text2 : .white).lineLimit(1)
            Spacer(minLength: 12)
            Button { model.previewing = true } label: {
                WDIcon(.send, 24, weight: .semibold).rotationEffect(.degrees(90))
                    .foregroundStyle(none ? WD.text2 : WD.ink)
                    .frame(width: 56, height: 56).background(none ? WD.card : WD.blue, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(none)
            .accessibilityLabel("Continue")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(WD.secondary)
    }
}

// MARK: - A look at it, then send

private struct SharePreview: View {
    @ObservedObject var model: ShareModel
    @FocusState private var focused: Bool

    private var sending: Bool { model.stage == .sending }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button { model.previewing = false } label: {
                        WDIcon(.chevronLeft, 20).frame(width: 48, height: 48).background(WD.card, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(sending)
                    .accessibilityLabel("Back")
                    Spacer(minLength: 0)
                    // Who it is going to: a small pill, as wide as the name needs.
                    HStack(spacing: 6) {
                        WDIcon(.send, 15)
                        Text(model.chosenNames).wdFont(16, .semibold).lineLimit(1)
                    }
                    .padding(.horizontal, 14).frame(height: 40).background(WD.card, in: Capsule())
                    .frame(maxWidth: 220, alignment: .trailing)
                }
                .padding(.horizontal, 16).padding(.top, 14)
                GeometryReader { space in
                    let single = model.files.count == 1 && model.texts.isEmpty
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 12) {
                            ForEach(model.files, id: \.file) { item in
                                thumb(item, width: single ? space.size.width - 88 : 280)
                            }
                            ForEach(model.texts, id: \.self) { text in
                                Text(text).wdFont(17).lineLimit(8).padding(16)
                                    .frame(width: 280, alignment: .leading).background(WD.card, in: RoundedRectangle(cornerRadius: 24))
                            }
                        }
                        .padding(.horizontal, single ? 44 : 16)
                        .padding(.vertical, 10)
                        .frame(height: space.size.height)
                    }
                    .scrollIndicators(.hidden)
                }
                .contentShape(Rectangle())
                .onTapGesture { focused = false }
            }
            // The picture stays exactly where it is: the keyboard comes up over it and only the message field moves.
            .padding(.bottom, 74)
            .ignoresSafeArea(.keyboard)
            HStack(spacing: 8) {
                TextField("Message", text: $model.caption, prompt: Text("Message").foregroundStyle(WD.text2), axis: .vertical)
                    .wdFont(17).lineLimit(1...4).focused($focused)
                    .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 48)
                    .background(WD.card, in: RoundedRectangle(cornerRadius: 24))
                Button { Task { await model.send() } } label: {
                    Group {
                        if sending { ProgressView().tint(WD.ink) } else { WDIcon(.send, 24, weight: .semibold).foregroundStyle(WD.ink) }
                    }
                    .frame(width: 52, height: 52).background(WD.blue, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(sending)
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
        }
        .alert("Couldn't send", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.problem ?? "") }
    }

    @ViewBuilder private func thumb(_ item: PendingShare.Item, width: CGFloat) -> some View {
        if let image = model.stills[item.file] {
            Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 24))
                .overlay { if item.kind == .video { WDIcon(.play, 40).foregroundStyle(.white).shadow(radius: 6) } }
                .frame(maxWidth: max(width, 0))
        } else {
            VStack(spacing: 10) {
                WDIcon(.file, 44)
                Text(item.name).wdFont(15).lineLimit(3).multilineTextAlignment(.center)
            }
            .padding(20).frame(width: 220, height: 220).background(WD.card, in: RoundedRectangle(cornerRadius: 24))
        }
    }
}
