import XCTest
@testable import WireDogMessenger

final class LinkPreviewTests: XCTestCase {
    private func url(_ text: String) -> URL { URL(string: text)! }

    func testOnlySecurePublicLookingAddressesAreContacted() {
        for good in ["https://example.com", "https://www.example.com/a/b?x=1#y", "https://sub.example.co.uk:443/p", "https://xn--e1afmkfd.xn--p1ai/"] {
            XCTAssertTrue(LinkPreviewRules.isFetchable(url(good)), good)
        }
        for bad in ["http://example.com", "ftp://example.com", "https://localhost/", "https://192.168.1.1/", "https://10.0.0.5/admin",
                    "https://[::1]/", "https://router.local/", "https://printer.lan/", "https://intranet/", "https://user:pw@example.com/",
                    "https://user@example.com/", "https://example.com:8443/", "https://example.com:22/", "https://nas.home/",
                    "https://example./", "https://8.8.8.8/", "https://service.internal/", "javascript:alert(1)", "file:///etc/passwd"] {
            XCTAssertFalse(LinkPreviewRules.isFetchable(url(bad)), bad)
        }
    }

    func testFindsTheFirstWebAddressInWhatIsTyped() {
        XCTAssertEqual(LinkPreviewRules.firstURL(in: "look at https://example.com/page now")?.absoluteString, "https://example.com/page")
        XCTAssertEqual(LinkPreviewRules.firstURL(in: "see example.org/x")?.host, "example.org")
        XCTAssertEqual(LinkPreviewRules.firstURL(in: "first https://a.com then https://b.com")?.host, "a.com")
        XCTAssertNil(LinkPreviewRules.firstURL(in: "write to me@example.com"))
        XCTAssertNil(LinkPreviewRules.firstURL(in: "no links here"))
        XCTAssertNil(LinkPreviewRules.firstURL(in: ""))
    }

    func testReadsTheTitleAndPictureFromEitherOrderOfAttributes() {
        let base = url("https://example.com/articles/1")
        let a = LinkPreviewRules.parse(html: #"<html><head><meta property="og:title" content="Hello &amp; welcome"><meta property="og:image" content="/img/a.png"></head>"#, base: base)
        XCTAssertEqual(a.title, "Hello & welcome")
        XCTAssertEqual(a.image?.absoluteString, "https://example.com/img/a.png")
        let b = LinkPreviewRules.parse(html: #"<meta content='Reversed order' name='twitter:title'><meta content="https://cdn.example.com/p.jpg" property="og:image">"#, base: base)
        XCTAssertEqual(b.title, "Reversed order")
        XCTAssertEqual(b.image?.absoluteString, "https://cdn.example.com/p.jpg")
    }

    func testFallsBackToThePageTitleAndCollapsesSpaces() {
        let found = LinkPreviewRules.parse(html: "<html><title>\n  Plain   title \n here </title></html>", base: url("https://example.com"))
        XCTAssertEqual(found.title, "Plain title here")
        XCTAssertNil(found.image)
    }

    func testAPageWithNothingUsefulGivesNothing() {
        let found = LinkPreviewRules.parse(html: "<html><body>hello</body></html>", base: url("https://example.com"))
        XCTAssertNil(found.title)
        XCTAssertNil(found.image)
        XCTAssertNil(LinkPreviewRules.parse(html: "", base: url("https://example.com")).title)
        XCTAssertNil(LinkPreviewRules.parse(html: #"<meta property="og:title" content="">"#, base: url("https://example.com")).title)
    }

    func testMarkupInATitleIsJustText() {
        let found = LinkPreviewRules.parse(html: #"<meta property="og:title" content="&lt;script&gt;alert(1)&lt;/script&gt;">"#, base: url("https://example.com"))
        XCTAssertEqual(found.title, "<script>alert(1)</script>")
    }

    // MARK: What arrives from other phones

    private func preview(_ link: String, title: String? = "A title", image: Data? = nil) -> LinkPreview { LinkPreview(url: link, title: title, image: image) }

    func testAPreviewIsOnlyShownForALinkThatIsInTheText() {
        let p = preview("https://example.com/page")
        XCTAssertNotNil(Clean.linkPreview(p, in: "see https://example.com/page now"))
        XCTAssertNotNil(Clean.linkPreview(p, in: "see example.com/page now"), "Typed without https")
        XCTAssertNotNil(Clean.linkPreview(preview("https://example.com/"), in: "go to example.com"), "A closing slash doesn't matter")
        XCTAssertNotNil(Clean.linkPreview(p, in: "SEE HTTPS://EXAMPLE.COM/PAGE"), "Capital letters don't matter")
        XCTAssertNil(Clean.linkPreview(p, in: "see https://evil.example.net/page"), "A different site")
        XCTAssertNil(Clean.linkPreview(p, in: "see https://example.com/other"), "A different page")
        XCTAssertNil(Clean.linkPreview(p, in: "no link at all"))
        XCTAssertNil(Clean.linkPreview(p, in: ""))
        XCTAssertNil(Clean.linkPreview(p, in: nil))
        XCTAssertNil(Clean.linkPreview(nil, in: "https://example.com/page"))
    }

    func testOnlyPlainWebAddressesAreAccepted() {
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "mailto:a@b.com", "https://user:pw@example.com/x", "https://user@example.com/x",
                    "https:///nohost", "not a url", String(repeating: "https://example.com/", count: 40)] {
            XCTAssertNil(Clean.linkPreview(preview(bad), in: bad), String(bad.prefix(40)))
        }
        XCTAssertNotNil(Clean.linkPreview(preview("http://example.com/x"), in: "http://example.com/x"), "A plain http link is shown (it is only opened on tap)")
    }

    func testTheTitleAndPictureAreCleanedAndAnEmptyCardIsDropped() {
        let jpeg: Data = {
            let format = UIGraphicsImageRendererFormat.default(); format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 100, height: 60), format: format).image { UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 100, height: 60)) }.jpegData(compressionQuality: 0.6)!
        }()
        let link = "https://example.com/p"
        XCTAssertEqual(Clean.linkPreview(preview(link, title: "Two\nlines\u{202E} here"), in: link)?.title, "Two lines here")
        XCTAssertNil(Clean.linkPreview(preview(link, title: String(repeating: "x", count: 121)), in: link), "Too long a title and no picture: nothing to show")
        XCTAssertEqual(Clean.linkPreview(preview(link, title: String(repeating: "x", count: 121), image: jpeg), in: link)?.image, jpeg)
        XCTAssertNil(Clean.linkPreview(preview(link, title: nil, image: Data("junk".utf8)), in: link), "A picture that isn't one is dropped, leaving nothing")
        XCTAssertNil(Clean.linkPreview(preview(link, title: "  ", image: nil), in: link))
        XCTAssertEqual(Clean.linkPreview(preview(link, title: nil, image: jpeg), in: link)?.title, nil)
    }

    func testPayloadsAreCleanedThroughTheSameRules() {
        var payload = Payload(kind: .text, text: "see https://example.com/page", id: UUID().uuidString)
        payload.linkPreview = preview("https://example.com/page")
        XCTAssertNotNil(Clean.payload(payload).linkPreview)
        payload.linkPreview = preview("https://other.example.org/")
        XCTAssertNil(Clean.payload(payload).linkPreview)
    }

    func testNumberedAndNamedCharacterReferencesAreDecodedOnce() {
        XCTAssertEqual(LinkPreviewRules.decode("a &#x2022; b &#8226; c &#X41;&amp;&quot;"), "a \u{2022} b \u{2022} c A&\"")
        XCTAssertEqual(LinkPreviewRules.decode("&amp;#39;"), "&#39;")
        for untouched in ["AT&T; fish & chips", "&", "&#;", "&#x110000;", "&#xD800;", "&unknown;"] {
            XCTAssertEqual(LinkPreviewRules.decode(untouched), untouched)
        }
    }

    /// Uses the real network, so it is skipped when there is none.
    func testARealPageGivesItsTitle() async throws {
        let found = await WebLinkPreviews().preview(for: URL(string: "https://example.com")!)
        try XCTSkipIf(found == nil, "No network, or the page changed")
        XCTAssertEqual(found?.title, "Example Domain")
        XCTAssertEqual(found?.host, "example.com")
    }

    func testAnAddressThatMustNotBeContactedIsNeverFetched() async {
        let web = WebLinkPreviews()
        for bad in ["http://example.com", "https://localhost/", "https://192.168.0.1/", "https://printer.local/"] {
            let found = await web.preview(for: URL(string: bad)!)
            XCTAssertNil(found, bad)
        }
    }
}
