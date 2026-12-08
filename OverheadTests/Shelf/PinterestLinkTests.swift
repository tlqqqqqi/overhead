import Foundation
import Testing
@testable import Overhead

/// Which Pinterest links raise the download card.
struct PinterestLinkTests {
    @Test(arguments: [
        ("https://www.pinterest.com/pin/664281013778109217/", "664281013778109217"),
        ("https://pinterest.com/pin/664281013778109217", "664281013778109217"),
        ("https://ru.pinterest.com/pin/123456789012345678/", "123456789012345678"),
        ("https://www.pinterest.co.uk/pin/876543210987654321/sent/?invite_code=x&sfo=1", "876543210987654321"),
        ("https://uk.pinterest.com/pin/876543210987654321/sent/", "876543210987654321"),
        ("https://www.pinterest.com.au/pin/123/", "123"),
        ("https://www.pinterest.de/pin/123/", "123"),
        ("https://www.pinterest.jp/pin/123/", "123"),
        ("http://pinterest.fr/pin/123/", "123"),
        // The pin's title slug before its id.
        ("https://www.pinterest.com/pin/origami-rifle--664281013778109217/", "664281013778109217"),
    ])
    func pinLinksNameTheirPin(_ text: String, _ id: String) throws {
        let url = try #require(URL(string: text))
        #expect(PinterestLink.pinID(of: url) == id)
        #expect(VideoLink.isSupported(url))
        #expect(VideoLink.site(of: url) == "Pinterest")
        #expect(VideoLink.videoID(of: url) == id)
    }

    @Test(arguments: ["https://pin.it/Ab3dE5f", "https://pin.it/Ab3dE5f/", "http://pin.it/abc"])
    func shortLinksAreOfferedBeforeTheyAreResolved(_ text: String) throws {
        let url = try #require(URL(string: text))
        #expect(PinterestLink.isShortLink(url))
        #expect(PinterestLink.pinID(of: url) == nil)
        #expect(PinterestLink.handles(url))
        #expect(VideoLink.isSupported(url))
        #expect(VideoLink.site(of: url) == "Pinterest")
    }

    @Test(arguments: [
        // Home, boards, profiles, search, ideas: not one pin.
        "https://www.pinterest.com/",
        "https://www.pinterest.com/someone/",
        "https://www.pinterest.com/someone/my-board/",
        "https://www.pinterest.com/search/pins/?q=cats",
        "https://www.pinterest.com/ideas/cats/123/",
        "https://www.pinterest.com/pin/",
        "https://www.pinterest.com/pin/not-a-number/",
        "https://pin.it/",
        // Look-alike hosts.
        "https://pinterest.evil.com/pin/123/",
        "https://www.pinterest.com.evil.net/pin/123/",
        "https://notpinterest.com/pin/123/",
        "https://evilpinterest.com/pin/123/",
        "https://pin.it.evil.com/abc",
        "ftp://www.pinterest.com/pin/123/",
    ])
    func otherLinksAreNotPins(_ text: String) throws {
        let url = try #require(URL(string: text))
        #expect(!PinterestLink.handles(url))
        #expect(!VideoLink.isSupported(url))
    }

    @Test func aCopiedPinLinkIsOffered() throws {
        let memory = LinkMemory()
        let offer = memory.offer(for: .text("https://ru.pinterest.com/pin/123456789012345678/"), changeCount: 3)
        #expect(offer?.link == URL(string: "https://ru.pinterest.com/pin/123456789012345678/"))
        #expect(memory.offer(for: .text("https://pin.it/Ab3dE5f"), changeCount: 4) != nil)
        #expect(memory.offer(for: .text("https://www.pinterest.com/someone/board/"), changeCount: 5) == nil)
    }

    @Test func thePinPageIsTheCanonicalLink() {
        #expect(PinterestLink.pinPage("123") == URL(string: "https://www.pinterest.com/pin/123/"))
    }
}
