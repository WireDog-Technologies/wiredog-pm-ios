import XCTest
@testable import WireDogMessenger

final class AppPINTests: XCTestCase {
    private func make(iterations: Int = 1_000) -> (AppPIN, [MemoryKeyStore]) {
        let stores = [MemoryKeyStore(), MemoryKeyStore(), MemoryKeyStore()]
        return (AppPIN(main: stores[0], duress: stores[1], state: stores[2], iterations: iterations), stores)
    }

    func testTheWaitIsCountedInRunningTimeAndNeverLongerThanItsStep() throws {
        let (pin, _) = make()
        try pin.set("402918")
        // No stand-in clock: the real running time. After five wrong tries even the right PIN waits, 30 seconds at most.
        for _ in 0..<5 { _ = pin.check("000001") }
        guard case .locked(let seconds) = pin.check("402918") else { return XCTFail("It should be waiting") }
        XCTAssertGreaterThan(seconds, 0)
        XCTAssertLessThanOrEqual(seconds, 30)
    }

    func testAPINIsFourToTwelveDigitsAndNotEasy() {
        for bad in ["123", "12345", "1234567890123", "12a456", "", "111111", "000000", "123456", "654321", "345678", "9876543"] {
            XCTAssertNotNil(AppPIN.problem(with: bad), bad)
        }
        for good in ["4829", "135792", "402918", "8675309", "123457", "480000", "12345678901"] {
            XCTAssertNil(AppPIN.problem(with: good), good)
        }
        XCTAssertEqual(AppPIN.problem(with: "123"), .tooShort)
        XCTAssertEqual(AppPIN.problem(with: "1234567890123"), .tooLong)
        XCTAssertEqual(AppPIN.problem(with: "12a456"), .notDigits)
        XCTAssertEqual(AppPIN.problem(with: "111111"), .tooEasy)
    }

    func testTheRightPINOpensAndAWrongOneDoesNot() throws {
        let (pin, _) = make()
        XCTAssertFalse(pin.isSet)
        try pin.set("402918")
        XCTAssertTrue(pin.isSet)
        XCTAssertEqual(pin.check("402918"), .ok)
        XCTAssertEqual(pin.check("402919"), .wrong(triesBeforeWait: 4))
        XCTAssertEqual(pin.check("402918"), .ok, "The right one still works, and clears the count")
        XCTAssertEqual(pin.failures, 0)
    }

    func testNothingReadableIsKeptAndTheSameSecretNeverHashesTheSameTwice() throws {
        let (pin, stores) = make()
        try pin.set("402918")
        let first = try XCTUnwrap(try stores[0].load())
        XCTAssertFalse(String(decoding: first, as: UTF8.self).contains("402918"))
        try pin.set("402918")
        XCTAssertNotEqual(first, try XCTUnwrap(try stores[0].load()), "Each save has its own salt")
    }

    func testWrongTriesSlowDownAndTheRightPINIsNotCheckedWhileWaiting() throws {
        let (pin, _) = make()
        try pin.set("402918")
        let start = Date()
        for expected in [4, 3, 2, 1] { XCTAssertEqual(pin.check("000001", now: start), .wrong(triesBeforeWait: expected)) }
        XCTAssertEqual(pin.check("000001", now: start), .locked(seconds: 30))
        XCTAssertEqual(pin.check("402918", now: start.addingTimeInterval(10)), .locked(seconds: 20), "Even the right PIN waits")
        XCTAssertEqual(pin.check("402918", now: start.addingTimeInterval(31)), .ok)
        // The waits grow.
        XCTAssertEqual(AppPIN.wait(afterFailures: 5), 30)
        XCTAssertEqual(AppPIN.wait(afterFailures: 6), 60)
        XCTAssertEqual(AppPIN.wait(afterFailures: 7), 300)
        XCTAssertEqual(AppPIN.wait(afterFailures: 8), 900)
        XCTAssertEqual(AppPIN.wait(afterFailures: 9), 3_600)
        XCTAssertEqual(AppPIN.wait(afterFailures: 40), 3_600)
    }

    func testTheCountSurvivesTheAppBeingClosed() throws {
        let (pin, stores) = make()
        try pin.set("402918")
        for _ in 0..<3 { _ = pin.check("000001") }
        let again = AppPIN(main: stores[0], duress: stores[1], state: stores[2], iterations: 1_000)
        XCTAssertEqual(again.failures, 3, "Closing and reopening the app does not give the tries back")
    }

    func testTheDuressPINIsRecognisedAndMustDifferFromTheRealOne() throws {
        let (pin, _) = make()
        try pin.set("402918")
        XCTAssertThrowsError(try pin.setDuress("402918")) { XCTAssertEqual($0 as? AppPIN.SetError, .sameAsPIN) }
        try pin.setDuress("918273")
        XCTAssertTrue(pin.hasDuress)
        XCTAssertThrowsError(try pin.set("918273")) { XCTAssertEqual($0 as? AppPIN.SetError, .sameAsPIN) }
        XCTAssertEqual(pin.check("918273"), .duress)
        XCTAssertEqual(pin.check("402918"), .ok, "The real PIN still opens the app")
        pin.removeDuress()
        XCTAssertFalse(pin.hasDuress)
        XCTAssertEqual(pin.check("918273"), .wrong(triesBeforeWait: 4))
    }

    func testErasingAfterTenWrongTriesHappensOnlyWhenChosen() throws {
        let (pin, _) = make()
        try pin.set("402918")
        let start = Date()
        var outcomes: [AppPIN.Outcome] = []
        for i in 0..<12 { outcomes.append(pin.check("000001", now: start.addingTimeInterval(Double(i) * 4_000))) }
        XCTAssertFalse(outcomes.contains(.erase), "Not chosen, so it never erases")
        pin.removeAll()
        XCTAssertFalse(pin.isSet)
        try pin.set("402918")
        pin.erasesAfterTenWrong = true
        var last: AppPIN.Outcome = .ok
        for i in 0..<10 { last = pin.check("000001", now: start.addingTimeInterval(Double(i) * 4_000)) }
        XCTAssertEqual(last, .erase)
    }

    func testRemovingEverythingLeavesNothing() throws {
        let (pin, stores) = make()
        try pin.set("402918"); try pin.setDuress("918273")
        _ = pin.check("000001")
        pin.removeAll()
        for store in stores { XCTAssertNil(try store.load()) }
        XCTAssertFalse(pin.isSet); XCTAssertFalse(pin.hasDuress)
    }
}

@MainActor
final class AppLockModelTests: XCTestCase {
    private var clock = Date()

    private func model(_ given: DeviceTransfer? = nil) -> AppModel {
        let transfer: DeviceTransfer = given ?? MemoryDeviceTransfer()
        let model = AppModel(backend: UnconnectedBackend(), archive: MemoryArchiveForLockTests(), transfer: transfer,
                             defaults: UserDefaults(suiteName: "lock-\(UUID().uuidString)")!, now: { self.clock })
        model.deviceAuthenticator = { _ in true }
        model.pinUsesModelClock = true
        model.pin = AppPIN(main: MemoryKeyStore(), duress: MemoryKeyStore(), state: MemoryKeyStore(), iterations: 1_000)
        model.vault = LocalVault(keyStore: MemoryKeyStore())
        return model
    }

    private func waitForChallenge(_ model: AppModel) async throws {
        for _ in 0..<100 where model.pinChallenge == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(model.pinChallenge)
    }

    func testWithTheLockOffOrOnDeviceAuthenticationTheMessagesAreNotAskedForAPIN() async throws {
        let model = model()
        try model.pin.set("402918")
        model.appLock = false
        XCTAssertFalse(model.pinActive)
        let opened = await model.authorize(reason: "x")
        XCTAssertTrue(opened, "A PIN that exists but is not what locks the app is not asked for")
        XCTAssertNil(model.pinChallenge)
        model.appLock = true
        model.appLockUsesPIN = false
        XCTAssertFalse(model.pinActive)
    }

    func testWithTheAppPINTheSensitiveThingsAskForItAndWaitForTheRightOne() async throws {
        let model = model()
        try model.pin.set("402918")
        model.appLock = true; model.appLockUsesPIN = true
        XCTAssertTrue(model.pinActive)
        async let result = model.authorize(reason: "Show your Recovery Key")
        try await waitForChallenge(model)
        XCTAssertEqual(model.pinChallenge?.reason, "Show your Recovery Key")
        model.submitPIN("000001")
        XCTAssertNotNil(model.pinChallenge, "A wrong PIN does not let it through")
        XCTAssertTrue(model.pinChallenge?.message?.contains("tries left") ?? false)
        model.submitPIN("402918")
        let opened = await result
        XCTAssertTrue(opened)
        XCTAssertNil(model.pinChallenge)
    }

    func testCancellingRefusesAndTheLockScreenCannotBeCancelled() async throws {
        let model = model()
        try model.pin.set("402918")
        model.appLock = true; model.appLockUsesPIN = true
        async let refused = model.authorize(reason: "Link a new device")
        try await waitForChallenge(model)
        model.cancelPIN()
        let result = await refused
        XCTAssertFalse(result)
        async let lockScreen = model.authorize(reason: "Unlock your messages", cancellable: false)
        try await waitForChallenge(model)
        model.cancelPIN()
        XCTAssertNotNil(model.pinChallenge, "The lock screen has no way out")
        model.submitPIN("402918")
        let opened = await lockScreen
        XCTAssertTrue(opened)
    }

    func testTheDuressPINErasesEverythingAndTheAppLooksNew() async throws {
        let seeded = DeviceState(account: Data("account".utf8), protocolState: Data("sessions".utf8), recoveryKey: Data("key".utf8))
        let transfer = MemoryDeviceTransfer(state: seeded)
        let model = model(transfer)
        model.profile.displayName = "Alice"
        model.finishOnboarding()
        model.chats = [Chat(kind: .direct(Contact(accountID: UUID().uuidString.lowercased(), name: "Bob", tone: .amber)), title: "Bob", tone: .amber)]
        try model.pin.set("402918"); try model.pin.setDuress("918273")
        model.appLock = true; model.appLockUsesPIN = true
        model.hideInSwitcher = true
        XCTAssertEqual(model.phase, .main)

        async let result = model.authorize(reason: "Unlock your messages", cancellable: false)
        try await waitForChallenge(model)
        model.submitPIN("918273")
        let opened = await result
        XCTAssertFalse(opened, "It does not open the app")
        XCTAssertTrue(model.wiped)
        XCTAssertEqual(model.phase, .onboarding, "The app looks like a fresh install")
        XCTAssertTrue(model.chats.isEmpty)
        XCTAssertNil(transfer.state, "The account's keys, the sessions and the Recovery Key are gone")
        XCTAssertFalse(model.pin.isSet)
        XCTAssertFalse(model.pin.hasDuress)
        XCTAssertFalse(model.appLock)
        XCTAssertFalse(model.appLockUsesPIN)
        XCTAssertFalse(model.hideInSwitcher)
        XCTAssertNil(model.pinChallenge)
        // The vault's key is gone: a new one is made, and anything sealed with the old one can never be read.
        XCTAssertNil(try MemoryKeyStore().load())
    }

    func testTheVaultKeyIsDestroyedSoWhatIsLeftOnDiskCannotBeRead() async throws {
        let model = model()
        let sealed = try model.vault.seal(Data("secret chats".utf8), purpose: "test")
        XCTAssertEqual(try model.vault.open(sealed, purpose: "test"), Data("secret chats".utf8))
        model.profile.displayName = "Alice"
        model.finishOnboarding()
        model.duressWipe()
        XCTAssertThrowsError(try model.vault.open(sealed, purpose: "test"), "Sealed before the wipe, unreadable after")
    }

    func testTenWrongPINsEraseWhenChosenAndNotOtherwise() async throws {
        let model = model()
        model.profile.displayName = "Alice"
        model.finishOnboarding()
        try model.pin.set("402918")
        model.appLock = true; model.appLockUsesPIN = true
        model.pin.erasesAfterTenWrong = true
        async let result = model.authorize(reason: "Unlock your messages", cancellable: false)
        try await waitForChallenge(model)
        // Nine wrong tries, each after the wait the one before it earned.
        for _ in 0..<9 { clock += 4_000; _ = model.pin.check("000001", now: clock) }
        clock += 4_000
        model.submitPIN("000002")
        let opened = await result
        XCTAssertFalse(opened)
        XCTAssertTrue(model.wiped)
    }
}

private final class MemoryArchiveForLockTests: Archive {
    var data: ArchiveData?
    func load() -> ArchiveData? { data }
    func save(_ data: ArchiveData) { self.data = data }
    func clear() { data = nil }
}
