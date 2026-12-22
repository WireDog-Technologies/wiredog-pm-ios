import Foundation

enum ServerConfig {
    /// The server address, from the app's (or the extension's) Info.plist.
    static var apiBaseURL: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "WDPMAPIBaseURL") as? String,
              !value.isEmpty else { return nil }
        return URL(string: value)
    }
}
