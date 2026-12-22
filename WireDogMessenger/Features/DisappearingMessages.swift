import SwiftUI

/// Whose timer is being chosen: one chat's, or the setting for chats not yet started.
enum TimerTarget: Hashable {
    case chat(Chat.ID)
    case newChats
}

/// Choosing how long messages last.
struct DisappearingMessagesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    let target: TimerTarget

    @State private var choosingCustom = false

    private var current: DisappearingTimer {
        switch target {
        case .chat(let id): return model.chat(id)?.disappearing ?? .off
        case .newChats: return model.defaultTimer
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "Disappearing messages", backTitle: "Back", onBack: router.backAction)
            ScrollView {
                VStack(spacing: 8) {
                    Text(explanation)
                        .wdFont(15)
                        .lineSpacing(3)
                        .foregroundStyle(WD.textSoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                        .padding(.bottom, 8)
                    ListGroup {
                        ForEach(DisappearingTimer.presets) { timer in
                            row(timer.label.capitalizedFirst, selected: current == timer) { choose(timer) }
                        }
                        row("Custom time", value: current.isCustom ? current.label : nil, selected: current.isCustom) {
                            choosingCustom = true
                        }
                        row("Off", selected: current.isOff) { choose(.off) }
                    }
                    Footnote(text: footnote)
                        .padding(.top, 4)
                }
                .padding(.bottom, 40)
            }
        }
        .wdScreen()
        .sheet(isPresented: $choosingCustom) {
            CustomTimerSheet(initial: current.isCustom ? current : .day) { choose($0) }
                .presentationDetents([.height(430)])
                .presentationBackground(WD.bg)
        }
    }

    private var explanation: String {
        switch target {
        case .chat: return "Messages in this chat disappear after the time you choose."
        case .newChats: return "New chats start with this setting. Any chat can change its own."
        }
    }

    private var footnote: String {
        switch target {
        case .chat:
            return "The time for your messages starts when you send them. For theirs it starts when you open them. Everyone in the chat sees when this changes."
        case .newChats:
            return "Doesn't change chats you already have."
        }
    }

    private func row(_ title: String, value: String? = nil, selected: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title).wdFont(17)
                Spacer(minLength: 0)
                if let value { Text(value).wdFont(15).foregroundStyle(WD.text2) }
                if selected {
                    WDIcon(.check, 22).foregroundStyle(WD.blue)
                } else if title == "Custom time" {
                    WDIcon(.chevronRight, 18).foregroundStyle(WD.text2)
                }
            }
            .listRow(minHeight: 54)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ timer: DisappearingTimer) {
        switch target {
        case .chat(let id): model.setTimer(timer, for: id)
        case .newChats: model.defaultTimer = timer
        }
        router.backAction?()
    }
}

/// Any length from a second to a year: a number and a unit.
struct CustomTimerSheet: View {
    enum Unit: CaseIterable, Identifiable {
        case seconds, minutes, hours, days, weeks

        var id: Self { self }
        var name: String {
            switch self {
            case .seconds: return "seconds"
            case .minutes: return "minutes"
            case .hours: return "hours"
            case .days: return "days"
            case .weeks: return "weeks"
            }
        }
        var size: TimeInterval {
            switch self {
            case .seconds: return 1
            case .minutes: return 60
            case .hours: return 3_600
            case .days: return 86_400
            case .weeks: return 604_800
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    var onSet: (DisappearingTimer) -> Void

    @State private var amount: Int
    @State private var unit: Unit

    init(initial: DisappearingTimer, onSet: @escaping (DisappearingTimer) -> Void) {
        self.onSet = onSet
        // The largest unit that divides it evenly: 3 days, not 259,200 seconds.
        let seconds = Int(initial.seconds ?? 86_400)
        let unit = Unit.allCases.reversed().first { seconds % Int($0.size) == 0 } ?? .seconds
        _unit = State(initialValue: unit)
        _amount = State(initialValue: min(99, max(1, seconds / Int(unit.size))))
    }

    private var timer: DisappearingTimer { DisappearingTimer(seconds: TimeInterval(amount) * unit.size) }

    var body: some View {
        VStack(spacing: 16) {
            Text("Custom time").wdFont(22, .bold).padding(.top, 24)
            HStack(spacing: 0) {
                Picker("Amount", selection: $amount) {
                    ForEach(1...99, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.wheel)
                Picker("Unit", selection: $unit) {
                    ForEach(Unit.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.wheel)
            }
            .frame(height: 150)
            Text("Messages disappear after \(timer.label).")
                .wdFont(15)
                .foregroundStyle(WD.text2)
            VStack(spacing: 8) {
                Button("Set time") {
                    dismiss()
                    onSet(timer)
                }
                .buttonStyle(.wdPrimary)
                Button("Cancel") { dismiss() }.buttonStyle(.wdSecondary)
            }
            .padding(.horizontal, 20)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .background(WD.bg.ignoresSafeArea())
    }
}

private extension String {
    /// "30 seconds" is shown as it is; the first letter is made a capital.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
