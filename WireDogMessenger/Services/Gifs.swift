import Foundation
import Network

/// One picture in the GIF picker.
struct GifItem: Identifiable, Equatable, Sendable {
    let id: String
    /// A small animated picture for the grid.
    let previewURL: URL
    /// The one that is sent. Kept under the provider's own "downsized" limit so it stays quick to send.
    let sendURL: URL
    let width: Int
    let height: Int
}

enum GifError: Error { case notSet, unreachable, refused, tooLarge }

/// GIF search. Everything here goes through the tunnel on our edge server and never straight to the provider, so the
/// provider sees the tunnel's address and not the person's. There is no fallback to a direct connection: if the tunnel
/// is down the picker says so. No account, device or other identifier is sent, and nothing is cached on this phone.
struct GifService {
    var key: String
    var proxyHost: String
    var proxyPort: UInt16

    /// From the app's Info.plist. Nil when there is no key: then the GIF button is not shown. Off until v2: Info.plist has
    /// no entries for it, so no build can carry a key.
    static var current: GifService? {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "WDPMGifKey") as? String, !key.isEmpty,
              let proxy = Bundle.main.object(forInfoDictionaryKey: "WDPMGifProxy") as? String else { return nil }
        let parts = proxy.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, let port = UInt16(parts[1]) else { return nil }
        return GifService(key: key, proxyHost: parts[0], proxyPort: port)
    }

    private static let base = URL(string: "https://api.giphy.com/v1/gifs")!
    /// Searches and downloads are stopped short of the provider's rules by what they allow: the pictures are used as the
    /// API returns them, with their web addresses untouched.
    private static let hosts: Set<String> = ["api.giphy.com"]

    /// The provider's own domain or a name under it, not just any name that ends the same way.
    static func isProvider(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "giphy.com" || host.hasSuffix(".giphy.com")
    }

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        configuration.httpAdditionalHeaders = ["User-Agent": "WireDog"]
        configuration.proxyConfigurations = [
            ProxyConfiguration(httpCONNECTProxy: .hostPort(host: NWEndpoint.Host(proxyHost), port: NWEndpoint.Port(rawValue: proxyPort)!))
        ]
        return URLSession(configuration: configuration)
    }

    func trending() async throws -> [GifItem] { try await fetch("trending", query: []) }

    func search(_ text: String) async throws -> [GifItem] {
        try await fetch("search", query: [URLQueryItem(name: "q", value: String(text.prefix(50)))])
    }

    private func fetch(_ path: String, query: [URLQueryItem]) async throws -> [GifItem] {
        var parts = URLComponents(url: Self.base.appending(path: path), resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "api_key", value: key), URLQueryItem(name: "limit", value: "30"),
                            URLQueryItem(name: "rating", value: "pg-13"), URLQueryItem(name: "bundle", value: "messaging_non_clips")]
            + query
        guard let url = parts.url else { throw GifError.unreachable }
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(from: url) } catch { throw GifError.unreachable }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw GifError.unreachable }
        guard status == 200 else { throw status == 429 ? GifError.refused : GifError.unreachable }
        guard let decoded = try? JSONDecoder().decode(Reply.self, from: data) else { throw GifError.unreachable }
        return decoded.data.compactMap(\.item)
    }

    /// Downloads the chosen picture to a temporary file, through the tunnel.
    func download(_ item: GifItem) async throws -> URL {
        guard Self.isProvider(item.sendURL.host) else { throw GifError.refused }
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        let temp: URL, response: URLResponse
        do { (temp, response) = try await session.download(from: item.sendURL) } catch { throw GifError.unreachable }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GifError.unreachable }
        let size = (try? FileManager.default.attributesOfItem(atPath: temp.path)[.size] as? Int) ?? Int.max
        guard size <= 8_000_000 else { try? FileManager.default.removeItem(at: temp); throw GifError.tooLarge }
        let made = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).gif")
        try FileManager.default.moveItem(at: temp, to: made)
        return made
    }

    /// The pictures themselves, for the grid. Same tunnel, and the same rules.
    func data(for url: URL) async throws -> Data {
        guard Self.isProvider(url.host) else { throw GifError.refused }
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GifError.unreachable }
            return data
        } catch { throw GifError.unreachable }
    }

    // MARK: What the provider sends back (only the parts used)

    private struct Reply: Decodable { var data: [Entry] }

    /// The provider sends sizes as text.
    private struct Number: Decodable {
        let value: Int
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let int = try? c.decode(Int.self) { value = int } else { value = Int((try? c.decode(String.self)) ?? "") ?? 0 }
        }
    }

    private struct Rendition: Decodable {
        var url: String?
        var width: Number?
        var height: Number?
    }

    private struct Entry: Decodable {
        struct Images: Decodable {
            var fixed_width_small: Rendition?
            var fixed_width: Rendition?
            var downsized: Rendition?
            var original: Rendition?
        }
        var id: String
        var images: Images

        var item: GifItem? {
            guard id.allSatisfy({ $0.isLetter || $0.isNumber }), id.count <= 40,
                  let preview = images.fixed_width_small ?? images.fixed_width,
                  let send = images.downsized ?? images.original,
                  let previewURL = preview.url.flatMap(URL.init(string:)), let sendURL = send.url.flatMap(URL.init(string:)),
                  previewURL.scheme == "https", sendURL.scheme == "https",
                  GifService.isProvider(previewURL.host), GifService.isProvider(sendURL.host) else { return nil }
            let width = (send.width?.value ?? 0), height = (send.height?.value ?? 0)
            return GifItem(id: id, previewURL: previewURL, sendURL: sendURL,
                           width: (1...4000).contains(width) ? width : 200, height: (1...4000).contains(height) ? height : 200)
        }
    }
}
