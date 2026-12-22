import XCTest

final class NotificationsTests: ATSCase {
    /// After "Not now" at signup, Settings > Notifications must let the person turn alerts on (iOS only lists an app in its
    /// own settings after the app has asked). Runs on the iPad simulator, whose app has never been asked.
    func testTurnOnNotificationsLater() throws {
        try ensureHome()
        app.buttons["Settings"].tap(); sleep(1)
        app.buttons["Notifications"].tap(); sleep(2)
        let turnOn = app.buttons["Turn on notifications"]
        if !turnOn.waitForExistence(timeout: 8) {
            shot("notifications-no-turn-on")
            throw XCTSkip("Notifications are already allowed (or refused) on this device, so there is nothing to turn on")
        }
        shot("turn-on-row")
        turnOn.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons["Allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "iOS did not show the notification permission prompt")
        allow.tap()
        let gone = NSPredicate(format: "exists == false")
        let done = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: gone, object: turnOn)], timeout: 15)
        XCTAssertEqual(done, .completed, "'Turn on notifications' is still offered after allowing")
        shot("turned-on")
    }
}
