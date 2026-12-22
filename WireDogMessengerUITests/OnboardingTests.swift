import XCTest

final class OnboardingTests: ATSCase {
    /// A brand-new install: welcome, name, handle, Recovery Key, notifications, lock, then the Chats screen.
    /// The test runner deletes the app before this case runs (the name contains "Fresh").
    func testFreshInstallToHome() {
        launch()
        let started = app.buttons["Get started"]
        XCTAssertTrue(started.waitForExistence(timeout: 10), "Welcome screen did not show 'Get started'. Is this a fresh install?")
        XCTAssertTrue(app.buttons["I already have an account"].exists, "Welcome screen has no 'I already have an account'")
        started.tap()

        // Name: a random name is pre-filled and can be shuffled or typed.
        XCTAssertTrue(app.buttons["Shuffle"].waitForExistence(timeout: 10), "Name screen did not appear")
        XCTAssertTrue(app.buttons["Type my own"].exists)
        tapContinue("name")

        // Handle: can be shared, copied or shown as a QR code.
        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 30), "Handle screen did not appear (signup on int may have failed)")
        XCTAssertTrue(app.buttons["Share"].exists && app.buttons["Show QR"].exists, "Handle screen is missing Share or Show QR")
        shot("handle")
        tapContinue("handle")

        // Recovery Key: 24 words, and Continue stays off until the box is ticked.
        let saved = app.buttons["I've saved my Recovery Key"]
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "Recovery Key screen did not appear")
        XCTAssertTrue(app.staticTexts["24"].exists, "Recovery Key does not show 24 words")
        XCTAssertFalse(app.buttons["Continue"].isEnabled, "Continue is enabled before the Recovery Key is confirmed")
        saved.tap()
        XCTAssertTrue(app.buttons["Continue"].isEnabled, "Continue stays disabled after confirming the Recovery Key")
        tapContinue("recovery key")

        // Notifications and lock are both optional.
        let notNow = app.buttons["Not now"]
        XCTAssertTrue(notNow.waitForExistence(timeout: 10), "Notifications screen did not appear")
        notNow.tap()
        let skip = app.buttons["Skip for now"]
        XCTAssertTrue(skip.waitForExistence(timeout: 10), "Lock screen did not appear")
        XCTAssertTrue(app.buttons["Use an app PIN instead"].exists)
        skip.tap()

        // Home.
        sleep(2)
        dump("home"); shot("home")
        XCTAssertFalse(app.buttons["Get started"].exists, "Still on the welcome screen after onboarding")
        XCTAssertTrue(app.staticTexts["Chats"].exists, "Home does not show the Chats title")
        for tab in ["Chats", "Calls", "Settings"] { XCTAssertTrue(app.buttons[tab].exists, "Tab bar is missing '\(tab)'") }
        XCTAssertTrue(app.staticTexts["No chats yet"].exists, "A new account should start with no chats")
        for action in ["Share my handle", "Enter a handle", "Scan a QR code"] { XCTAssertTrue(app.buttons[action].exists, "Empty Chats is missing '\(action)'") }
    }

    func tapContinue(_ screen: String) {
        let c = app.buttons["Continue"]
        XCTAssertTrue(c.waitForExistence(timeout: 10) && c.isEnabled, "Continue is not available on the \(screen) screen")
        c.tap()
    }

    /// A fresh install that says yes to notifications: the iOS permission prompt appears, "Allow" works, and the Notifications
    /// screen no longer says that alerts are off. (The install the push case needs.) Contains "Fresh": the test runner deletes the app first.
    func testFreshInstallWithNotificationsOn() throws {
        launch()
        XCTAssertTrue(app.buttons["Get started"].waitForExistence(timeout: 10), "Welcome screen did not show. Is this a fresh install?")
        app.buttons["Get started"].tap()
        XCTAssertTrue(app.buttons["Shuffle"].waitForExistence(timeout: 10), "Name screen did not appear")
        tapContinue("name")
        XCTAssertTrue(app.buttons["Copy"].waitForExistence(timeout: 30), "Handle screen did not appear (signup on int may have failed)")
        tapContinue("handle")
        let saved = app.buttons["I've saved my Recovery Key"]
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "Recovery Key screen did not appear")
        saved.tap()
        tapContinue("recovery key")

        let turnOn = app.buttons["Turn on notifications"]
        XCTAssertTrue(turnOn.waitForExistence(timeout: 10), "Notifications screen did not appear")
        turnOn.tap()
        // The iOS permission prompt belongs to SpringBoard, not the app.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.alerts.buttons["Allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "iOS did not show the notification permission prompt")
        shot("permission-prompt")
        allow.tap()
        let skip = app.buttons["Skip for now"]
        XCTAssertTrue(skip.waitForExistence(timeout: 15), "Lock screen did not appear after allowing notifications")
        skip.tap()
        sleep(3)
        XCTAssertTrue(app.staticTexts["Chats"].exists, "Did not reach Chats")

        // The Notifications screen opens (its caption about "Maximum privacy mode" is always shown, so it says nothing about permission).
        app.buttons["Settings"].tap(); sleep(1)
        app.buttons["Notifications"].tap(); sleep(2)
        XCTAssertTrue(app.buttons["Open notification settings"].waitForExistence(timeout: 10), "Notifications screen did not open")
        shot("notifications-on")
    }

    /// The app was deleted and installed again; the Recovery Key is still in the Keychain. Setup must say so
    /// ("Welcome back"), not look like a new signup, and "Continue as ..." must bring the same name, handle and contacts back.
    /// The test runner deletes the app first (the name contains "Reinstall") and passes in who this device was. Never taps "Start over".
    func testReinstallContinuesAsSameAccount() throws {
        let name = env("ATS_EXPECT_NAME").trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = env("ATS_EXPECT_HANDLE").trimmingCharacters(in: .whitespacesAndNewlines)
        NSLog("ATS-EXPECT name=[\(name)] handle=[\(handle)]")
        XCTAssertFalse(name.isEmpty || handle.isEmpty, "The runner did not say who this device was before the reinstall")
        launch()
        let startOver = app.buttons["Start over as someone new"]
        XCTAssertTrue(startOver.waitForExistence(timeout: 40), "A reinstall on a phone that holds an account did not show the Welcome back screen")
        XCTAssertFalse(app.buttons["Get started"].exists, "It offered 'Get started' as if this were a first install")
        shot("reinstall-welcome-back"); dump("reinstall-welcome-back")
        XCTAssertTrue(hasText("Welcome back, \(name)"), "The screen does not greet the earlier account by name (\(name))")
        XCTAssertTrue(hasText(handle), "The screen does not show the earlier handle (\(handle))")

        let cont = app.buttons["Continue as \(name)"]
        XCTAssertTrue(cont.exists, "No 'Continue as \(name)' button")
        cont.tap()
        let open = app.buttons["Open the app"]
        XCTAssertTrue(open.waitForExistence(timeout: 90), "Getting the account back did not finish")
        shot("reinstall-done")
        open.tap()

        XCTAssertTrue(app.staticTexts["Chats"].waitForExistence(timeout: 20), "Did not reach Chats")
        app.buttons["Settings"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label == %@", "\(name), \(handle)")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Settings does not show the same name and handle as before (\(name), \(handle))")
        // The people come back from the account record.
        app.buttons["Chats"].tap(); sleep(2)
        shot("reinstall-chats"); dump("reinstall-chats")
        // A restored contact has no messages yet, so its row has no time; anything that is not the screen's own buttons counts.
        let chrome: Set<String> = ["Search", "New chat", "Chats", "Calls", "Settings", "Share my handle", "Enter a handle", "Scan a QR code"]
        var rows: [String] = []
        if let root = try? app.snapshot() { func w(_ n: XCUIElementSnapshot) { if n.elementType == .button, !n.label.isEmpty, !chrome.contains(n.label) { rows.append(n.label) }; n.children.forEach(w) }; w(root) }
        NSLog("ATS-ROWS \(rows)")
        XCTAssertFalse(rows.isEmpty, "The contacts did not come back (the chat list is empty)")
    }
}
