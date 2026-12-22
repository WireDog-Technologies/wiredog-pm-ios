import XCTest

final class LaunchTests: ATSCase {
    /// The app starts, stays up for a few seconds and shows something. Dumps the first screen.
    func testLaunchesAndShowsFirstScreen() {
        launch()
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground, "App is not running after launch")
        dump("first-screen")
        shot("first-screen")
    }
}
