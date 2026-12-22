import Foundation

/// What the server says about this app: which builds are allowed, and which version of the Privacy Policy and Terms people have
/// to have accepted. Read without signing in, kept on the phone so the rules still apply with no connection.
struct RemoteAppConfig: Codable, Equatable {
    struct Platform: Codable, Equatable {
        var platform: String
        var latestBuild: Int
        var minSupportedBuild: Int
        var forceUpdate: Bool
        var maintenance: Bool
        var message: String
    }

    struct Legal: Codable, Equatable {
        var privacyVersion: String
        var termsVersion: String
        var summary: String
    }

    var platforms: [Platform]
    var legal: Legal?
}

/// What the phone should do about its own version.
enum UpdateDecision: Equatable {
    /// Nothing to say.
    case ok
    /// A newer version is out. A quiet note, not in the way.
    case available(message: String)
    /// This version is no longer allowed. Nothing works until the app is updated.
    case required(message: String)
    /// The service is down for a while.
    case maintenance(message: String)

    var blocksTheApp: Bool {
        switch self {
        case .required, .maintenance: return true
        default: return false
        }
    }
}

/// Which documents have changed since the person accepted them.
struct LegalChange: Equatable {
    var privacy: Bool
    var terms: Bool
    var summary: String
}

/// The rules, as plain functions so they can be tested.
enum AppRules {
    static func update(config: RemoteAppConfig?, platform: String = "ios", build: Int) -> UpdateDecision {
        guard let rule = config?.platforms.first(where: { $0.platform == platform }) else { return .ok }
        let note = rule.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if rule.maintenance {
            return .maintenance(message: note.isEmpty ? "WireDog Private Messenger is down for maintenance. Try again in a little while." : note)
        }
        // Below the minimum supported build: nothing works until the app is updated.
        if build < rule.minSupportedBuild { return .required(message: note) }
        if build < rule.latestBuild {
            // Force update widens the block to every build below the latest. Without it, a newer build is only offered.
            return rule.forceUpdate ? .required(message: note) : .available(message: note)
        }
        return .ok
    }

    /// What has to be accepted again, or nil. A phone that has accepted nothing yet (people who had the app before this existed)
    /// is not asked: the current versions are taken as accepted, which the caller does.
    static func legalChange(config: RemoteAppConfig?, acceptedPrivacy: String?, acceptedTerms: String?) -> LegalChange? {
        guard let legal = config?.legal, let acceptedPrivacy, let acceptedTerms else { return nil }
        let privacy = legal.privacyVersion != acceptedPrivacy
        let terms = legal.termsVersion != acceptedTerms
        return privacy || terms ? LegalChange(privacy: privacy, terms: terms, summary: legal.summary) : nil
    }
}

@MainActor
protocol AppConfigFetching {
    func fetch() async throws -> RemoteAppConfig
}

@MainActor
struct ServerAppConfig: AppConfigFetching {
    let accounts: ServerAccounts

    func fetch() async throws -> RemoteAppConfig {
        let data = try await accounts.send("GET", "v1/app-config", body: nil, as: nil)
        return try JSONDecoder().decode(RemoteAppConfig.self, from: data)
    }
}
