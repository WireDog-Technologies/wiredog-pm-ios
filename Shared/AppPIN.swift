import CommonCrypto
import Foundation
import Security

/// The app PIN, and the duress PIN that erases everything. Both are kept only as a salted, slow hash in the Keychain of this
/// device (never synced, never in a backup), so nothing on the phone says what they are. Wrong guesses are counted where the
/// app can't be told to forget them, and they slow down.
///
/// The PIN decides who may open the app and who may do the sensitive things (show the Recovery Key, link a device, delete the
/// account). It does not encrypt the messages: the notification extension has to read them while the phone is locked.
final class AppPIN: @unchecked Sendable {
    static let shortest = 4
    static let longest = 12

    /// What entering a PIN did.
    enum Outcome: Equatable {
        case ok
        /// The duress PIN: the caller erases everything.
        case duress
        /// Wrong, with how many wrong tries come before the app starts making the person wait.
        case wrong(triesBeforeWait: Int)
        /// Too many wrong tries: nothing is checked for this long.
        case locked(seconds: Int)
        /// Wrong too many times, and the person chose to erase everything when that happens.
        case erase
    }

    enum SetError: Error, Equatable {
        case notDigits
        case tooShort
        case tooLong
        case tooEasy
        case sameAsPIN
        /// The two PINs must have the same number of digits, so the keypad can tell when either one is complete.
        case differentLength
    }

    private struct Record: Codable {
        var salt: Data
        var hash: Data
        var iterations: Int
        /// How many digits it has. Nil for a PIN saved before the keypad sent it on its own.
        var length: Int?
    }

    private struct State: Codable {
        var failures = 0
        /// When the wait ends, in the phone's running time (which nobody can change in Settings, unlike the clock), the
        /// start-up it was measured in, and how long the wait is. Older saved states have none of these.
        var lockedUntilUptime: Double?
        var lockedBoot: String?
        var lockedStep: Double?
        var eraseAfterTen = false
    }

    private let main: SecretStore
    private let duressStore: SecretStore
    private let stateStore: SecretStore
    private let iterations: Int
    private let lock = NSLock()
    /// How many wrong tries are allowed before waiting begins, and before erasing (if chosen).
    static let freeTries = 5
    static let eraseAt = 10

    init(main: SecretStore = KeychainStore(service: "com.wiredog.messenger.pin"),
         duress: SecretStore = KeychainStore(service: "com.wiredog.messenger.pin.duress"),
         state: SecretStore = KeychainStore(service: "com.wiredog.messenger.pin.state"),
         iterations: Int = 250_000) {
        self.main = main
        self.duressStore = duress
        self.stateStore = state
        self.iterations = iterations
    }

    var isSet: Bool { ((try? main.load()) ?? nil) != nil }
    /// How many digits the PIN has, so the keypad can send it as soon as that many are typed. Nil if not known.
    /// (The duress PIN has the same number, so one length covers both.)
    var length: Int? { ((try? load(main)) ?? nil)?.length }
    var hasDuress: Bool { ((try? duressStore.load()) ?? nil) != nil }
    var erasesAfterTenWrong: Bool {
        get { lock.withLock { loadState().eraseAfterTen } }
        set { lock.withLock { var s = loadState(); s.eraseAfterTen = newValue; saveState(s) } }
    }

    // MARK: Setting

    /// Why a PIN can't be used, or nil. Digits only, 4 to 12 of them, not one digit repeated and not a simple run.
    static func problem(with pin: String) -> SetError? {
        guard pin.allSatisfy({ $0.isASCII && $0.isNumber }) else { return .notDigits }
        guard pin.count >= shortest else { return .tooShort }
        guard pin.count <= longest else { return .tooLong }
        let digits = pin.compactMap { $0.wholeNumberValue }
        if Set(digits).count == 1 { return .tooEasy }
        let steps = zip(digits, digits.dropFirst()).map { $1 - $0 }
        if Set(steps).count == 1, let step = steps.first, abs(step) == 1 { return .tooEasy }
        return nil
    }

    func set(_ pin: String) throws {
        if let problem = Self.problem(with: pin) { throw problem }
        // The duress PIN must stay different from the real one.
        if try duressMatches(pin) { throw SetError.sameAsPIN }
        if let other = ((try? load(duressStore)) ?? nil)?.length, other != pin.count { throw SetError.differentLength }
        try main.save(JSONEncoder().encode(makeRecord(pin)))
        lock.withLock { var s = loadState(); s.failures = 0; s.lockedUntilUptime = nil; saveState(s) }
    }

    func setDuress(_ pin: String) throws {
        if let problem = Self.problem(with: pin) { throw problem }
        if let record = try load(main), hash(pin, record) == record.hash { throw SetError.sameAsPIN }
        if let other = try load(main)?.length, other != pin.count { throw SetError.differentLength }
        try duressStore.save(JSONEncoder().encode(makeRecord(pin)))
    }

    func removeDuress() { try? duressStore.delete() }

    /// Everything about the PIN, gone. Used when the app lock is turned off and when everything is erased.
    func removeAll() {
        try? main.delete()
        try? duressStore.delete()
        try? stateStore.delete()
    }

    // MARK: Checking

    /// Checks an entry. The same work is done whether or not a duress PIN exists, so how long it takes says nothing.
    /// The wait is counted in the phone's running time, not its clock, so moving the clock forward skips nothing. After a
    /// restart the running time begins again, so the wait starts over (never longer than its own step). `now` is only for
    /// tests, which stand in for the running time.
    func check(_ pin: String, now: Date? = nil) -> Outcome {
        lock.lock()
        defer { lock.unlock() }
        var state = loadState()
        let uptime = now.map { $0.timeIntervalSinceReferenceDate } ?? Self.uptime()
        let boot = now == nil ? Self.bootID() : "test"
        if let until = state.lockedUntilUptime {
            let step = state.lockedStep ?? 3_600
            if state.lockedBoot != boot {
                state.lockedUntilUptime = uptime + step
                state.lockedBoot = boot
                saveState(state)
            }
            let remaining = min((state.lockedUntilUptime ?? until) - uptime, step)
            if remaining > 0 { return .locked(seconds: Int(remaining.rounded(.up))) }
        }
        let mainRecord = (try? load(main)) ?? nil
        let duressRecord = (try? load(duressStore)) ?? nil
        let isMain = mainRecord.map { Self.same(hash(pin, $0), $0.hash) } ?? false
        let isDuress: Bool
        if let duressRecord { isDuress = Self.same(hash(pin, duressRecord), duressRecord.hash) }
        else { _ = hash(pin, dummy); isDuress = false }
        if isDuress { return .duress }
        if isMain {
            // A PIN saved before its length was kept: now that it is known to be right, the length is learned from it.
            if var learned = mainRecord, learned.length == nil, let data = try? JSONEncoder().encode({ learned.length = pin.count; return learned }()) {
                try? main.save(data)
            }
            state.failures = 0
            state.lockedUntilUptime = nil
            saveState(state)
            return .ok
        }
        state.failures += 1
        if state.eraseAfterTen, state.failures >= Self.eraseAt { saveState(state); return .erase }
        if state.failures >= Self.freeTries {
            let step = Self.wait(afterFailures: state.failures)
            state.lockedUntilUptime = uptime + step
            state.lockedBoot = boot
            state.lockedStep = step
            saveState(state)
            return .locked(seconds: Int(Self.wait(afterFailures: state.failures)))
        }
        saveState(state)
        return .wrong(triesBeforeWait: Self.freeTries - state.failures)
    }

    /// Seconds the phone has been running, counting the time it was asleep. Nobody can change it in Settings.
    static func uptime() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000 }

    /// Which start-up of the phone this is, so a wait measured before a restart is known to be from before it.
    static func bootID() -> String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return "unknown" }
        return String(cString: buffer)
    }

    /// 30 seconds after the fifth wrong try, then a minute, 5, 15, and an hour for every one after.
    static func wait(afterFailures failures: Int) -> TimeInterval {
        let steps: [TimeInterval] = [30, 60, 300, 900, 3_600]
        return steps[min(max(failures - freeTries, 0), steps.count - 1)]
    }

    var failures: Int { lock.withLock { loadState().failures } }

    // MARK: Inside

    private var dummy: Record { Record(salt: Data(repeating: 1, count: 16), hash: Data(repeating: 2, count: 32), iterations: iterations, length: nil) }

    private func duressMatches(_ pin: String) throws -> Bool {
        guard let record = try load(duressStore) else { return false }
        return Self.same(hash(pin, record), record.hash)
    }

    private func load(_ store: SecretStore) throws -> Record? {
        try store.load().flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }

    private func makeRecord(_ pin: String) -> Record {
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        var record = Record(salt: salt, hash: Data(), iterations: iterations, length: pin.count)
        record.hash = hash(pin, record)
        return record
    }

    private func hash(_ pin: String, _ record: Record) -> Data {
        var out = Data(count: 32)
        let secret = Array(pin.utf8)
        _ = out.withUnsafeMutableBytes { outBytes in
            record.salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret.map { Int8(bitPattern: $0) }, secret.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, record.salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(record.iterations),
                                     outBytes.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        return out
    }

    private static func same(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func loadState() -> State { ((try? stateStore.load()) ?? nil).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State() }
    private func saveState(_ state: State) { try? stateStore.save(JSONEncoder().encode(state)) }
}
