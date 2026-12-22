import Foundation

/// Decides when the app may ask for an App Store rating, using counts kept only on this phone: nothing here is
/// sent anywhere, and nothing says who the person is. The system itself also limits how often its rating prompt shows.
struct ReviewGate {
    struct State: Codable, Equatable {
        var firstLaunch: Date?
        /// The days (as "2026-12-12") on which a message was sent or received; only the latest few are kept.
        var days: [String] = []
        var messages = 0
        /// The last time something went wrong for the person: a message that failed, a file that did not send.
        var lastProblem: Date?
        var askedVersion: String?
        var lastAsked: Date?
    }

    static let minDays: TimeInterval = 14 * 86_400
    static let minMessages = 50
    static let minActiveDays = 5
    static let calmAfterProblem: TimeInterval = 24 * 3_600
    static let minBetweenAsks: TimeInterval = 120 * 86_400
    private static let keptDays = 30
    private static let key = "reviewGate"

    private(set) var state: State
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        state = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    private mutating func save() {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: Self.key) }
    }

    private static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    mutating func noteLaunch(_ now: Date) {
        guard state.firstLaunch == nil else { return }
        state.firstLaunch = now
        save()
    }

    mutating func noteMessage(_ now: Date) {
        state.messages = min(state.messages + 1, 1_000_000)
        let day = Self.dayKey(now)
        if !state.days.contains(day) {
            state.days.append(day)
            if state.days.count > Self.keptDays { state.days.removeFirst(state.days.count - Self.keptDays) }
        }
        save()
    }

    mutating func noteProblem(_ now: Date) {
        state.lastProblem = now
        save()
    }

    mutating func noteAsked(_ now: Date, version: String) {
        state.askedVersion = version
        state.lastAsked = now
        save()
    }

    /// Whether this is a good time: used the app for a while and a fair amount, nothing recently went wrong, and not
    /// asked on this version or in the last four months.
    func shouldAsk(_ now: Date, version: String) -> Bool {
        guard let first = state.firstLaunch, now.timeIntervalSince(first) >= Self.minDays,
              state.messages >= Self.minMessages, state.days.count >= Self.minActiveDays,
              state.askedVersion != version else { return false }
        if let problem = state.lastProblem, now.timeIntervalSince(problem) < Self.calmAfterProblem { return false }
        if let asked = state.lastAsked, now.timeIntervalSince(asked) < Self.minBetweenAsks { return false }
        return true
    }

    mutating func reset() {
        state = State()
        defaults.removeObject(forKey: Self.key)
    }
}
