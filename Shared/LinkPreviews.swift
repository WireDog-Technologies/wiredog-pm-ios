import Foundation
import UIKit

/// Makes the card for a web address. Only the phone that is SENDING the message ever does this.
protocol LinkPreviewFetching: Sendable {
    func preview(for url: URL) async -> LinkPreview?
}

enum LinkPreviewRules {
    /// Which addresses the phone is willing to contact for a preview: secure, a real public-looking name, no sign-in
    /// details and no unusual port. Keeps it from poking at addresses on the person's own network.
    static func isFetchable(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased(), host.contains("."),
              !host.hasSuffix("."), host.count <= 253 else { return false }
        // Not a number (IPv4 or IPv6) and not a name that only means something on a private network.
        if host.contains(":") || host.allSatisfy({ $0.isNumber || $0 == "." }) { return false }
        for suffix in [".local", ".localhost", ".internal", ".lan", ".home", ".corp", ".intranet", ".private", ".test", ".invalid", ".example"] where host.hasSuffix(suffix) {
            return false
        }
        return host != "localhost"
    }

    /// The first web address in what the person typed, if there is one.
    static func firstURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            if let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return url }
        }
        return nil
    }

    /// The title and picture address a page offers, from its own markup. Reads only the start of the page.
    static func parse(html: String, base: URL) -> (title: String?, image: URL?) {
        func meta(_ names: [String]) -> String? {
            for name in names {
                for pattern in [
                    "<meta[^>]+(?:property|name)\\s*=\\s*[\"']\(name)[\"'][^>]*?content\\s*=\\s*[\"']([^\"']*)[\"']",
                    "<meta[^>]+content\\s*=\\s*[\"']([^\"']*)[\"'][^>]*?(?:property|name)\\s*=\\s*[\"']\(name)[\"']",
                ] {
                    if let value = firstMatch(pattern, in: html) { return decode(value) }
                }
            }
            return nil
        }
        var title = meta(["og:title", "twitter:title"])
        if title?.isEmpty != false, let raw = firstMatch("<title[^>]*>([^<]*)</title>", in: html) { title = decode(raw) }
        title = title?.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        let image = meta(["og:image", "og:image:url", "twitter:image"]).flatMap { URL(string: $0, relativeTo: base)?.absoluteURL }
        return (title?.isEmpty == false ? title : nil, image)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// Turns HTML character references back into characters: the common named ones and any numbered one.
    /// One pass, so text that was escaped twice is only unescaped once.
    static func decode(_ text: String) -> String {
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        var result = ""
        var rest = text[...]
        while let start = rest.firstIndex(of: "&") {
            result += rest[..<start]
            rest = rest[start...]
            // No reference we read is longer than this, so a stray "&" costs one short look ahead.
            guard let end = rest.prefix(12).firstIndex(of: ";") else { result.append(rest.removeFirst()); continue }
            let name = rest[rest.index(after: start)..<end]
            var plain = named[String(name)]
            if name.hasPrefix("#") {
                let hex = name.hasPrefix("#x") || name.hasPrefix("#X")
                plain = UInt32(name.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10).flatMap(Unicode.Scalar.init).map { String($0) }
            }
            guard let plain else { result.append(rest.removeFirst()); continue }
            result += plain
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }
}

/// Refuses any redirect to an address that would not have been fetched in the first place.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(LinkPreviewRules.isFetchable) == true ? request : nil)
    }
}

/// The real thing: a plain request with no cookies, no sign-in and no identifying headers. It goes straight from the phone
/// to the website, and only the phone that is sending does it. Every redirect is checked before it is followed.
struct WebLinkPreviews: LinkPreviewFetching {
    /// Some large sites put the title well past the first half megabyte.
    static let pageLimit = 2 * 1024 * 1024
    static let imageLimit = 2 * 1024 * 1024

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 10
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (compatible; LinkPreview/1.0)", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,image/*;q=0.8", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }

    func preview(for url: URL) async -> LinkPreview? {
        guard LinkPreviewRules.isFetchable(url) else { return nil }
        let session = session()
        defer { session.finishTasksAndInvalidate() }
        do {
            let (bytes, response) = try await session.bytes(for: request(url))
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().contains("html") else { return nil }
            var page = Data()
            for try await byte in bytes {
                page.append(byte)
                if page.count >= Self.pageLimit { break }
            }
            let html = String(decoding: page, as: UTF8.self)
            let found = LinkPreviewRules.parse(html: html, base: response.url ?? url)
            var image: Data?
            if let imageURL = found.image, LinkPreviewRules.isFetchable(imageURL) {
                image = await fetchImage(imageURL, with: session)
            }
            let title = found.title.flatMap { Clean.name(String($0.prefix(Clean.maxPreviewTitle)), limit: Clean.maxPreviewTitle) }
            guard title != nil || image != nil else { return nil }
            return LinkPreview(url: url.absoluteString, title: title, image: image)
        } catch {
            return nil
        }
    }

    private func fetchImage(_ url: URL, with session: URLSession) async -> Data? {
        guard let (data, response) = try? await session.data(for: request(url)), let http = response as? HTTPURLResponse, http.statusCode == 200,
              (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().hasPrefix("image/"), data.count <= Self.imageLimit,
              let picture = UIImage(data: data) else { return nil }
        return MediaPrep.linkImage(from: picture)
    }
}
