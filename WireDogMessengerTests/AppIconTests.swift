import XCTest
@testable import WireDogMessenger

final class AppIconTests: XCTestCase {
    func testEveryChoiceIsRegisteredInTheAppAndHasAPreview() throws {
        let icons = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any])
        let alternates = try XCTUnwrap(icons["CFBundleAlternateIcons"] as? [String: Any])
        for choice in AppIconChoice.all {
            if let name = choice.alternateName {
                XCTAssertNotNil(alternates[name], "\(name) is listed in the app, so iOS can switch to it")
            }
            XCTAssertNotNil(UIImage(named: choice.preview), "\(choice.preview) preview exists")
        }
        XCTAssertEqual(Set(alternates.keys), Set(AppIconChoice.all.compactMap(\.alternateName)), "No icon is in the app without a way to choose it")
    }

    func testTheDefaultComesFirstAndNamesAreDistinct() {
        XCTAssertNil(AppIconChoice.all.first?.alternateName)
        XCTAssertEqual(Set(AppIconChoice.all.map(\.id)).count, AppIconChoice.all.count)
        XCTAssertEqual(Set(AppIconChoice.all.map(\.title)).count, AppIconChoice.all.count)
    }

    func testARemovedIconNameCountsAsTheDefault() {
        XCTAssertNil(AppIconChoice.known("AppIconWhite"))
        XCTAssertEqual(AppIconChoice.known("AppIconNavy"), "AppIconNavy")
    }
}
