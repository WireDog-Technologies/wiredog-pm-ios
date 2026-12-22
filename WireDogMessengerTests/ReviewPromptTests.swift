import XCTest
@testable import WireDogMessenger

final class ReviewGateTests: XCTestCase {
    private var defaults: UserDefaults!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() { defaults = UserDefaults(suiteName: "review-\(UUID().uuidString)")! }

    /// A phone that has been used for `days` days with `perDay` messages a day.
    private func used(days: Int, perDay: Int, gate: inout ReviewGate) -> Date {
        gate.noteLaunch(start)
        var now = start
        for _ in 0..<days {
            for _ in 0..<perDay { gate.noteMessage(now) }
            now = now.addingTimeInterval(86_400)
        }
        return now
    }

    func testAsksOnlyAfterEnoughTimeMessagesAndDays() {
        var gate = ReviewGate(defaults: defaults)
        XCTAssertFalse(gate.shouldAsk(start, version: "1.0"), "Brand new")
        var now = used(days: 14, perDay: 5, gate: &gate)
        XCTAssertTrue(gate.shouldAsk(now, version: "1.0"), "14 days, 70 messages, 14 active days")

        var tooFew = ReviewGate(defaults: UserDefaults(suiteName: "review-\(UUID().uuidString)")!)
        now = used(days: 14, perDay: 3, gate: &tooFew)      // 42 messages
        XCTAssertFalse(tooFew.shouldAsk(now, version: "1.0"), "Under 50 messages")

        var tooRecent = ReviewGate(defaults: UserDefaults(suiteName: "review-\(UUID().uuidString)")!)
        now = used(days: 13, perDay: 10, gate: &tooRecent)  // 13 days
        XCTAssertFalse(tooRecent.shouldAsk(now.addingTimeInterval(-3_600), version: "1.0"), "Under 14 days")

        var oneBigDay = ReviewGate(defaults: UserDefaults(suiteName: "review-\(UUID().uuidString)")!)
        oneBigDay.noteLaunch(start)
        for _ in 0..<500 { oneBigDay.noteMessage(start.addingTimeInterval(60)) }
        XCTAssertFalse(oneBigDay.shouldAsk(start.addingTimeInterval(30 * 86_400), version: "1.0"), "Lots of messages on one day is not regular use")
    }

    func testNothingIsAskedSoonAfterAProblem() {
        var gate = ReviewGate(defaults: defaults)
        let now = used(days: 14, perDay: 5, gate: &gate)
        gate.noteProblem(now.addingTimeInterval(-3_600))
        XCTAssertFalse(gate.shouldAsk(now, version: "1.0"))
        XCTAssertTrue(gate.shouldAsk(now.addingTimeInterval(24 * 3_600), version: "1.0"), "A day after, it is calm again")
    }

    func testOncePerVersionAndNotAgainFor120Days() {
        var gate = ReviewGate(defaults: defaults)
        let now = used(days: 14, perDay: 5, gate: &gate)
        gate.noteAsked(now, version: "1.0")
        XCTAssertFalse(gate.shouldAsk(now.addingTimeInterval(86_400), version: "1.0"), "Not twice on one version")
        XCTAssertFalse(gate.shouldAsk(now.addingTimeInterval(30 * 86_400), version: "1.1"), "A new version, but too soon")
        XCTAssertTrue(gate.shouldAsk(now.addingTimeInterval(121 * 86_400), version: "1.1"))
        XCTAssertFalse(gate.shouldAsk(now.addingTimeInterval(121 * 86_400), version: "1.0"))
    }

    func testTheCountsAreKeptAcrossRestartsAndOnlyOnThePhone() {
        var gate = ReviewGate(defaults: defaults)
        let now = used(days: 14, perDay: 5, gate: &gate)
        let again = ReviewGate(defaults: defaults)
        XCTAssertEqual(again.state, gate.state)
        XCTAssertTrue(again.shouldAsk(now, version: "1.0"))
        // What is kept is numbers and dates: no names, no text, no identifiers.
        let json = String(decoding: defaults.data(forKey: "reviewGate") ?? Data(), as: UTF8.self)
        for key in ["firstLaunch", "days", "messages"] { XCTAssertTrue(json.contains(key)) }
        XCTAssertFalse(json.contains("account"))
    }

    func testOnlyTheLatestThirtyDaysAreRemembered() {
        var gate = ReviewGate(defaults: defaults)
        _ = used(days: 100, perDay: 1, gate: &gate)
        XCTAssertEqual(gate.state.days.count, 30)
    }

    func testLaunchIsNotedOnlyOnce() {
        var gate = ReviewGate(defaults: defaults)
        gate.noteLaunch(start)
        gate.noteLaunch(start.addingTimeInterval(1_000_000))
        XCTAssertEqual(gate.state.firstLaunch, start)
    }

    func testResetForgetsEverything() {
        var gate = ReviewGate(defaults: defaults)
        _ = used(days: 3, perDay: 3, gate: &gate)
        gate.reset()
        XCTAssertEqual(gate.state, ReviewGate.State())
        XCTAssertEqual(ReviewGate(defaults: defaults).state, ReviewGate.State())
    }
}

@MainActor
final class ReviewMomentTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func model() -> AppModel {
        let model = AppModel(backend: UnconnectedBackend(), defaults: UserDefaults(suiteName: "moment-\(UUID().uuidString)")!, now: { self.clock })
        model.finishOnboarding()
        model.load()
        // A phone that has been used enough.
        for day in 0..<20 {
            clock = clock.addingTimeInterval(86_400)
            for _ in 0..<4 { model.reviewGate.noteMessage(clock) }
            _ = day
        }
        return model
    }

    func testAGoodMomentSetsThePromptOnce() {
        let m = model()
        m.reviewMoment(allowed: true)
        XCTAssertTrue(m.reviewRequestPending)
        m.reviewWasRequested()
        XCTAssertFalse(m.reviewRequestPending)
        m.reviewMoment(allowed: true)
        XCTAssertFalse(m.reviewRequestPending, "Not again on this version")
    }

    func testNotWhenLockedInAChatOnACallOrWhenNotAllowed() {
        let m = model()
        m.reviewMoment(allowed: false)
        XCTAssertFalse(m.reviewRequestPending, "Test builds never ask")
        m.appIsLocked = true
        m.reviewMoment(allowed: true)
        XCTAssertFalse(m.reviewRequestPending)
        m.appIsLocked = false
        m.openChatID = UUID()
        m.reviewMoment(allowed: true)
        XCTAssertFalse(m.reviewRequestPending)
        m.openChatID = nil
        m.reviewMoment(allowed: true)
        XCTAssertTrue(m.reviewRequestPending)
    }

    func testNotWhileSettingUpOrJustAfterAProblem() {
        let m = model()
        m.attachmentProblem = "A file didn't send"
        m.reviewMoment(allowed: true)
        XCTAssertFalse(m.reviewRequestPending)
        clock = clock.addingTimeInterval(25 * 3_600)
        m.reviewMoment(allowed: true)
        XCTAssertTrue(m.reviewRequestPending)
    }

    func testSendingAndReceivingMessagesAreCounted() async throws {
        let m = AppModel(backend: UnconnectedBackend(), defaults: UserDefaults(suiteName: "count-\(UUID().uuidString)")!, now: { self.clock })
        m.finishOnboarding()
        m.load()
        let before = m.reviewGate.state.messages
        var chat = Chat(kind: .direct(Contact(accountID: "x", name: "X", tone: .amber)), title: "X", tone: .amber)
        chat.messages = []
        m.chats = [chat]
        m.send("hello", to: chat.id)
        XCTAssertEqual(m.reviewGate.state.messages, before + 1)
    }

    func testTheRateRowAndSupportLinkAreRight() {
        XCTAssertEqual(AppConfig.writeReviewURL?.absoluteString, "https://apps.apple.com/app/id6844184540?action=write-review")
        XCTAssertEqual(AppConfig.supportURL.absoluteString, "mailto:support@wiredogvpn.com")
        XCTAssertFalse(AppConfig.asksForReviews, "Test builds are debug builds and never ask")
    }
}
