import XCTest

/// Shared setup for the phone UI cases. They run against whichever server the Debug build points at.
class ATSCase: XCTestCase {
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    /// Launches the app and waits for it to be in the foreground.
    func launch() {
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "App did not reach the foreground")
    }

    /// Prints what is on screen (the test runner saves it with the case) and attaches it to the result.
    func dump(_ name: String) {
        let text = app.debugDescription
        NSLog("ATS-HIERARCHY \(name)\n\(text)\nATS-HIERARCHY-END")
        let a = XCTAttachment(string: text); a.name = "hierarchy-\(name)"; a.lifetime = .keepAlways
        add(a)
    }

    /// Screenshot attached to the result, for the report.
    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    /// Gets to the Chats screen from whatever state the app is in: if it shows the welcome screen, signs up on int
    /// with the quickest path (random name, no notifications, no lock). Test accounts only.
    func ensureHome() throws {
        launch()
        let deadline = Date().addingTimeInterval(120)
        // Poll quickly (no long waits on buttons that are not on this screen).
        while Date() < deadline {
            if app.staticTexts["Chats"].exists && app.buttons["Settings"].exists && !app.buttons["Get started"].exists { return }
            // A reinstall on a phone that holds the account: carry on as the same account. No signup, no new handle.
            let carryOn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue as'")).firstMatch
            if carryOn.exists, carryOn.isHittable { carryOn.tap(); sleep(2); continue }
            if app.buttons["Open the app"].exists, app.buttons["Open the app"].isHittable { app.buttons["Open the app"].tap(); sleep(2); continue }
            // Int limits signups, so a signed-out app is never signed up by accident: only runs started with --signup may.
            if app.buttons["Get started"].exists && env("ATS_ALLOW_SIGNUP") != "1" {
                throw XCTSkip("ATS-SIGNUP-OFF: the app is signed out and this run does not allow signups (the runner must pass the signup setting)")
            }
            // Int limits signups (the anti-spam design). That is the environment, not an app bug: skip, do not fail.
            if app.staticTexts["Too many tries. Try again in 24 hours."].exists || app.staticTexts["Couldn't register your handle"].exists {
                let why = app.staticTexts.allElementsBoundByIndex.map { $0.label }.filter { $0.contains("Try again") }.first ?? "signup refused"
                dump("signup-limited"); shot("signup-limited")
                throw XCTSkip("ATS-RATE-LIMITED: int refused the signup (\(why))")
            }
            let box = app.buttons["I've saved my Recovery Key"]
            if box.exists, (box.value as? String) == "Not checked" { box.tap() }
            if let next = ["Get started", "Continue", "Not now", "Skip for now"].first(where: { app.buttons[$0].exists && app.buttons[$0].isEnabled && app.buttons[$0].isHittable }) {
                app.buttons[next].tap()
            }
            usleep(700_000)
        }
        dump("ensureHome-failed"); shot("ensureHome-failed")
        XCTFail("Could not reach the home screen within 120 s")
    }

    /// Goes back from a pushed screen or closes a sheet. Returns when `anchor` (a label on the screen we came from) is visible.
    func goBack(to anchor: String) {
        for _ in 0..<3 {
            if app.buttons[anchor].exists { return }
            // The app draws its own back button in the top strip ("Settings", "Back" ...); the tab bar has a "Settings" too, at the bottom.
            let top = app.buttons.matching(NSPredicate(format: "label IN {'Back','Settings','Chats','Calls','Close','Done','Cancel'}")).allElementsBoundByIndex.first(where: { $0.exists && $0.frame.minY < 150 })
            if let top { top.tap() } else if let c = ["Close", "Done", "Cancel", "Not now"].map({ app.buttons[$0] }).first(where: { $0.exists }) {
                c.tap()
            } else {
                app.swipeDown()
            }
            sleep(1)
        }
        if !app.buttons[anchor].exists { dump("goBack-failed"); shot("goBack-failed") }
        XCTAssertTrue(app.buttons[anchor].exists, "Could not get back to the screen with '\(anchor)'")
    }

    /// This account's own handle, read from the profile row at the top of Settings ("Name, handle"). Leaves Settings open.
    func myHandle() -> String {
        app.buttons["Settings"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label MATCHES %@", ".+, [a-z0-9]+\\.[a-z0-9]+")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Could not find the profile row in Settings")
        let handle = row.label.components(separatedBy: ", ").last ?? ""
        XCTAssertFalse(handle.isEmpty, "Profile row has no handle: \(row.label)")
        return handle
    }

    // MARK: Messaging helpers

    /// A value the test runner passed in (TEST_RUNNER_<name> on the xcodebuild command line).
    func env(_ name: String) -> String { ProcessInfo.processInfo.environment[name] ?? "" }

    /// True when some static text on screen contains `text` (message previews in the list count too).
    func hasText(_ text: String) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch.exists
    }

    /// Back to the Chats list (the phone shows the tab bar only there; the iPad always shows it).
    func toChatsList() {
        for _ in 0..<4 {
            let tab = app.buttons.matching(NSPredicate(format: "label == 'Chats'")).firstMatch
            if tab.exists && tab.isHittable && app.staticTexts["Chats"].exists { tab.tap(); return }
            let back = app.buttons.matching(NSPredicate(format: "label == 'Back'")).firstMatch
            if back.exists && back.isHittable { back.tap(); sleep(1) } else { break }
        }
    }

    /// The first button whose label contains `text` (case-insensitive). One query, so nothing can vanish between listing and reading.
    func button(containing text: String, excluding prefix: String = "\u{0}") -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (label BEGINSWITH %@)", text, prefix)).firstMatch
    }

    /// Types and sends a message in the open conversation. Waits a second after typing (a tap straight after typing can be lost).
    func sendMessage(_ text: String) {
        let composer = app.textViews.firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "No message box in the open conversation")
        composer.tap(); composer.typeText(text); sleep(1)
        XCTAssertTrue(app.buttons["Send"].waitForExistence(timeout: 5), "No Send button after typing")
        app.buttons["Send"].tap()
        let end = Date().addingTimeInterval(15)
        while Date() < end, ((composer.value as? String) ?? "").contains(text) { usleep(300_000) }
        XCTAssertFalse(((composer.value as? String) ?? "").contains(text), "Message was not sent: still in the box after Send")
    }

    /// What the app says about the delivery of the message containing `text`: "Sending", "Sent", "Delivered", "Read" or "Not sent"
    /// (the label VoiceOver speaks for the status mark). Reads an immutable snapshot, so nothing can vanish while it walks the screen.
    func deliveryState(forMessage text: String) -> String? {
        guard let root = try? app.snapshot() else { return nil }
        var textFrame: CGRect?
        var marks: [(String, CGRect)] = []
        let states: Set<String> = ["Sending", "Sent", "Delivered", "Read", "Not sent"]
        func walk(_ n: XCUIElementSnapshot) {
            if n.elementType == .staticText, n.label.contains(text), textFrame == nil { textFrame = n.frame }
            if states.contains(n.label), n.frame.height > 0, n.frame.height < 40 { marks.append((n.label, n.frame)) }
            for c in n.children { walk(c) }
        }
        walk(root)
        guard let t = textFrame else { return nil }
        return marks.filter { $0.1.minY >= t.minY - 4 && $0.1.minY <= t.maxY + 40 && abs($0.1.minX - t.minX) < 600 }.sorted { $0.1.minX < $1.1.minX }.last?.0
    }

    /// 0 none or sending, 1 sent, 2 delivered, 3 read.
    func deliveryRank(_ state: String?) -> Int {
        switch state { case "Sent": return 1; case "Delivered": return 2; case "Read": return 3; default: return 0 }
    }

    /// Opens the conversation whose list row mentions `text` (a name or a message preview). Returns false if there is none.
    @discardableResult func openChat(containing text: String) -> Bool {
        toChatsList()
        let row = button(containing: text, excluding: "Request sent")
        guard !text.isEmpty, row.exists else { return false }
        row.tap(); sleep(2); return true
    }

    /// Opens the first conversation in the list (rows read "Name, 17:36, last message"). Returns the contact's name, or nil.
    func openFirstChat() -> String? {
        toChatsList()
        let row = app.buttons.matching(NSPredicate(format: "label MATCHES %@", ".+, [0-9]{1,2}:[0-9]{2}.*")).firstMatch
        guard row.waitForExistence(timeout: 10) else { return nil }
        let name = row.label.components(separatedBy: ", ").first ?? ""
        row.tap(); sleep(2)
        return name
    }

    /// In an open conversation: sets the disappearing-messages timer ("30 seconds", "Off" ...) through Chat info and returns to the chat.
    func setDisappearing(_ choice: String, chatName: String) {
        // The header reads "Name" or, while a timer is on, "Name, Disappearing: 30 seconds".
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", chatName)).firstMatch.tap(); sleep(2)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Disappearing messages'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Chat info has no 'Disappearing messages' row")
        row.tap(); sleep(1)
        let option = app.buttons[choice]
        XCTAssertTrue(option.waitForExistence(timeout: 10), "No '\(choice)' option for disappearing messages")
        option.tap(); sleep(2)
        for _ in 0..<3 where app.textViews.firstMatch.exists == false {
            let back = app.buttons.matching(NSPredicate(format: "label IN {'Back','Chat'}")).firstMatch
            if back.exists { back.tap(); sleep(1) }
        }
    }

    /// Opens the chat with the other test device: by its name, or else the first conversation in the list (after a reinstall
    /// the contact can still carry its old name).
    @discardableResult func openContactChat(_ name: String) -> Bool {
        if !name.isEmpty, openChat(containing: name) { return true }
        return openFirstChat() != nil
    }
}
