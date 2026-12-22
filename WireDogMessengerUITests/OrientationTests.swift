import XCTest

final class OrientationTests: ATSCase {
    override func tearDown() { XCUIDevice.shared.orientation = .portrait; super.tearDown() }

    /// Rotates through all four iPad orientations: the home screen must keep its title and tabs, never go blank, and the app must stay up.
    func testIPadRotatesEverywhere() throws {
        try ensureHome()
        for (name, o) in [("portrait", UIDeviceOrientation.portrait), ("landscape-left", .landscapeLeft), ("portrait-upside-down", .portraitUpsideDown), ("landscape-right", .landscapeRight), ("portrait-again", .portrait)] {
            XCUIDevice.shared.orientation = o
            sleep(2)
            XCTAssertEqual(app.state, .runningForeground, "App is not running in \(name)")
            XCTAssertTrue(app.staticTexts["Chats"].exists, "Chats title missing in \(name)")
            for tab in ["Chats", "Calls", "Settings"] { XCTAssertTrue(app.buttons[tab].exists, "Tab '\(tab)' missing in \(name)") }
            let f = app.windows.firstMatch.frame
            NSLog("ATS-WINDOW \(name): \(Int(f.width))x\(Int(f.height))")
            XCTAssertTrue(f.width > 0 && f.height > 0, "Window has no size in \(name)")
            let landscape = (o == .landscapeLeft || o == .landscapeRight)
            XCTAssertEqual(f.width > f.height, landscape, "Window is \(Int(f.width))x\(Int(f.height)) in \(name): the app did not resize with the device")
            let list = app.staticTexts.matching(identifier: "Chats").firstMatch.frame
            XCTAssertTrue(app.windows.firstMatch.frame.contains(list), "Chats title is outside the window in \(name)")
            shot("orientation-\(name)")
        }
    }
}
