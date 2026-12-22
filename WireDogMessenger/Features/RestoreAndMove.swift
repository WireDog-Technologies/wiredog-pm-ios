import SwiftUI
import UniformTypeIdentifiers

// MARK: - 34 Restore with Recovery Key

struct RestoreFlow: View {
    @Environment(AppModel.self) var model
    var onBack: () -> Void
    var onFinish: () -> Void

    enum Stage { case entry, restoring, done }
    @State var stage: Stage = .entry
    @State var percent = 0
    @State private var failure: String?

    var body: some View {
        ZStack {
            screen
                .id(stage)
                .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.3), value: stage)
    }

    @ViewBuilder private var screen: some View {
        switch stage {
        case .entry:
            RestoreEntryScreen(errorMessage: failure, onBack: onBack) { words in
                failure = nil
                percent = 0
                stage = .restoring
                Task { await restore(words) }
            }
        case .restoring:
            RestoringScreen(percent: percent)
        case .done:
            WelcomeBackScreen(name: model.profile.displayName, restoredMessages: model.restoredMessages, onOpen: onFinish)
        }
    }

    private func restore(_ words: [String]) async {
        do {
            try await model.restoreAccount(words: words) { percent = $0 }
            stage = .done
        } catch {
            AppLog.error("recovery", "Restore failed: \(error)")
            failure = error.localizedDescription
            stage = .entry
        }
    }
}

/// 34a: type or paste the 24 words.
struct RestoreEntryScreen: View {
    @Environment(AppModel.self) private var model
    var errorMessage: String? = nil
    var onBack: () -> Void
    var onRestore: ([String]) -> Void

    @State private var text: String
    @State private var choosingFile = false
    @State private var fileName: String?
    @FocusState private var focused: Bool

    init(initialText: String = "", errorMessage: String? = nil, onBack: @escaping () -> Void,
         onRestore: @escaping ([String]) -> Void) {
        _text = State(initialValue: initialText)
        self.errorMessage = errorMessage
        self.onBack = onBack
        self.onRestore = onRestore
    }

    private var entry: RecoveryKeyEntry {
        RecoveryKeyEntry(text: text, wordList: model.backend.recoveryWordList)
    }

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "Restore", backTitle: "Back", onBack: onBack)
            FillScroll {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Enter your Recovery Key").wdFont(24, .bold)
                    wordCard
                    HStack {
                        Text(entry.counter).wdFont(14).monospacedDigit().foregroundStyle(WD.text2)
                        Spacer()
                        if entry.state == .empty {
                            Button {
                                text = UIPasteboard.general.string ?? ""
                            } label: {
                                HStack(spacing: 6) {
                                    WDIcon(.copy, 18)
                                    Text("Paste").wdFont(15, .semibold)
                                }
                                .foregroundStyle(Color(hex: 0xFF5A4A))
                                .frame(minHeight: 44)
                            }
                        }
                    }
                    feedback
                    if let errorMessage { Banner(kind: .error, text: errorMessage, margin: 0) }
                    Button {
                        choosingFile = true
                    } label: {
                        Text(fileName.map { "Using backup file: \($0)" } ?? "I have a backup file (optional)")
                            .wdFont(15, .semibold).foregroundStyle(WD.blue).frame(minHeight: 44)
                    }
                    .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
                        if case .success(let url) = result { model.restoreBackupFile = url; fileName = url.lastPathComponent }
                    }
                    Spacer(minLength: 0)
                    Button("Restore my account") {
                        focused = false
                        onRestore(entry.words)
                    }
                    .buttonStyle(.wdPrimary)
                    .disabled(entry.state != .complete)
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 30)
            }
        }
        .wdScreen()
        // Only when something was typed or pasted: backspacing over the space must not put it back, or the word before can never be fixed.
        .onChange(of: text) { old, new in if new.count > old.count { advanceIfWordIsFinished() } }
        .onAppear { focused = true }
    }

    /// The grid shows the words; a nearly invisible field takes the typing.
    private var wordCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if entry.state == .empty {
                Text("Paste or type your Recovery Key").wdFont(15).foregroundStyle(WD.text2)
            }
            LazyVGrid(columns: WordGrid.columns, spacing: 8) {
                ForEach(0..<RecoveryKeyEntry.wordCount, id: \.self) { index in
                    cell(index)
                }
            }
        }
        .padding(12)
        .background(WD.card, in: RoundedRectangle(cornerRadius: 12))
        .background {
            TextField("Recovery Key", text: $text, axis: .vertical)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .opacity(0.01)
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }

    private func cell(_ index: Int) -> WordCell {
        if index < entry.words.count {
            let wrong = !model.backend.recoveryWordList.contains(entry.words[index])
            // After backspacing over the space the cursor is in the word before: that is the cell being edited.
            let editing = focused && !wrong && index == entry.words.count - 1 && entry.partial == nil && text.last?.isLetter == true
            return WordCell(number: index + 1, word: entry.words[index], style: wrong ? .wrong : (editing ? .current : .filled))
        }
        if index == entry.words.count, let partial = entry.partial {
            return WordCell(number: index + 1, word: partial, style: .partial)
        }
        // Where the next word goes, once the person is typing.
        if index == entry.words.count, focused, entry.words.count < RecoveryKeyEntry.wordCount, !(entry.words.last != nil && text.last?.isLetter == true && entry.partial == nil) {
            return WordCell(number: index + 1, word: "", style: .current)
        }
        return WordCell(number: index + 1, word: "", style: .empty)
    }

    /// A word that is finished moves on to the next cell by itself. Only when nothing longer could still be meant: "act"
    /// waits for a space, because "action" is a word too, while "zebra" does not.
    private func advanceIfWordIsFinished() {
        guard RecoveryKeyEntry.wordIsFinished(text, wordList: model.backend.recoveryWordList) else { return }
        text += " "
    }

    @ViewBuilder private var feedback: some View {
        switch entry.state {
        case .mistake:
            if let index = entry.mistakeIndex {
                HStack(spacing: 10) {
                    WDIcon(.warning, 20).foregroundStyle(WD.redText)
                    mistakeText(index)
                }
                .bannerBackground(.error)
            }
        case .complete:
            Banner(kind: .success, text: "Your Recovery Key looks right.", margin: 0)
        case .typing:
            HStack(spacing: 8) {
                ForEach(entry.suggestions, id: \.self) { word in
                    Button { complete(with: word) } label: {
                        Text(word)
                            .wdMono(15)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .frame(minHeight: 36)
                            .background(WD.secondary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        case .empty:
            EmptyView()
        }
    }

    private func mistakeText(_ index: Int) -> Text {
        let base = Text("Word \(index + 1) doesn't look right.")
        guard let correction = entry.correction else { return base.font(.system(size: 14)) }
        return (base + Text(" Did you mean ")
                + Text(correction).font(.custom(WD.monoFontName, size: 14)).bold()
                + Text("?"))
            .font(.system(size: 14))
    }

    private func complete(with word: String) {
        text = (entry.words + [word]).joined(separator: " ") + " "
    }
}

/// 34b: progress with three steps.
struct RestoringScreen: View {
    let percent: Int

    let steps: [(label: String, doneAt: Int)] = [
        ("Checking your key", 20), ("Finding your account", 60), ("Setting up this device", 100),
    ]

    var body: some View {
        VStack(spacing: 22) {
            HeroCircle(icon: .key)
            Text("Getting your account back").wdFont(24, .bold).multilineTextAlignment(.center)
            ProgressBar(percent: percent)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    let start = index == 0 ? 0 : steps[index - 1].doneAt
                    let done = percent >= step.doneAt
                    let active = !done && percent >= start
                    HStack(spacing: 12) {
                        WDIcon(done ? .checkCircle : (active ? .retry : .timer), 22)
                            .foregroundStyle(done ? WD.green : (active ? WD.blue : WD.text2))
                        Text(step.label).wdFont(16).foregroundStyle(done || active ? .white : WD.text2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 60)
        .frame(maxHeight: .infinity)
        .wdScreen()
    }
}

/// 34c.
struct WelcomeBackScreen: View {
    let name: String
    var restoredMessages: Bool? = nil
    /// The app was deleted and installed again on this same phone, so there is no "old phone" holding the messages.
    var samePhone = false
    var onOpen: () -> Void
    /// Devices to show instead of asking, for the screen gallery.
    var sampleDevices: [LinkedDevice]? = nil

    @Environment(AppModel.self) private var model
    /// The devices still signed in that the person has not yet said to keep or remove.
    @State private var others: [LinkedDevice] = []
    @State private var removeFailed = false

    private var message: String {
        switch restoredMessages {
        case true?: return "Your handle, contacts and messages are back. Photos and files from the last 45 days come back as they download."
        case false?: return samePhone
            ? "Your handle and your contacts are back, but your backup couldn't be read, so earlier messages are gone."
            : "Your handle and your contacts are back, but your backup couldn't be read. Earlier messages stay on your old device."
        case nil: return samePhone
            ? "Your handle and your contacts are back. There was no backup, so earlier messages are gone."
            : "Your handle and your contacts are back. There was no backup, so earlier messages stay on your old device."
        }
    }

    var body: some View {
        FillScroll {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: 14) {
                    Avatar(name: name, tone: .violet, size: .xl)
                    Text("Welcome back, \(name)").wdFont(28, .bold).padding(.top, 12)
                    Text(message)
                        .wdFont(17)
                        .lineSpacing(4)
                        .foregroundStyle(WD.textSoft)
                        .frame(maxWidth: 280)
                    Banner(kind: .warning, text: "If your old device was lost or stolen, create a new Recovery Key in Settings.", margin: 0)
                }
                .multilineTextAlignment(.center)
                .padding(.vertical, 24)
                if !others.isEmpty { stillSignedIn }
                Spacer(minLength: 0)
                Button("Open the app", action: onOpen).buttonStyle(.wdPrimary)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .wdScreen()
        .task {
            if let sampleDevices { others = sampleDevices } else { others = await model.devicesStillSignedIn() }
        }
        .wdAlert(isPresented: $removeFailed,
                 WDAlertContent(logID: "remove-device-failed", title: "Couldn't remove it", message: "Check your connection and try again.", confirmTitle: "OK", cancelTitle: nil))
    }

    private var stillSignedIn: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Still signed in").wdFont(15, .semibold).foregroundStyle(WD.text2)
            ForEach(others) { device in
                VStack(alignment: .leading, spacing: 8) {
                    Text(device.name).wdFont(17).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button("Keep") { others.removeAll { $0.id == device.id } }
                            .buttonStyle(WDButtonStyle(kind: .tonal, compact: true))
                        Button("Remove") { remove(device) }
                            .buttonStyle(WDButtonStyle(kind: .tonal, compact: true))
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(WD.card, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .frame(maxWidth: 420)
        .padding(.bottom, 20)
    }

    private func remove(_ device: LinkedDevice) {
        Task {
            guard await model.authorize(reason: "Remove a device", fresh: true) else { return }
            do {
                try await model.removeDevice(device)
                others.removeAll { $0.id == device.id }
            } catch { removeFailed = true }
        }
    }
}

// MARK: - 35 Move from my old phone

/// On the new phone: shows a code, receives the account from the old phone over the local network, and carries on
/// once the old phone has let go.
struct MoveToNewDeviceFlow: View {
    @Environment(AppModel.self) private var model
    var onBack: () -> Void
    var onFinish: () -> Void

    @State private var incoming = IncomingTransfer()

    var body: some View {
        Group {
            switch incoming.stage {
            case .starting, .waiting:
                MoveShowCodeScreen(code: { if case .waiting(let code) = incoming.stage { return code }; return nil }(),
                                   onBack: { incoming.cancel(); onBack() }, onScanned: {})
            case .receiving(let fraction):
                TransferProgressScreen(icon: .iphone, percent: Int(fraction * 100),
                                       message: "Keep both devices close together and unlocked until this finishes.",
                                       onCancel: { incoming.cancel(); onBack() })
            case .holding:
                holding
            case .done:
                Color.clear.onAppear(perform: onFinish)
            case .failed(let reason):
                failed(reason)
            }
        }
        .task {
            if model.hasStagedTransfer { incoming.resumeHolding() } else { incoming.start(model: model) }
        }
        .onDisappear { if incoming.stage != .holding { incoming.cancel() } }
    }

    private var holding: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                HeroCircle(icon: .iphone)
                Text("Almost done").wdFont(28, .bold)
                Text("Your account is on this device. Waiting for your old device to finish. It will show that it moved.")
                    .wdFont(17).lineSpacing(4).foregroundStyle(WD.textSoft).frame(maxWidth: 300)
            }
            .multilineTextAlignment(.center)
            .frame(maxHeight: .infinity)
            VStack(spacing: 12) {
                Button("My old device says it moved") { incoming.finish(model) }.buttonStyle(.wdPrimary)
                Button("It didn't move. Start over") { incoming.startOver(model); onBack() }.buttonStyle(.wdSecondary)
                Text("Only continue here once your old device shows that it has moved. Using both would break your chats.")
                    .wdFont(13).foregroundStyle(WD.text2).multilineTextAlignment(.center).padding(.horizontal, 12)
            }
        }
        .padding(.horizontal, 24).padding(.bottom, 40)
        .wdScreen()
    }

    private func failed(_ reason: String) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                HeroCircle(icon: .warning, color: WD.redText, background: WD.red.opacity(0.14))
                Text("Couldn't move your account").wdFont(26, .bold)
                Text(reason).wdFont(17).lineSpacing(4).foregroundStyle(WD.textSoft).frame(maxWidth: 300)
                Text("Nothing was changed on your old device.").wdFont(15).foregroundStyle(WD.text2)
            }
            .multilineTextAlignment(.center)
            .frame(maxHeight: .infinity)
            VStack(spacing: 12) {
                Button("Try again") { incoming.cancel(); incoming = IncomingTransfer(); incoming.start(model: model) }.buttonStyle(.wdPrimary)
                Button("Back") { onBack() }.buttonStyle(.wdSecondary)
            }
        }
        .padding(.horizontal, 24).padding(.bottom, 40)
        .wdScreen()
    }
}

/// 35a: the new phone shows a code.
struct MoveShowCodeScreen: View {
    /// What the QR holds. Nil while the phone is getting ready.
    var code: String?
    var onBack: () -> Void
    /// Sample builds continue when the code is tapped.
    var onScanned: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            NavBar(backTitle: "Back", onBack: onBack)
            FillScroll {
                VStack(spacing: 18) {
                    Text("Move from my old device").wdFont(28, .bold)
                    Group {
                        if let code {
                            QRCard(payload: code, side: 264)
                        } else {
                            ProgressView().frame(width: 264, height: 264)
                        }
                    }
                    .padding(.top, 6)
                    .onTapGesture(perform: onScanned)
                    Text("On your old device, open Settings, Devices, then Transfer data to new device, and scan this code.")
                        .wdFont(17)
                        .lineSpacing(4)
                        .foregroundStyle(WD.textSoft)
                        .frame(maxWidth: 300)
                    Spacer(minLength: 0)
                    Text("Both devices need to be on, unlocked and close together.").wdFont(14).foregroundStyle(WD.text2)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
    }
}

/// 31c and 35c: moving messages between devices.
struct TransferProgressScreen: View {
    let icon: Icon
    let percent: Int
    let message: String
    var title = "Moving your messages"
    /// Replaces the headline with words, for a step that has no percentage yet.
    var status: String? = nil
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 18) {
                HeroCircle(icon: icon)
                if let status { Text(status).wdFont(24, .bold) }
                else { Text("\(title): \(percent)%").wdFont(24, .bold).monospacedDigit() }
                ProgressBar(percent: percent)
                Text(message)
                    .wdFont(16)
                    .lineSpacing(4)
                    .foregroundStyle(WD.textSoft)
                    .frame(maxWidth: 290)
            }
            .multilineTextAlignment(.center)
            .frame(maxHeight: .infinity)
            Button("Cancel", action: onCancel).buttonStyle(.wdSecondary)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 60)
        .wdScreen()
    }
}
