import XCTest

final class TourTests: ATSCase {
    /// Opens every Settings screen: it must open, show real content (not blank), keep the app alive and let the user go back.
    func testEveryScreenOpens() throws { try tour() }

    /// The same tour on the iPad in landscape (iPad simulator).
    func testEveryScreenOpensLandscapeIPad() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        try tour()
    }

    private func tour() throws {
        try ensureHome()
        app.buttons["Settings"].tap()
        let rows = ["Account", "Privacy", "Devices", "Recovery Key", "Backups", "Notifications", "Appearance", "Help", "Invite Your Friends"]
        var problems: [String] = []
        for row in rows {
            let button = app.buttons[row]
            guard button.waitForExistence(timeout: 5) else { problems.append("\(row): row is missing"); continue }
            if !button.isHittable { app.swipeUp() }
            button.tap()
            sleep(2)
            if app.state != .runningForeground { problems.append("\(row): app left the foreground or crashed"); app.activate(); continue }
            let content = app.staticTexts.count + app.buttons.count + app.switches.count + app.textFields.count
            if content < 5 { problems.append("\(row): looks blank (\(content) elements)") }
            shot("settings-\(row.replacingOccurrences(of: " ", with: "-"))")
            goBack(to: "Account")
        }
        XCTAssertTrue(problems.isEmpty, "Settings problems: " + problems.joined(separator: "; "))
    }
}
