import Foundation
import Testing
@testable import Overhead

/// YouTube playlist links: a playlist page or a watch link carrying `list=`. Mix and auto
/// lists are generated per viewer or endless, so they are never playlists; YouTube Music's
/// curated playlists ("RDCLAK...") are finite, so they are.
struct PlaylistLinkTests {
    @Test(arguments: [
        ("https://www.youtube.com/playlist?list=PLabc123", "PLabc123"),
        ("https://youtube.com/playlist?list=PLabc123&si=x", "PLabc123"),
        ("https://m.youtube.com/playlist?list=OLAK5uy_x", "OLAK5uy_x"),
        ("https://www.youtube.com/watch?v=aBcDeFgHiJk&list=PLabc123&index=3", "PLabc123"),
        ("https://music.youtube.com/watch?v=aBcDeFgHiJk&list=PLabc123", "PLabc123"),
        ("https://youtu.be/aBcDeFgHiJk?list=PLabc123", "PLabc123"),
        ("https://www.youtube.com/playlist?list=RDCLAK5uy_x", "RDCLAK5uy_x"),
        ("https://music.youtube.com/playlist?list=RDCLAK5uy_x", "RDCLAK5uy_x"),
        ("https://music.youtube.com/watch?v=aBcDeFgHiJk&list=RDCLAK5uy_x", "RDCLAK5uy_x"),
    ])
    func playlistLinksGiveTheirID(_ text: String, _ id: String) throws {
        #expect(VideoLink.playlistID(of: try #require(URL(string: text))) == id)
    }

    @Test(arguments: [
        "https://www.youtube.com/watch?v=aBcDeFgHiJk&list=RDaBcDeFgHiJk",
        "https://www.youtube.com/watch?v=aBcDeFgHiJk&list=RDMMaBcDeFgHiJk",
        "https://www.youtube.com/watch?v=aBcDeFgHiJk&list=ULxyz",
        "https://www.youtube.com/playlist?list=LL",
        "https://www.youtube.com/playlist?list=WL",
        "https://www.youtube.com/playlist?list=RDaBcDeFgHiJk",
        "https://www.youtube.com/watch?v=aBcDeFgHiJk",
        "https://www.youtube.com/watch?v=aBcDeFgHiJk&list=",
        "https://vimeo.com/123?list=PLabc123",
        "https://example.com/playlist?list=PLabc123",
    ])
    func mixAutoAndOtherLinksGiveNoPlaylist(_ text: String) throws {
        #expect(VideoLink.playlistID(of: try #require(URL(string: text))) == nil)
    }

    @Test func aPlaylistPageIsSupportedAndKnownAsOne() throws {
        let page = try #require(URL(string: "https://www.youtube.com/playlist?list=PLabc123"))
        #expect(VideoLink.isSupported(page))
        #expect(VideoLink.isPlaylistPage(page))
        let watch = try #require(URL(string: "https://www.youtube.com/watch?v=aBcDeFgHiJk&list=PLabc123"))
        #expect(VideoLink.isSupported(watch))
        #expect(!VideoLink.isPlaylistPage(watch))
    }

    @Test func aYouTubeMusicPlaylistPageIsSupportedAndKnownAsOne() throws {
        let page = try #require(URL(string: "https://music.youtube.com/playlist?list=RDCLAK5uy_x"))
        #expect(VideoLink.isSupported(page))
        #expect(VideoLink.isPlaylistPage(page))
        #expect(!VideoLink.isListOnly(page))
    }

    @Test(arguments: [
        "https://www.youtube.com/playlist?list=RDaBcDeFgHiJk",
        "https://music.youtube.com/playlist?list=RDMMx",
        "https://www.youtube.com/playlist?list=WL",
        "https://www.youtube.com/playlist?list=LL",
        "https://www.youtube.com/playlist",
    ])
    func aListPageThatIsNoPlaylistIsListOnly(_ text: String) throws {
        #expect(VideoLink.isListOnly(try #require(URL(string: text))))
    }

    @Test(arguments: [
        "https://www.youtube.com/watch?v=aBcDeFgHiJk&list=RDaBcDeFgHiJk",
        "https://www.youtube.com/playlist?list=PLabc123",
        "https://vimeo.com/123",
    ])
    func aVideoOrARealPlaylistIsNotListOnly(_ text: String) throws {
        #expect(!VideoLink.isListOnly(try #require(URL(string: text))))
    }

    @Test(arguments: [
        "https://www.youtube.com/playlist?list=RDaBcDeFgHiJk",
        "https://www.youtube.com/playlist?list=WL",
        "https://www.youtube.com/playlist",
        "https://www.youtube.com/playlist?list=",
    ])
    func aMixOrEmptyPlaylistPageIsNotOffered(_ text: String) throws {
        let page = try #require(URL(string: text))
        #expect(!VideoLink.isSupported(page))
        #expect(!VideoLink.isPlaylistPage(page))
        #expect(LinkMemory().offer(for: .text(text), changeCount: 1) == nil)
    }

    @Test func aCopiedPlaylistPageIsOffered() {
        let text = "https://www.youtube.com/playlist?list=PLabc123"
        #expect(LinkMemory().offer(for: .text(text), changeCount: 1)?.link == URL(string: text))
    }

    @Test func aPlaylistEntryDownloadsItsOwnWatchLink() {
        #expect(VideoLink.watchLink(videoID: "aBcDeFgHiJk") == URL(string: "https://www.youtube.com/watch?v=aBcDeFgHiJk"))
        #expect(VideoLink.videoID(of: VideoLink.watchLink(videoID: "a-b_c")) == "a-b_c")
    }
}
