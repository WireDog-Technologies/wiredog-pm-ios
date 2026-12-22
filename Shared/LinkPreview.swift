import Foundation

/// A small card for a web address in a message: its title and a little picture. Made on the SENDER's phone and sent
/// inside the encrypted message, so the person reading it never contacts the website.
struct LinkPreview: Codable, Equatable, Hashable {
    var url: String
    var title: String?
    /// A small JPEG, in the same limits as a profile photo.
    var image: Data?

    var host: String? { URL(string: url)?.host?.lowercased() }
}

extension Clean {
    static let maxPreviewTitle = 120
    static let maxPreviewURL = 600

    /// Whether a web address is written in the text, with or without "https://" and a closing slash. The host and
    /// the path still have to match exactly (ignoring capital letters), so a preview can't point somewhere else.
    static func linkIsShown(_ url: String, in text: String) -> Bool {
        var bare = url.lowercased()
        for prefix in ["https://", "http://"] where bare.hasPrefix(prefix) { bare.removeFirst(prefix.count) }
        while bare.hasSuffix("/") { bare.removeLast() }
        guard !bare.isEmpty else { return false }
        return text.lowercased().contains(bare)
    }

    /// A preview from another phone: only for a plain web address that is in the message text itself, so a preview
    /// can never show a title or picture for a link the person was not shown. Otherwise nothing.
    static func linkPreview(_ preview: LinkPreview?, in text: String?) -> LinkPreview? {
        guard var preview, let text, !text.isEmpty, preview.url.count <= maxPreviewURL,
              let url = URL(string: preview.url), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              linkIsShown(preview.url, in: text) else { return nil }
        preview.title = preview.title.flatMap { name($0, limit: maxPreviewTitle) }
        preview.image = avatar(preview.image)
        return preview.title == nil && preview.image == nil ? nil : preview
    }
}
