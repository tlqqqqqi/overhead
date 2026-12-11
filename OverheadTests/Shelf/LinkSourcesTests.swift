import Foundation
import Testing
@testable import Overhead

/// VK, Google Drive and Yandex Music links, read against the installed yt-dlp
/// 2026.11.23's `_VALID_URL` patterns (vk, vk:wallpost, GoogleDrive, yandexmusic:track).
struct LinkSourcesTests {
    @Test(arguments: [
        // vk: "/video<owner>_<id>" and "/clip<owner>_<id>" on vk.com, vk.ru and vkvideo.ru.
        "https://vk.com/video-77521_162222515",
        "https://vk.com/video205387401_165548505",
        "https://m.vk.com/video-77521_162222515",
        "https://new.vk.com/video205387401_165548505",
        "https://vk.ru/video-77521_162222515",
        "https://vkvideo.ru/video-77521_162222515",
        "https://vkvideo.ru/video-77521_162222515?list=ln-abc",
        "https://vk.com/clip-77521_456239018",
        "https://vkvideo.ru/clip-77521_456239018",
        // A video opened over another page: "?z=video<owner>_<id>".
        "https://vk.com/videos-77521?z=video-77521_162222515%2Fclub77521",
        "https://vk.com/somepage?z=video-1_2",
        "https://vk.com/?z=video-1_2",
        "https://vk.com/feed?a=1&z=clip-1_2",
        "https://vk.com/somepage?a=1&w=wall-1_2",
        // The embed player.
        "https://vk.com/video_ext.php?oid=-77521&id=162222515&hash=abc",
        // vk:wallpost: one post, "/wall<owner>_<id>" or "?w=wall<owner>_<id>".
        "https://vk.com/wall-23538238_35",
        "https://vk.com/bs.official?w=wall-23538238_35",
        // GoogleDrive: one file.
        "https://drive.google.com/file/d/0ByeS4oOUV-49Zzh4R1J6R09zazQ/edit?pli=1",
        "https://drive.google.com/file/d/1AbCdEfGhIjKlMnOpQrStUvWxYz012345/view?usp=sharing",
        "https://docs.google.com/file/d/0ByeS4oOUV-49Zzh4R1J6R09zazQ",
        "https://drive.google.com/uc?export=download&id=0ByeS4oOUV-49Zzh4R1J6R09zazQ",
        "https://drive.usercontent.google.com/download?id=0ByeS4oOUV-49Zzh4R1J6R09zazQ",
        // yandexmusic:track.
        "https://music.yandex.ru/album/540508/track/4878838",
        "http://music.yandex.com/album/540508/track/4878838",
        "https://music.yandex.by/album/540508/track/4878838?utm=x",
        "https://music.yandex.kz/album/540508/track/4878838",
        "https://music.yandex.ua/album/540508/track/4878838",
        "https://music.yandex.ru/track/4878838?utm_source=web",
    ])
    func singleItemsAreOffered(_ text: String) throws {
        #expect(VideoLink.isSupported(try #require(URL(string: text))))
    }

    @Test(arguments: [
        // VK profiles, communities, walls, a user's videos, playlists.
        "https://vk.com/",
        "https://vk.com/durov",
        "https://vk.com/id1",
        "https://vk.com/club77521",
        "https://vk.com/wall-23538238",
        "https://vk.com/videos-77521",
        "https://vkvideo.ru/@someone",
        "https://vkvideo.ru/@someone/all",
        "https://vkvideo.ru/playlist/-77521_3",
        "https://vk.com/video/playlist/-77521_3",
        "https://vk.com/video-77521",
        "https://vk.com/feed",
        // A wall post exists on vk.com only.
        "https://vkvideo.ru/wall-23538238_35",
        "https://notvk.com/video-1_2",
        // Only the exact "z" and "w" items, with a valid value.
        "https://vk.com/feed?fizz=video-1_2",
        "https://vk.com/feed?z=photo-1_2",
        "https://vk.com/feed?z=video-abc",
        "https://vk.com/feed?w=wallx",
        "https://vk.com/feed?ww=wall-1_2",
        // Google Drive folders, the home and Docs.
        "https://drive.google.com/drive/folders/1AbCdEfGhIjKlMnOpQrStUvWxYz012345",
        "https://drive.google.com/drive/u/0/folders/1AbCdEfGhIjKlMnOpQrStUvWxYz012345",
        "https://drive.google.com/open?id=1AbCdEfGhIjKlMnOpQrStUvWxYz012345",
        "https://drive.google.com/",
        "https://drive.google.com/file/d/short",
        "https://docs.google.com/document/d/1AbCdEfGhIjKlMnOpQrStUvWxYz012345/edit",
        "https://www.google.com/file/d/0ByeS4oOUV-49Zzh4R1J6R09zazQ",
        // Yandex Music albums, playlists, artists.
        "https://music.yandex.ru/album/540508",
        "https://music.yandex.ru/users/someone/playlists/1245",
        "https://music.yandex.ru/artist/79215/tracks",
        "https://music.yandex.ru/",
        "https://music.yandex.de/album/540508/track/4878838",
        "https://yandex.ru/album/540508/track/4878838",
    ])
    func listsProfilesAndOtherPagesAreNot(_ text: String) throws {
        #expect(!VideoLink.isSupported(try #require(URL(string: text))))
    }

    @Test(arguments: [
        ("https://vk.com/video-77521_162222515", "VK"),
        ("https://vkvideo.ru/clip-1_2", "VK"),
        ("https://vk.ru/video-1_2", "VK"),
        ("https://drive.google.com/file/d/0ByeS4oOUV-49Zzh4R1J6R09zazQ/view", "Google Drive"),
        ("https://drive.usercontent.google.com/download?id=0ByeS4oOUV-49Zzh4R1J6R09zazQ", "Google Drive"),
        ("https://music.yandex.ru/album/1/track/2", "Yandex Music"),
        ("https://music.yandex.com/album/1/track/2", "Yandex Music"),
    ])
    func theSiteReadsLikeItsName(_ text: String, _ site: String) throws {
        #expect(VideoLink.site(of: try #require(URL(string: text))) == site)
    }

    @Test(arguments: [
        ("https://vk.com/video-77521_162222515", "-77521_162222515"),
        ("https://vk.com/videos-77521?z=video-77521_162222515%2Fclub77521", "-77521_162222515"),
        ("https://vkvideo.ru/clip-1_2", "-1_2"),
        ("https://vk.com/wall-23538238_35", "-23538238_35"),
        ("https://vk.com/?z=video-1_2", "-1_2"),
        ("https://vk.com/bs.official?w=wall-23538238_35", "-23538238_35"),
        ("https://vk.com/video_ext.php?oid=-77521&id=162222515", "-77521_162222515"),
        ("https://drive.google.com/file/d/0ByeS4oOUV-49Zzh4R1J6R09zazQ/edit?pli=1", "0ByeS4oOUV-49Zzh4R1J6R09zazQ"),
        ("https://drive.google.com/uc?export=download&id=0ByeS4oOUV-49Zzh4R1J6R09zazQ", "0ByeS4oOUV-49Zzh4R1J6R09zazQ"),
        ("https://music.yandex.ru/album/540508/track/4878838", "4878838"),
        ("https://music.yandex.ru/track/4878838", "4878838"),
    ])
    func theIDComesFromTheLink(_ text: String, _ id: String) throws {
        #expect(VideoLink.videoID(of: try #require(URL(string: text))) == id)
    }

    /// Pasted, these would make yt-dlp save every item loose in Downloads.
    @Test(arguments: [
        "https://vkvideo.ru/@someone",
        "https://vkvideo.ru/playlist/-77521_3",
        "https://vk.com/video/playlist/-77521_3",
        "https://music.yandex.ru/album/540508",
        "https://music.yandex.ru/users/someone/playlists/1245",
        "https://music.yandex.ru/artist/79215/tracks",
        "https://music.yandex.ru/artist/79215/albums",
        "https://music.yandex.ru/playlists/0a1b2c3d-0000-4000-8000-000000000000",
    ])
    func listPagesAreListOnly(_ text: String) throws {
        #expect(VideoLink.isListOnly(try #require(URL(string: text))))
    }

    @Test(arguments: [
        "https://music.yandex.ru/album/540508/track/4878838",
        "https://vk.com/video-1_2",
        "https://drive.google.com/file/d/0ByeS4oOUV-49Zzh4R1J6R09zazQ/view",
    ])
    func singleItemsAreNotListOnly(_ text: String) throws {
        #expect(!VideoLink.isListOnly(try #require(URL(string: text))))
    }

    @Test func aYandexMusicTrackIsAudioByDefault() throws {
        #expect(VideoLink.prefersAudio(try #require(URL(string: "https://music.yandex.ru/album/540508/track/4878838"))))
        #expect(!VideoLink.prefersAudio(try #require(URL(string: "https://vk.com/video-1_2"))))
        #expect(!VideoLink.prefersAudio(try #require(URL(string: "https://youtu.be/Xy12AbCd-34"))))
    }

    @Test func aCopiedTrackLinkIsOffered() {
        let memory = LinkMemory()
        let link = "https://music.yandex.ru/album/540508/track/4878838"
        #expect(memory.offer(for: .text(link), changeCount: 2)
            == LinkOffer(changeCount: 2, link: URL(string: link), host: "music.yandex.ru"))
    }
}
