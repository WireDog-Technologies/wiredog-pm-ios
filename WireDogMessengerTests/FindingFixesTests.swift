import XCTest
@testable import WireDogMessenger

/// Small fixes. Each states what a person should now see.
@MainActor
final class FindingFixesTests: XCTestCase {
    private func model(chats: [Chat] = []) -> AppModel {
        let app = AppModel(backend: UnconnectedBackend(), archive: NoArchive(),
                           defaults: UserDefaults(suiteName: "fixes-\(UUID().uuidString)")!)
        app.chats = chats
        return app
    }

    private func direct(_ id: String, name: String = "Mira") -> Chat {
        Chat(kind: .direct(Contact(accountID: id, name: name, nickname: "", tone: .ocean, age: .overAYear)),
             title: name, tone: .ocean, disappearing: .off)
    }

    // MARK: Someone you already chat with opens their chat instead of a new request

    func testAHandleOfSomeoneYouAlreadyChatWithOpensTheirChat() {
        let app = model(chats: [direct("a1")])
        XCTAssertEqual(app.existingChat(for: "a1")?.shownName, "Mira")
    }

    func testAStrangerGetsTheRequestScreen() {
        let app = model(chats: [direct("a1")])
        XCTAssertNil(app.existingChat(for: "someone-else"))
        XCTAssertNil(app.existingChat(for: nil))
    }

    func testADeletedChatDoesNotCount() {
        var gone = direct("a1")
        gone.removed = true
        XCTAssertNil(model(chats: [gone]).existingChat(for: "a1"), "After deleting a chat, asking again is a fresh request")
    }

    func testMyNotesIsNotAContact() {
        var notes = direct("me", name: "My Notes")
        notes.isNotes = true
        XCTAssertNil(model(chats: [notes]).existingChat(for: "me"))
    }

    // MARK: A request that has waited says how long, and nothing it can't know

    private func request(sentSecondsAgo seconds: Double, now: Date) -> AppModel.SentRequest {
        AppModel.SentRequest(id: "x", handle: "mira.bcdf1234", name: "Mira", tone: .ocean, time: "10:00",
                             sentAt: now.addingTimeInterval(-seconds), message: "Hi")
    }

    func testARecentRequestJustSaysRequested() {
        let now = Date()
        XCTAssertEqual(request(sentSecondsAgo: 30, now: now).waitingLabel(now: now), "Requested")
        XCTAssertEqual(request(sentSecondsAgo: 3599, now: now).waitingLabel(now: now), "Requested")
    }

    func testAWaitingRequestSaysHowLong() {
        let now = Date()
        XCTAssertEqual(request(sentSecondsAgo: 3600, now: now).waitingLabel(now: now), "Requested · 1 hour ago")
        XCTAssertEqual(request(sentSecondsAgo: 5 * 3600, now: now).waitingLabel(now: now), "Requested · 5 hours ago")
        XCTAssertEqual(request(sentSecondsAgo: 86_400, now: now).waitingLabel(now: now), "Requested · 1 day ago")
        XCTAssertEqual(request(sentSecondsAgo: 3 * 86_400 + 100, now: now).waitingLabel(now: now), "Requested · 3 days ago")
    }

    func testAClockThatMovedBackNeverShowsANegativeAge() {
        let now = Date()
        XCTAssertEqual(request(sentSecondsAgo: -500, now: now).waitingLabel(now: now), "Requested")
    }

    func testTheLabelNeverClaimsAnythingAboutDeliveryOrDeclines() {
        let now = Date()
        for seconds in [10.0, 7200, 90_000, 2_000_000] {
            let label = request(sentSecondsAgo: seconds, now: now).waitingLabel(now: now).lowercased()
            for word in ["declined", "rejected", "not delivered", "failed", "ignored", "seen", "read"] {
                XCTAssertFalse(label.contains(word), "A request must not say '\(word)': the app is never told")
            }
        }
    }
}
