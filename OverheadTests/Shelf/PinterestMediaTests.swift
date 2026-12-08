import Foundation
import Testing
@testable import Overhead

/// The media rules of the "Pinterest Media Downloader" extension (`settings.js` `extractMedia`), with its offline
/// test cases, on synthetic pin JSON.
struct PinterestMediaTests {
    static let h = "https://i.pinimg.com/"
    static let hash = "2b/43/4f/2b434fc5c831e4bff93e0edbcb83f7bb"

    static func pin(_ json: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func urls(_ items: [PinterestMediaItem]) -> [String] { items.map(\.url.absoluteString) }

    // MARK: video

    @Test func aVideoPinTakesItsBestMP4H264BeforeHEVCThenTheLargest() throws {
        let pin = try Self.pin("""
        {"images": {"orig": {"url": "\(Self.h)originals/\(Self.hash).jpg", "width": 1080}},
         "videos": {"video_list": {
            "V_720P": {"url": "https://v1.pinimg.com/videos/mc/720p/a.mp4", "width": 720, "height": 1280},
            "V_1080P_HEVC": {"url": "https://v1.pinimg.com/videos/mc/hevc/b.mp4", "width": 1080, "height": 1920},
            "V_EXP7": {"url": "https://v1.pinimg.com/videos/mc/expmp4/c.mp4", "width": 1080, "height": 1920},
            "V_HLSV4": {"url": "https://v1.pinimg.com/videos/mc/hls/d.m3u8", "width": 1080, "height": 1920}}}}
        """)
        let media = PinterestMedia.extract(pin)
        #expect(urls(media.items) == ["https://v1.pinimg.com/videos/mc/expmp4/c.mp4"])
        #expect(media.items.first?.kind == .video)
        #expect(media.videoMissing == 0)
    }

    @Test func anHLSOnlyVideoIsAVideoNotItsCover() throws {
        let hls = "https://v1.pinimg.com/videos/iht/hls/4f/fa/d3/4ffad3fb6453c86319501e5a1d83839c.m3u8"
        let pin = try Self.pin("""
        {"images": {"orig": {"url": "\(Self.h)originals/\(Self.hash).jpg", "width": 900}}, "videos": null,
         "story_pin_data": {"pages": [{"image": {"images": {"originals": {"url": "\(Self.h)originals/\(Self.hash).jpg"}}},
           "blocks": [{"video": {"video_list": {"V_HLSV3_MOBILE": {"url": "\(hls)", "width": 900, "height": 720}}}}]}]}}
        """)
        let media = PinterestMedia.extract(pin)
        #expect(urls(media.items) == [hls])
        #expect(media.items.first?.kind == .video)
        #expect(media.items.first?.isStream == true)
        #expect(media.videoMissing == 0)
    }

    @Test func mp4WinsOverHLSAndHLSFromAnotherHostIsIgnored() throws {
        let both = try Self.pin("""
        {"V_HLSV3_MOBILE": {"url": "https://v1.pinimg.com/x.m3u8"}, "V_720P": {"url": "https://v1.pinimg.com/videos/mc/720p/a.mp4"}}
        """)
        #expect(PinterestMedia.bestVideo(both)?.absoluteString == "https://v1.pinimg.com/videos/mc/720p/a.mp4")
        let foreign = try Self.pin(#"{"V_HLS": {"url": "https://evil.com/x.m3u8"}}"#)
        #expect(PinterestMedia.bestVideo(foreign) == nil)
    }

    @Test func aVideoPinWithNoUsableFileIsReportedNeverSavedAsItsCover() throws {
        let pin = try Self.pin("""
        {"images": {"orig": {"url": "\(Self.h)originals/\(Self.hash).jpg", "width": 900}},
         "videos": {"video_list": {"V_DASH": {"url": "https://v1.pinimg.com/videos/x.mpd"}}}}
        """)
        let media = PinterestMedia.extract(pin)
        #expect(media.items.isEmpty)
        #expect(media.videoMissing == 1)
    }

    // MARK: image

    @Test func anImagePinTakesItsOriginal() throws {
        let pin = try Self.pin("""
        {"images": {"236x": {"url": "\(Self.h)236x/\(Self.hash).jpg", "width": 236},
                    "orig": {"url": "\(Self.h)originals/\(Self.hash).jpg", "width": 399}}}
        """)
        let media = PinterestMedia.extract(pin)
        #expect(urls(media.items) == ["\(Self.h)originals/\(Self.hash).jpg"])
        #expect(media.items.first?.kind == .image)
    }

    @Test func withoutAnOriginalTheWidestImageWins() throws {
        let pin = try Self.pin("""
        {"images": {"236x": {"url": "\(Self.h)236x/\(Self.hash).jpg", "width": 236},
                    "736x": {"url": "\(Self.h)736x/\(Self.hash).jpg", "width": 736},
                    "474x": {"url": "\(Self.h)474x/\(Self.hash).jpg", "width": 474}}}
        """)
        #expect(urls(PinterestMedia.extract(pin).items) == ["\(Self.h)736x/\(Self.hash).jpg"])
    }

    @Test func aGIFOriginalIsAGIF() throws {
        let pin = try Self.pin(#"{"images": {"originals": {"url": "https://i.pinimg.com/originals/a/b/c.gif"}}}"#)
        #expect(PinterestMedia.extract(pin).items.first?.kind == .gif)
    }

    @Test func mediaOffPinterestsImageHostsIsNeverTaken() throws {
        let pin = try Self.pin("""
        {"images": {"orig": {"url": "https://evil.com/originals/a.jpg", "width": 2000},
                    "736x": {"url": "http://i.pinimg.com/736x/a.jpg", "width": 736},
                    "474x": {"url": "https://user@i.pinimg.com/474x/a.jpg", "width": 474}}}
        """)
        #expect(PinterestMedia.extract(pin).items.isEmpty)
    }

    // MARK: idea pins and carousels

    @Test func anIdeaPinGivesEveryPageInOrder() throws {
        let pin = try Self.pin("""
        {"images": {"orig": {"url": "\(Self.h)originals/00/00/00/cover.jpg"}},
         "story_pin_data": {"pages": [
            {"blocks": [{"image": {"images": {"originals": {"url": "\(Self.h)originals/a/a/a/one.jpg"}}}}]},
            {"blocks": [{"video": {"video_list": {"V_720P": {"url": "https://v1.pinimg.com/videos/two.mp4", "width": 720, "height": 1280}}}},
                        {"text": "a caption block"}]},
            {"blocks": [{"image": {"images": {"originals": {"url": "\(Self.h)originals/c/c/c/three.png"}}}},
                        {"image": {"images": {"originals": {"url": "\(Self.h)originals/a/a/a/one.jpg"}}}}]}]}}
        """)
        let media = PinterestMedia.extract(pin)
        #expect(urls(media.items) == [
            "\(Self.h)originals/a/a/a/one.jpg", "https://v1.pinimg.com/videos/two.mp4", "\(Self.h)originals/c/c/c/three.png",
        ])
        #expect(media.items.map(\.kind) == [.image, .video, .image])
    }

    @Test func anIdeaPinPageListedAsJPGThatIsThePinsPNGUsesThePinsOwnOriginal() throws {
        let pin = try Self.pin("""
        {"images": {"736x": {"url": "\(Self.h)736x/\(Self.hash).jpg", "width": 736},
                    "orig": {"url": "\(Self.h)originals/\(Self.hash).png", "width": 4591}},
         "story_pin_data": {"pages": [{"blocks": [{"image": {"images": {
            "originals": {"url": "\(Self.h)originals/\(Self.hash).jpg", "width": 4591},
            "736x": {"url": "\(Self.h)736x/\(Self.hash).jpg", "width": 736}}}}]}]}}
        """)
        let media = PinterestMedia.extract(pin)
        #expect(urls(media.items) == ["\(Self.h)originals/\(Self.hash).png"])
        #expect(media.items.first?.kind == .image)
    }

    @Test func anIdeaPinPageWithAnotherPictureKeepsItsOwnURL() throws {
        let other = "\(Self.h)originals/aa/bb/cc/aabbcc00000000000000000000000000.jpg"
        let pin = try Self.pin("""
        {"images": {"orig": {"url": "\(Self.h)originals/\(Self.hash).png", "width": 4591}},
         "story_pin_data": {"pages": [{"blocks": [{"image": {"images": {"originals": {"url": "\(other)"}}}}]}]}}
        """)
        #expect(urls(PinterestMedia.extract(pin).items) == [other])
    }

    @Test func aCarouselGivesEverySlotInOrder() throws {
        let pin = try Self.pin("""
        {"images": {"orig": {"url": "\(Self.h)originals/00/00/00/cover.jpg"}},
         "carousel_data": {"carousel_slots": [
            {"images": {"orig": {"url": "\(Self.h)originals/1/1/1/one.jpg"}}},
            {"images": {"orig": {"url": "\(Self.h)originals/2/2/2/two.gif"}}},
            {"videos": {"video_list": {"V_720P": {"url": "https://v1.pinimg.com/videos/three.mp4"}}}}]}}
        """)
        let media = PinterestMedia.extract(pin)
        #expect(urls(media.items) == [
            "\(Self.h)originals/1/1/1/one.jpg", "\(Self.h)originals/2/2/2/two.gif", "https://v1.pinimg.com/videos/three.mp4",
        ])
        #expect(media.items.map(\.kind) == [.image, .gif, .video])
    }

    @Test func anIdeaPinVideoPageWithNoFileIsCountedAndTheRestKept() throws {
        let pin = try Self.pin("""
        {"story_pin_data": {"pages": [
            {"blocks": [{"video": {"video_list": {"V_DASH": {"url": "https://v1.pinimg.com/x.mpd"}}}}]},
            {"blocks": [{"image": {"images": {"orig": {"url": "\(Self.h)originals/1/1/1/one.jpg"}}}}]}]}}
        """)
        let media = PinterestMedia.extract(pin)
        #expect(urls(media.items) == ["\(Self.h)originals/1/1/1/one.jpg"])
        #expect(media.videoMissing == 1)
    }

    // MARK: the pin record

    @Test func thePinsTitleIsItsTitleElseItsGridTitle() throws {
        let titled = try Self.pin(#"{"id": "1", "title": " Origami ", "grid_title": "x", "images": {"orig": {"url": "https://i.pinimg.com/originals/a.jpg"}}}"#)
        #expect(PinterestMedia.pin(from: titled, id: "1")?.title == "Origami")
        let grid = try Self.pin(#"{"id": "1", "title": "", "grid_title": "Grid", "images": {"orig": {"url": "https://i.pinimg.com/originals/a.jpg"}}}"#)
        #expect(PinterestMedia.pin(from: grid, id: "1")?.title == "Grid")
        let none = try Self.pin(#"{"id": "1", "title": "", "images": {"orig": {"url": "https://i.pinimg.com/originals/a.jpg"}}}"#)
        #expect(PinterestMedia.pin(from: none, id: "1")?.title == "")
    }

    @Test func aPinWithNoMediaAndNoVideoIsNoPin() throws {
        #expect(PinterestMedia.pin(from: try Self.pin(#"{"id": "1", "title": "x"}"#), id: "1") == nil)
    }

    // MARK: download candidates (the extension's mediaCandidates)

    @Test func anOriginalWithAWrongExtensionTriesTheOthersThenThe736xCopy() throws {
        let jpg = try #require(URL(string: "\(Self.h)originals/\(Self.hash).jpg"))
        #expect(PinterestMedia.candidates(for: jpg).map(\.absoluteString) == [
            "\(Self.h)originals/\(Self.hash).jpg", "\(Self.h)originals/\(Self.hash).png",
            "\(Self.h)originals/\(Self.hash).webp", "\(Self.h)736x/\(Self.hash).jpg",
        ])
        let png = try #require(URL(string: "\(Self.h)originals/\(Self.hash).png"))
        #expect(PinterestMedia.candidates(for: png).first == png)
        #expect(PinterestMedia.candidates(for: png).map(\.absoluteString).contains("\(Self.h)originals/\(Self.hash).jpg"))
    }

    @Test(arguments: [
        "https://i.pinimg.com/originals/2b/43/4f/x.gif",
        "https://v1.pinimg.com/videos/mc/720p/a/b/c.mp4",
        "https://i.pinimg.com/736x/2b/43/4f/x.jpg",
    ])
    func gifsVideosAndSizedCopiesHaveNoFallback(_ text: String) throws {
        let url = try #require(URL(string: text))
        #expect(PinterestMedia.candidates(for: url) == [url])
    }
}
