import XCTest
@testable import WireDogMessenger

private final class MemoryStore: SecretStore {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func delete() throws { data = nil }
}

@MainActor
private final class FakeConfig: AppConfigFetching {
    var result: Result<RemoteAppConfig, Error>
    var calls = 0
    init(_ config: RemoteAppConfig) { result = .success(config) }
    func fetch() async throws -> RemoteAppConfig { calls += 1; return try result.get() }
}

@MainActor
final class AppRulesTests: XCTestCase {
    private func config(latest: Int = 10, minimum: Int = 5, force: Bool = false, maintenance: Bool = false, message: String = "",
                        privacy: String = "2026-12-01", terms: String = "2026-12-01", summary: String = "") -> RemoteAppConfig {
        RemoteAppConfig(platforms: [.init(platform: "ios", latestBuild: latest, minSupportedBuild: minimum, forceUpdate: force,
                                          maintenance: maintenance, message: message)],
                        legal: .init(privacyVersion: privacy, termsVersion: terms, summary: summary))
    }

    // MARK: Versions

    func testNoRulesOrANewEnoughBuildSaysNothing() {
        XCTAssertEqual(AppRules.update(config: nil, build: 1), .ok)
        XCTAssertEqual(AppRules.update(config: config(), build: 10), .ok)
        XCTAssertEqual(AppRules.update(config: config(), build: 99), .ok)
        XCTAssertEqual(AppRules.update(config: RemoteAppConfig(platforms: [], legal: nil), build: 1), .ok, "No row for this platform")
    }

    func testAnOlderThanLatestBuildGetsAQuietNote() {
        XCTAssertEqual(AppRules.update(config: config(message: "Calls are better now."), build: 7), .available(message: "Calls are better now."))
    }

    func testBelowTheMinimumIsAlwaysBlocked() {
        XCTAssertEqual(AppRules.update(config: config(force: false, message: "Security fix"), build: 4), .required(message: "Security fix"))
        XCTAssertEqual(AppRules.update(config: config(force: true), build: 4), .required(message: ""))
        XCTAssertEqual(AppRules.update(config: config(latest: 2, minimum: 2), build: 1), .required(message: ""), "Latest 2, minimum 2, build 1")
        XCTAssertTrue(AppRules.update(config: config(), build: 4).blocksTheApp)
    }

    func testForceUpdateWidensTheBlockToEverythingBelowTheLatest() {
        XCTAssertEqual(AppRules.update(config: config(force: false), build: 7), .available(message: ""), "Allowed, only offered")
        XCTAssertEqual(AppRules.update(config: config(force: true), build: 7), .required(message: ""))
        XCTAssertEqual(AppRules.update(config: config(force: true), build: 10), .ok)
        XCTAssertFalse(AppRules.update(config: config(), build: 7).blocksTheApp)
    }

    func testLatestAboveMinimumOnlyOffersTheUpdate() {
        XCTAssertEqual(AppRules.update(config: config(latest: 2, minimum: 1), build: 1), .available(message: ""))
    }

    func testMaintenanceComesFirstAndHasAFallbackMessage() {
        let down = AppRules.update(config: config(maintenance: true), build: 99)
        guard case .maintenance(let message) = down else { return XCTFail("\(down)") }
        XCTAssertFalse(message.isEmpty)
        XCTAssertTrue(down.blocksTheApp)
        XCTAssertEqual(AppRules.update(config: config(maintenance: true, message: "Back at 3pm"), build: 1), .maintenance(message: "Back at 3pm"))
    }

    // MARK: Policies

    func testOnlyAChangedDocumentIsAskedAboutAgain() {
        let now = config(privacy: "2026-12-20", terms: "2026-12-01", summary: "Support messages")
        XCTAssertNil(AppRules.legalChange(config: now, acceptedPrivacy: "2026-12-20", acceptedTerms: "2026-12-01"))
        XCTAssertEqual(AppRules.legalChange(config: now, acceptedPrivacy: "2026-12-01", acceptedTerms: "2026-12-01"),
                       LegalChange(privacy: true, terms: false, summary: "Support messages"))
        XCTAssertEqual(AppRules.legalChange(config: now, acceptedPrivacy: "2026-12-01", acceptedTerms: "2026-11-01")?.terms, true)
        XCTAssertNil(AppRules.legalChange(config: nil, acceptedPrivacy: "x", acceptedTerms: "y"))
        XCTAssertNil(AppRules.legalChange(config: now, acceptedPrivacy: nil, acceptedTerms: nil), "Nothing accepted yet: not asked")
    }

    private func makeModel(_ fake: FakeConfig) -> AppModel {
        let suite = "rules-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let model = AppModel(backend: UnconnectedBackend(), archive: NoArchive(), defaults: defaults)
        model.banStore = MemoryStore()
        model.phase = .main
        model.appConfigService = fake
        return model
    }

    func testPeopleWhoAlreadyHadTheAppAreNotAskedAboutWhatWasAlreadyCurrent() async {
        let model = makeModel(FakeConfig(config(privacy: "2026-12-01")))
        XCTAssertNil(model.legalChange)
        await model.refreshAppConfig(force: true)
        XCTAssertEqual(model.acceptedPrivacy, "2026-12-01", "The current version is taken as accepted")
        XCTAssertNil(model.legalChange)
    }

    func testAChangedPolicyIsAskedForOnceAndThenRemembered() async {
        let fake = FakeConfig(config(privacy: "2026-12-01"))
        let model = makeModel(fake)
        await model.refreshAppConfig(force: true)
        fake.result = .success(config(privacy: "2026-12-20", summary: "What changed"))
        await model.refreshAppConfig(force: true)
        XCTAssertEqual(model.legalChange, LegalChange(privacy: true, terms: false, summary: "What changed"))
        model.acceptLegal()
        XCTAssertNil(model.legalChange)
        XCTAssertEqual(model.acceptedPrivacy, "2026-12-20")
    }

    func testTheRulesAreKeptSoTheyApplyOffline() async {
        let suite = "rules-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let first = AppModel(backend: UnconnectedBackend(), archive: NoArchive(), defaults: defaults)
        first.phase = .main
        first.appConfigService = FakeConfig(config(latest: 99, minimum: 99, force: true))
        await first.refreshAppConfig(force: true)
        XCTAssertTrue(first.updateDecision.blocksTheApp, "This test build is below 99")

        // Closed and reopened with no connection: still told.
        let second = AppModel(backend: UnconnectedBackend(), archive: NoArchive(), defaults: defaults)
        XCTAssertNotNil(second.remoteConfig)
        XCTAssertTrue(second.updateDecision.blocksTheApp)
    }

    func testAnUnreachableServerChangesNothing() async {
        let fake = FakeConfig(config())
        let model = makeModel(fake)
        await model.refreshAppConfig(force: true)
        fake.result = .failure(AccountError.unreachable)
        await model.refreshAppConfig(force: true)
        XCTAssertNotNil(model.remoteConfig, "What was known stays")
    }

    func testTheServerIsNotAskedMoreOftenThanEveryFiveMinutes() async {
        let fake = FakeConfig(config())
        let model = makeModel(fake)
        await model.refreshAppConfig()
        await model.refreshAppConfig()
        await model.refreshAppConfig()
        XCTAssertEqual(fake.calls, 1)
        await model.refreshAppConfig(force: true)
        XCTAssertEqual(fake.calls, 2)
    }
}
