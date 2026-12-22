import LiveKitWebRTC
import AVKit
import SwiftUI

// MARK: - 20 Calls tab

struct CallsScreen: View {
    @Environment(AppModel.self) var model
    @Environment(Router.self) var router

    var isLoading = false
    var missedOnly = false
    @State private var choosing = false

    private var calls: [CallRecord] {
        missedOnly ? model.calls.filter { $0.direction == .missed } : model.calls
    }

    var body: some View {
        VStack(spacing: 0) {
            if router.isSplit {
                HStack {
                    LargeTitle(title: "Calls", top: 22)
                    NavIconButton(icon: .plus, label: "New call") { choosing = true }.padding(.trailing, 16).padding(.top, 22)
                }
            } else {
                // The title sits where "Chats" does, so it doesn't jump when you change tab.
                TabHeader(title: "Calls") { NavIconButton(icon: .plus, label: "New call") { choosing = true } }
            }
            if isLoading {
                skeleton
            } else if calls.isEmpty {
                EmptyStateView(icon: .phone, title: "No calls yet",
                               message: "Open a chat and tap the device or video button to call.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(calls) { row($0) }
                    }
                }
            }
        }
        .sheet(isPresented: $choosing) { NewCallSheet().environment(model) }
    }

    private func row(_ call: CallRecord) -> some View {
        let missed = call.direction == .missed
        return HStack(spacing: 12) {
            if call.groupID != nil { Avatar(tone: call.tone, size: .medium, icon: .users, iconSize: 24) }
            else { Avatar(name: call.name, tone: call.tone, photoOf: call.accountID) }
            VStack(alignment: .leading, spacing: 3) {
                Text(call.name)
                    .wdFont(17, .semibold)
                    .foregroundStyle(missed ? WD.redText : .white)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    WDIcon(call.direction == .outgoing ? .arrowUpRight : .arrowDownLeft, 16)
                    Text(directionText(call.direction)).wdFont(14)
                }
                .foregroundStyle(missed ? WD.redText : WD.text2)
            }
            Spacer(minLength: 0)
            Text(call.whenText).wdFont(13).foregroundStyle(WD.text2)
            if let accountID = call.accountID {
                NavIconButton(icon: call.isVideo ? .video : .phone, label: "Call back \(call.name)", size: 22) {
                    model.startCall(to: accountID, video: call.isVideo)
                }
            } else if let groupID = call.groupID {
                NavIconButton(icon: call.isVideo ? .video : .phone, label: "Call \(call.name) again", size: 22) {
                    model.startGroupCall(groupID, video: call.isVideo)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func directionText(_ direction: CallRecord.Direction) -> String {
        switch direction {
        case .incoming: return "Incoming"
        case .outgoing: return "Outgoing"
        case .missed: return "Missed"
        }
    }

    private var skeleton: some View {
        VStack(spacing: 4) {
            ForEach(Array([150, 110, 170, 130, 140].enumerated()), id: \.offset) { _, width in
                HStack(spacing: 12) {
                    Skeleton(width: 48, height: 48, radius: 24)
                    VStack(alignment: .leading, spacing: 9) {
                        Skeleton(width: CGFloat(width), height: 14)
                        Skeleton(width: 90, height: 12)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement()
        .accessibilityLabel("Loading calls")
    }
}

// MARK: - 17b, 18, 19 Call screens

/// Shows the screen that matches the call's state. When the app is closed,
/// iOS shows its own call screen (17a), which is not built yet.
struct CallScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let call = model.call {
            Group {
                if call.phase == .incoming {
                    IncomingCallScreen(call: call)
                } else if call.isGroup {
                    GroupCallScreen(call: call)
                } else if call.isVideo {
                    VideoCallScreen(call: call)
                } else {
                    AudioCallScreen(call: call)
                }
            }
            // On a video call the small status line is easy to miss while the picture goes away, so the end is said in the
            // middle. (The audio call screen has a large status line of its own.)
            .overlay { if call.phase == .ended, call.isVideo || call.isGroup { CallEndedBanner() } }
            .animation(.easeOut(duration: 0.2), value: call.phase)
            .onChange(of: call.phase) { _, phase in if phase == .ended { Haptic.tap() } }
        }
    }
}

/// Said in the middle of a video call's screen when the other side has ended it, before the screen closes.
private struct CallEndedBanner: View {
    var body: some View {
        Text("Call ended")
            .wdFont(22, .semibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 28).padding(.vertical, 16)
            .background(.black.opacity(0.65), in: Capsule())
            .transition(.opacity)
    }
}

private struct EncryptedLabel: View {
    var body: some View {
        HStack(spacing: 8) {
            WDIcon(.lock, 16)
            Text("End-to-end encrypted").wdFont(14)
        }
        .foregroundStyle(WD.text2)
    }
}

/// "Calling...", "Connecting..." or the running time.
private struct CallStatusText: View {
    let call: CallSession
    var size: CGFloat

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(text(at: context.date))
                .wdFont(size)
                .monospacedDigit()
                .foregroundStyle(WD.textSoft)
        }
    }

    private func text(at date: Date) -> String {
        if call.reconnecting { return "Reconnecting..." }
        switch call.phase {
        case .incoming: return ""
        case .calling: return "Calling..."
        case .connecting: return "Connecting..."
        case .ended: return "Call ended"
        case .connected:
            let seconds = max(0, Int(date.timeIntervalSince(call.connectedAt ?? date)))
            return String(format: "%02d:%02d", seconds / 60, seconds % 60)
        }
    }
}

/// The speaker button. With nothing external connected it switches between the ear and the loudspeaker. With earbuds,
/// Bluetooth or a car connected it shows where the sound is going and opens the system's own list of places to send it
/// (this phone, the speaker, the earbuds).
private struct SpeakerControl: View {
    @Environment(AppModel.self) private var model
    let call: CallSession

    var body: some View {
        if call.externalAudio {
            // One short word, so the buttons stay in a line (a device name such as "Ronald's AirPods" needs two lines).
            // The menu names every place the sound can go, with a check on where it is now.
            CallControl(icon: icon, label: "Audio", style: call.route == .ear ? .normal : .on, action: {}, menu: {
                AnyView(AudioMenuItems().environment(model))
            })
            .accessibilityLabel("Audio output")
            .accessibilityValue(call.route == .external ? (call.routeName ?? "Headphones") : (call.route == .speaker ? "Speaker" : "This device"))
        } else if CallAudioRoutes.isPhone {
            CallControl(icon: .speaker, label: "Speaker", style: call.speaker ? .on : .normal) { model.setCallSpeaker(!call.speaker) }
        }
        // An iPad or a Mac plays on its own speaker with nothing to switch, so there is no button until a device is connected.
    }

    private var icon: Icon {
        switch call.route {
        case .ear: return .phone
        case .speaker: return .speaker
        case .external: return .headphones
        }
    }
}

/// The places the sound can go, as menu rows. A view of its own, so it reads the app data from its own environment
/// (a menu builds its rows outside the screen's normal pass).
private struct AudioMenuItems: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(model.callAudioOptions()) { option in
            Button {
                model.chooseCallAudio(option)
            } label: {
                if option.selected { Label(option.name, systemImage: "checkmark") } else { Text(option.name) }
            }
        }
    }
}

/// 64 pt round control with a caption.
struct CallControl: View {
    enum Style { case normal, on, end, accept }

    let icon: Icon
    let label: String
    var style: Style = .normal
    var action: () -> Void
    /// When set, a tap opens this menu instead of doing `action`.
    var menu: (() -> AnyView)? = nil

    private var circle: some View {
        WDIcon(icon, 28)
            .foregroundStyle(foreground)
            .frame(width: 64, height: 64)
            .background(background, in: Circle())
    }

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let menu {
                    Menu { menu() } label: { circle }
                } else {
                    Button(action: action) { circle }
                }
            }
            .accessibilityLabel(label)
            .accessibilityAddTraits(style == .on ? .isSelected : [])
            Text(label).wdFont(13).foregroundStyle(WD.textSoft).lineLimit(1).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private var foreground: Color {
        switch style {
        case .normal, .end: return .white
        case .on: return WD.bg
        case .accept: return WD.ink
        }
    }

    private var background: Color {
        switch style {
        case .normal: return .white.opacity(0.16)
        case .on: return .white
        case .end: return WD.red
        case .accept: return WD.green
        }
    }
}

struct IncomingCallScreen: View {
    @Environment(AppModel.self) var model
    let call: CallSession

    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var pulsing = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                EncryptedLabel()
                Group {
                    if call.isGroup { Avatar(tone: call.tone, size: .xl, icon: .users, iconSize: 56) }
                    else { Avatar(name: call.name, tone: call.tone, size: .xl) }
                }
                    .background {
                        Circle()
                            .stroke(WD.blue.opacity(pulsing ? 0 : 0.5), lineWidth: pulsing ? 28 : 0)
                    }
                    .padding(.top, 50)
                Text(call.name).wdFont(32, .bold).padding(.top, 14)
                Text(call.isGroup ? "\(call.invitedBy.map { "\($0) is calling" } ?? "Group") \(call.isVideo ? "video" : "audio") call" : (call.isVideo ? "WireDog video call" : "WireDog audio call"))
                    .wdFont(18)
                    .foregroundStyle(WD.textSoft)
            }
            .multilineTextAlignment(.center)
            .padding(.top, 70)
            .padding(.horizontal, 24)
            Spacer()
            HStack {
                CallControl(icon: .hangUp, label: "Decline", style: .end) { model.endCall() }
                CallControl(icon: .phone, label: "Accept", style: .accept) { model.answerCall() }
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 90)
        }
        .wdScreen(WD.callBackground, wide: true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) { pulsing = true }
        }
    }
}

struct AudioCallScreen: View {
    @Environment(AppModel.self) var model
    let call: CallSession

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                EncryptedLabel()
                Avatar(name: call.name, tone: call.tone, size: .xl).padding(.top, 56)
                Text(call.name).wdFont(32, .bold).padding(.top, 14)
                CallStatusText(call: call, size: 20)
                if call.muted {
                    Pill {
                        WDIcon(.micOff, 16)
                        Text("You are muted")
                    }
                    .padding(.top, 6)
                }
                if call.participants.first?.muted == true {
                    Pill {
                        WDIcon(.micOff, 16)
                        Text("\(call.name) is muted")
                    }
                    .padding(.top, 6)
                }
                VideoRequestBanner(call: call).padding(.top, 14)
            }
            .multilineTextAlignment(.center)
            .padding(.top, 56)
            .padding(.horizontal, 24)
            Spacer()
            HStack(spacing: 4) {
                CallControl(icon: .micOff, label: "Mute", style: call.muted ? .on : .normal) {
                    model.setCallMuted(!call.muted)
                }
                SpeakerControl(call: call)
                if call.phase == .connected {
                    // Tapping it again while waiting takes the request back.
                    CallControl(icon: .video, label: "Video", style: call.videoRequest == .toThem ? .on : .normal) {
                        model.requestCallVideo()
                    }
                    .accessibilityHint(call.videoRequest == .toThem ? "Cancels the request to switch to video" : "")
                }
                CallControl(icon: .hangUp, label: "End", style: .end) { model.endCall() }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 76)
        }
        .wdScreen(WD.callBackground, wide: true)
    }
}

struct VideoCallScreen: View {
    @Environment(AppModel.self) var model
    let call: CallSession

    var body: some View {
        ZStack {
            // The other person's video, once it arrives.
            WDIcon(.user, 200).foregroundStyle(Color(hex: 0x3B4A5C))
            VideoSurface(remote: true, pictureInPicture: true).ignoresSafeArea()
            if call.participants.first?.cameraOff == true {
                VStack(spacing: 8) {
                    WDIcon(.eyeOff, 40)
                    Text("\(call.name) paused their camera").wdFont(16)
                }
                .foregroundStyle(WD.textSoft)
                .padding(20)
                .background(WD.bg.opacity(0.85))
            }

            VStack {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(call.name).wdFont(17, .semibold)
                        if call.phase != .ended { CallStatusText(call: call, size: 14) }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(WD.bg.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                    Spacer()
                    selfView
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                VideoRequestBanner(call: call).padding(.horizontal, 20).padding(.top, 8)
                Spacer()
                HStack(spacing: 4) {
                    CallControl(icon: .micOff, label: "Mute", style: call.muted ? .on : .normal) {
                        model.setCallMuted(!call.muted)
                    }
                    SpeakerControl(call: call)
                    CallControl(icon: .video, label: "Video", style: call.cameraOff ? .normal : .on) {
                        model.setCallCamera(off: !call.cameraOff)
                    }
                    CallControl(icon: .hangUp, label: "End", style: .end) { model.endCall() }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 60)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .wdScreen(WD.videoBackground, wide: true)
    }

    private var selfView: some View {
        ZStack(alignment: .bottomTrailing) {
            Color(hex: 0x2B3646)
            Group {
                if call.cameraOff {
                    VStack(spacing: 6) {
                        WDIcon(.eyeOff, 28)
                        Text("Camera off").wdFont(12)
                    }
                } else {
                    WDIcon(.user, 40)
                    VideoSurface(remote: false)
                }
            }
            .foregroundStyle(Color(hex: 0x8FA3B8))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            NavIconButton(icon: .flipCamera, label: "Flip camera", size: 20, color: .white) { model.switchCallCamera() }
        }
        .frame(width: 104, height: 144)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white, lineWidth: 2) }
    }
}

/// Draws the other person's video, or this phone's own camera, from the running call. With `accountID`, that person's
/// (in a group call). With `pictureInPicture`, the picture moves to a small floating window when the app is left.
struct VideoSurface: UIViewRepresentable {
    @Environment(AppModel.self) private var model
    let remote: Bool
    var accountID: String? = nil
    var pictureInPicture = false

    func makeUIView(context: Context) -> LKRTCMTLVideoView {
        let view = LKRTCMTLVideoView()
        view.videoContentMode = .scaleAspectFill
        view.backgroundColor = .clear
        if remote {
            if let accountID { model.callManager.showRemoteVideo(of: accountID, in: view) }
            else { model.callManager.showRemoteVideo(in: view) }
        } else {
            model.callManager.showLocalVideo(in: view)
        }
        if pictureInPicture { context.coordinator.pip.attach(to: view, manager: model.callManager) }
        return view
    }

    func updateUIView(_ view: LKRTCMTLVideoView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        let pip = CallPictureInPicture()
    }
}

/// "X wants to switch to video" with Accept and Decline, or the state of this person's own request.
struct VideoRequestBanner: View {
    @Environment(AppModel.self) var model
    let call: CallSession

    var body: some View {
        if call.videoRequest == .fromThem {
            VStack(spacing: 10) {
                Text("\(call.name) wants to switch to video").wdFont(16, .semibold)
                HStack(spacing: 12) {
                    Button { model.respondToCallVideo(accept: false) } label: {
                        Text("Not now").wdFont(16, .semibold).frame(maxWidth: .infinity, minHeight: 44)
                            .background(.white.opacity(0.16), in: Capsule())
                    }
                    Button { model.respondToCallVideo(accept: true) } label: {
                        Text("Switch to video").wdFont(16, .semibold).foregroundStyle(WD.ink).frame(maxWidth: .infinity, minHeight: 44)
                            .background(WD.green, in: Capsule())
                    }
                }
            }
            .padding(14)
            .background(WD.bg.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
            .accessibilityElement(children: .contain)
        } else if call.videoRequest == .toThem {
            Pill { Text("Asking \(call.name) to switch to video. Tap Video to cancel.") }
        } else if call.videoDeclined {
            Pill { Text("\(call.name) would rather not switch to video") }
        }
    }
}

/// The screen of a group call: everyone in a grid, with a small view of this phone's own camera on a video call.
struct GroupCallScreen: View {
    @Environment(AppModel.self) var model
    let call: CallSession

    private var columns: [GridItem] {
        let count = call.participants.count
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: count <= 1 ? 1 : 2)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                EncryptedLabel()
                Text(call.name).wdFont(22, .bold).lineLimit(1)
                CallStatusText(call: call, size: 15)
            }
            .padding(.top, 56)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(call.participants) { person in tile(person) }
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)
            Spacer(minLength: 0)
            if call.isVideo {
                HStack {
                    Spacer()
                    ZStack(alignment: .bottomTrailing) {
                        Color(hex: 0x2B3646)
                        if call.cameraOff {
                            VStack(spacing: 6) { WDIcon(.eyeOff, 24); Text("Camera off").wdFont(12) }.foregroundStyle(Color(hex: 0x8FA3B8))
                        } else {
                            VideoSurface(remote: false)
                        }
                        NavIconButton(icon: .flipCamera, label: "Flip camera", size: 18, color: .white) { model.switchCallCamera() }
                    }
                    .frame(width: 96, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white, lineWidth: 2) }
                    .padding(.trailing, 16)
                }
            }
            HStack(spacing: 4) {
                CallControl(icon: .micOff, label: "Mute", style: call.muted ? .on : .normal) { model.setCallMuted(!call.muted) }
                SpeakerControl(call: call)
                if call.isVideo {
                    CallControl(icon: .video, label: "Video", style: call.cameraOff ? .normal : .on) { model.setCallCamera(off: !call.cameraOff) }
                }
                CallControl(icon: .hangUp, label: "Leave", style: .end) { model.endCall() }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 60)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .wdScreen(call.isVideo ? WD.videoBackground : WD.callBackground, wide: true)
    }

    private func tile(_ person: CallParticipant) -> some View {
        ZStack(alignment: .bottomLeading) {
            Color(hex: 0x2B3646)
            if call.isVideo, person.state == .connected, !person.cameraOff {
                VideoSurface(remote: true, accountID: person.id)
            } else {
                Avatar(name: person.name, tone: person.tone, size: .large, photoOf: person.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 6) {
                if person.muted { WDIcon(.micOff, 14) }
                Text(person.state == .connected ? person.name : "\(person.name) · \(person.state == .ringing ? "Ringing" : "Connecting")")
                    .wdFont(13, .semibold).lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(WD.bg.opacity(0.65), in: Capsule())
            .padding(8)
        }
        .frame(height: call.participants.count <= 2 ? 220 : 170)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(person.name), \(person.state == .connected ? (person.muted ? "connected, muted" : "connected") : (person.state == .ringing ? "ringing" : "connecting"))")
    }
}

/// Pick someone to call, without opening their chat first.
struct NewCallSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var people: [Chat] {
        model.sortedChats.filter { !$0.removed && ($0.groupID == nil ? $0.contact?.accountID != nil : true)
            && (search.isEmpty || $0.shownName.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("New call").wdFont(20, .bold)
                Spacer()
                Button("Cancel") { dismiss() }.wdFont(17).foregroundStyle(WD.blue)
            }
            .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 10)
            HStack(spacing: 10) {
                WDIcon(.search, 18).foregroundStyle(WD.text2)
                TextField("Search", text: $search, prompt: Text("Search").foregroundStyle(WD.text2)).wdFont(16).autocorrectionDisabled()
            }
            .wdField(minHeight: 40)
            .padding(.horizontal, 16).padding(.bottom, 8)
            if people.isEmpty {
                Text(search.isEmpty ? "Start a chat with someone first, then you can call them." : "No one found.")
                    .wdFont(15).foregroundStyle(WD.text2).multilineTextAlignment(.center).padding(30)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(people) { chat in
                            HStack(spacing: 12) {
                                if chat.groupID != nil { Avatar(tone: chat.tone, size: .medium, icon: .users, iconSize: 24) }
                                else { Avatar(name: chat.shownName, tone: chat.tone, photoOf: chat.contact?.accountID) }
                                Text(chat.shownName).wdFont(17, .semibold).lineLimit(1)
                                Spacer(minLength: 0)
                                NavIconButton(icon: .phone, label: "Audio call \(chat.shownName)", size: 22) { call(chat, video: false) }
                                NavIconButton(icon: .video, label: "Video call \(chat.shownName)", size: 24) { call(chat, video: true) }
                            }
                            .padding(.horizontal, 20).padding(.vertical, 8)
                            .accessibilityElement(children: .contain)
                        }
                    }
                }
            }
        }
        .background(WD.bg)
        .presentationDetents([.medium, .large])
    }

    private func call(_ chat: Chat, video: Bool) {
        dismiss()
        model.startCall(in: chat.id, video: video)
    }
}
