import Foundation
import Testing
@testable import Overhead

struct VideoLinkTests {
    @Test(arguments: [
        "https://www.youtube.com/watch?v=aBcDeFgHiJk",
        "https://youtube.com/watch?v=aBcDeFgHiJk&t=42",
        "https://m.youtube.com/watch?v=aBcDeFgHiJk",
        "https://music.youtube.com/watch?v=aBcDeFgHiJk",
        "https://youtu.be/aBcDeFgHiJk?si=x",
        "https://www.youtube.com/shorts/aBcDeFgHiJk",
        "https://www.youtube.com/live/aBcDeFgHiJk",
        "https://vimeo.com/123456",
        "https://x.com/someone/status/123",
        "https://twitter.com/someone/status/123",
        "https://www.instagram.com/reel/abc/",
        "https://www.tiktok.com/@someone/video/123",
        // Instagram's newer links name the account first.
        "https://www.instagram.com/someone/reel/abc/",
        "https://www.instagram.com/someone/p/abc/",
        // TikTok's share-sheet short links and embeds (yt-dlp's vm.tiktok and tiktok).
        "https://vm.tiktok.com/ZMabc123/",
        "https://vt.tiktok.com/ZSabc123/",
        "https://www.tiktok.com/t/ZTabc123/",
        "https://www.tiktok.com/embed/v2/123",
        // Rutube (yt-dlp's rutube: a 32-character id, or a number for an embed).
        "https://rutube.ru/video/0123456789abcdef0123456789abcdef/",
        "https://rutube.ru/video/private/0123456789abcdef0123456789abcdef/?p=x",
        "https://rutube.ru/play/embed/0123456789abcdef0123456789abcdef",
        "https://rutube.ru/live/video/0123456789abcdef0123456789abcdef/",
        "https://rutube.ru/video/embed/6722881",
        "https://www.twitch.tv/videos/123",
        "https://www.dailymotion.com/video/x8abc",
        "https://www.reddit.com/r/videos/comments/abc/title/",
        "https://v.redd.it/abc123",
        "https://fb.watch/abc/",
        "http://youtu.be/aBcDeFgHiJk",
    ])
    func videoPagesAreSupported(_ text: String) throws {
        #expect(VideoLink.isSupported(try #require(URL(string: text))))
    }

    @Test(arguments: [
        "https://www.youtube.com/",
        "https://www.youtube.com/@channel",
        "https://www.youtube.com/results?search_query=x",
        "https://youtu.be/",
        "https://example.com/watch?v=aBcDeFgHiJk",
        "https://notyoutube.com/watch?v=aBcDeFgHiJk",
        "https://vimeo.com/",
        "https://x.com/someone",
        // Profiles and channels list many videos; yt-dlp's Instagram profile reader is broken.
        "https://www.instagram.com/someone",
        "https://www.instagram.com/someone/",
        "https://www.instagram.com/explore/tags/cats/",
        "https://www.tiktok.com/@someone",
        "https://rutube.ru/",
        "https://rutube.ru/channel/639184/videos/",
        "https://rutube.ru/plst/308547/",
        "https://rutube.ru/video/person/313878/",
        "https://rutube.ru/video/notanid/",
        "file:///Users/x/clip.mp4",
        "ftp://youtube.com/watch?v=a",
    ])
    func otherLinksAreNot(_ text: String) throws {
        #expect(!VideoLink.isSupported(try #require(URL(string: text))))
    }

    @Test func theClipboardTextMustBeOneWebLink() {
        #expect(VideoLink.parse("  https://youtu.be/aBcDeFgHiJk \n") == URL(string: "https://youtu.be/aBcDeFgHiJk"))
        #expect(VideoLink.parse("watch this https://youtu.be/aBcDeFgHiJk") == nil)
        #expect(VideoLink.parse("hello") == nil)
        #expect(VideoLink.parse("") == nil)
        #expect(VideoLink.parse("file:///etc/hosts") == nil)
    }

    @Test(arguments: [
        ("https://www.youtube.com/watch?v=a", "YouTube"),
        ("https://youtu.be/a", "YouTube"),
        ("https://music.youtube.com/watch?v=a", "YouTube"),
        ("https://vimeo.com/1", "Vimeo"),
        ("https://x.com/a/status/1", "X"),
        ("https://twitter.com/a/status/1", "X"),
        ("https://www.instagram.com/reel/a/", "Instagram"),
        ("https://www.tiktok.com/@a/video/1", "TikTok"),
        ("https://v.redd.it/a", "Reddit"),
        ("https://rutube.ru/video/0123456789abcdef0123456789abcdef/", "Rutube"),
        ("https://vm.tiktok.com/ZMabc/", "TikTok"),
        ("https://www.example.com/clip", "example.com"),
    ])
    func theSiteReadsLikeItsName(_ text: String, _ site: String) throws {
        #expect(VideoLink.site(of: try #require(URL(string: text))) == site)
    }

    @Test func theHostDropsWww() throws {
        #expect(VideoLink.host(of: try #require(URL(string: "https://www.youtube.com/watch?v=a"))) == "youtube.com")
        #expect(VideoLink.host(of: try #require(URL(string: "https://youtu.be/a"))) == "youtu.be")
    }

    @Test(arguments: [
        ("https://www.youtube.com/watch?v=Xy12AbCd-34&t=1", "Xy12AbCd-34"),
        ("https://youtu.be/Xy12AbCd-34?si=abc", "Xy12AbCd-34"),
        ("https://www.youtube.com/shorts/Xy12AbCd-34", "Xy12AbCd-34"),
        ("https://vimeo.com/123456", "123456"),
        ("https://x.com/a/status/987", "987"),
    ])
    func theVideoIDComesFromTheLink(_ text: String, _ id: String) throws {
        #expect(VideoLink.videoID(of: try #require(URL(string: text))) == id)
    }

    @Test func aLinkWithoutAnIDHasNone() throws {
        #expect(VideoLink.videoID(of: try #require(URL(string: "https://www.example.com/"))) == nil)
    }
}

struct LinkMemoryTests {
    private let video = "https://youtu.be/aBcDeFgHiJk"

    @Test func aVideoLinkOnTheClipboardIsOffered() {
        let memory = LinkMemory()
        let offer = memory.offer(for: .text(video), changeCount: 7)
        #expect(offer == LinkOffer(changeCount: 7, link: URL(string: video), host: "youtu.be"))
    }

    @Test func otherClipboardContentIsNotOffered() {
        let memory = LinkMemory()
        #expect(memory.offer(for: .nothing, changeCount: 1) == nil)
        #expect(memory.offer(for: .text("hello"), changeCount: 1) == nil)
        #expect(memory.offer(for: .text("https://example.com/page"), changeCount: 1) == nil)
    }

    @Test func aDismissedLinkIsNotOfferedAgainEvenWhenCopiedAgain() throws {
        var memory = LinkMemory()
        let offer = try #require(memory.offer(for: .text(video), changeCount: 7))
        memory.dismiss(offer)
        #expect(memory.offer(for: .text(video), changeCount: 7) == nil)
        #expect(memory.offer(for: .text(" \(video)\n"), changeCount: 9) == nil)
        #expect(memory.offer(for: .text("https://youtu.be/other"), changeCount: 10) != nil)
    }

    @Test func aDownloadedLinkIsNotOfferedAgain() throws {
        var memory = LinkMemory()
        memory.used(try #require(URL(string: video)))
        #expect(memory.offer(for: .text(video), changeCount: 3) == nil)
    }

    /// Without "Allow" for pasting, only the system's pattern check runs: the card offers a
    /// link whose site is unknown until the user clicks download.
    @Test func aWebLinkThatCannotBeReadSilentlyIsOfferedWithoutAHost() {
        let memory = LinkMemory()
        #expect(memory.offer(for: .hiddenWebLink, changeCount: 4) == LinkOffer(changeCount: 4, link: nil, host: nil))
    }

    @Test func aDismissedHiddenLinkStaysDismissedUntilTheClipboardChanges() throws {
        var memory = LinkMemory()
        let offer = try #require(memory.offer(for: .hiddenWebLink, changeCount: 4))
        memory.dismiss(offer)
        #expect(memory.offer(for: .hiddenWebLink, changeCount: 4) == nil)
        #expect(memory.offer(for: .hiddenWebLink, changeCount: 5) != nil)
    }
}
