import Foundation
import Testing
@testable import Overhead

/// A scripted web for the resolver and the downloader: every request is recorded; answers
/// are given per kind of request, in order (the last one repeats).
final class FakePinterestHTTP: PinterestHTTP, @unchecked Sendable {
    struct Answer {
        var status: Int
        var body: String
    }

    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var resource: [String: [Answer]] = [:]
    var page: [Answer] = [Answer(status: 200, body: "<html></html>")]
    var redirects: [URL: URL] = [:]
    /// Media URL -> status; 200 writes `bytes` of the URL's own text.
    var media: [String: Int] = [:]
    private var _fetched: [URL] = []

    var requests: [URLRequest] { lock.withLock { _requests } }
    var fetched: [URL] { lock.withLock { _fetched } }

    /// The field set keys asked of PinResource, in order.
    var resourceKeys: [String] {
        requests.compactMap { request -> String? in
            guard let url = request.url, url.path.contains("PinResource"),
                  let data = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "data" })?.value,
                  let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
                  let options = json["options"] as? [String: Any]
            else { return nil }
            return options["field_set_key"] as? String
        }
    }

    var pageRequests: Int { requests.filter { $0.url?.path.hasPrefix("/pin/") == true }.count }

    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let answer: Answer = lock.withLock {
            _requests.append(request)
            if url.path.contains("PinResource") {
                let key = resourceKeys(of: url)
                let list = resource[key] ?? [Answer(status: 500, body: "")]
                let index = _requests.filter { $0.url.map(resourceKeys(of:)) == key }.count - 1
                return list[min(index, list.count - 1)]
            }
            let index = _requests.filter { $0.url?.path.hasPrefix("/pin/") == true }.count - 1
            return page[min(index, page.count - 1)]
        }
        return (Data(answer.body.utf8), HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil)!)
    }

    private func resourceKeys(of url: URL) -> String {
        guard url.path.contains("PinResource"),
              let data = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "data" })?.value,
              let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
              let options = json["options"] as? [String: Any]
        else { return "" }
        return options["field_set_key"] as? String ?? ""
    }

    func finalURL(following url: URL) async throws -> URL {
        lock.withLock { _requests.append(URLRequest(url: url)) }
        guard let target = redirects[url] else { throw URLError(.badServerResponse) }
        return target
    }

    func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws {
        let status = lock.withLock { () -> Int in
            _fetched.append(url)
            return media[url.absoluteString] ?? 404
        }
        guard status == 200 else { throw PinterestHTTPStatus(code: status) }
        let data = Data(url.absoluteString.utf8)
        progress(Int64(data.count / 2), Int64(data.count))
        try data.write(to: file)
        progress(Int64(data.count), Int64(data.count))
    }
}

/// Records the resolver's waits instead of waiting.
final class FakeSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [Duration] = []
    var waits: [Duration] { lock.withLock { _waits } }

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] duration in lock.withLock { _waits.append(duration) } }
    }
}

enum PinterestFixtures {
    static func resource(_ data: String) -> FakePinterestHTTP.Answer {
        .init(status: 200, body: #"{"resource_response": {"status": "success", "data": \#(data)}}"#)
    }

    static let notFound = FakePinterestHTTP.Answer(
        status: 404, body: #"{"resource_response": {"error": {"http_status": 404, "message": "Pin not found."}, "data": null}}"#
    )

    static func imagePin(id: String = "123456789012345678", title: String = "Lake") -> String {
        #"{"id": "\#(id)", "title": "\#(title)", "images": {"orig": {"url": "https://i.pinimg.com/originals/d4/f4/7f/lake.jpg", "width": 399}}}"#
    }

    static func videoPin(id: String = "664281013778109217") -> String {
        #"{"id": "\#(id)", "title": "Origami", "images": {"orig": {"url": "https://i.pinimg.com/originals/51/22/2f/cover.jpg"}}, "videos": {"video_list": {"V_720P": {"url": "https://v1.pinimg.com/videos/mc/720p/12/83/f0/clip.mp4", "width": 1080, "height": 1920}}}}"#
    }
}

struct PinterestResolverTests {
    private let http = FakePinterestHTTP()
    private let sleeper = FakeSleeper()
    private var resolver: PinterestResolver { PinterestResolver(http: http, sleep: sleeper.sleep) }

    @Test func theUnauthenticatedFieldSetIsAskedFirstWithPinterestsHeadersAndNoCookies() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(PinterestFixtures.imagePin())]
        let pin = try await resolver.resolve("123456789012345678")
        #expect(pin.title == "Lake")
        #expect(pin.items.map(\.url.absoluteString) == ["https://i.pinimg.com/originals/d4/f4/7f/lake.jpg"])
        #expect(http.resourceKeys == ["unauth_react_main_pin"])
        let request = try #require(http.requests.first)
        let url = try #require(request.url)
        #expect(url.host() == "www.pinterest.com")
        #expect(url.path() == "/resource/PinResource/get/")
        let source = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "source_url" }?.value
        #expect(source == "/pin/123456789012345678/")
        #expect(request.value(forHTTPHeaderField: "X-Pinterest-PWS-Handler") == "www/pin/[id].js")
        #expect(request.value(forHTTPHeaderField: "X-Requested-With") == "XMLHttpRequest")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.httpShouldHandleCookies == false)
        #expect(sleeper.waits.isEmpty)
    }

    @Test func theDetailedFieldSetIsTheSecondChoice() async throws {
        http.resource["unauth_react_main_pin"] = [.init(status: 403, body: "")]
        http.resource["detailed"] = [PinterestFixtures.resource(PinterestFixtures.videoPin())]
        let pin = try await resolver.resolve("664281013778109217")
        #expect(pin.items.map(\.kind) == [.video])
        #expect(http.resourceKeys == ["unauth_react_main_pin", "detailed"])
    }

    @Test func thePagesOwnStateIsTheFallback() async throws {
        let state = #"{"initialReduxState": {"pins": {"5": \#(PinterestFixtures.imagePin(id: "5", title: "From page")), "6": \#(PinterestFixtures.videoPin(id: "6"))}}}"#
        http.page = [.init(status: 200, body: #"<html><script id="__PWS_INITIAL_PROPS__" type="application/json">\#(state)</script></html>"#)]
        let pin = try await resolver.resolve("5")
        #expect(pin.title == "From page")
        #expect(pin.items.map(\.kind) == [.image])
        #expect(http.pageRequests == 1)
        #expect(http.requests.last?.url == URL(string: "https://www.pinterest.com/pin/5/"))
    }

    @Test func anOpenGraphMP4IsTheLastFallbackButNeverAnOpenGraphImage() async throws {
        http.page = [.init(status: 200, body: """
        <html><head><meta property="og:title" content="A clip"><meta property="og:image" content="https://i.pinimg.com/736x/a.jpg">
        <meta property="og:video:secure_url" content="https://v1.pinimg.com/videos/mc/720p/x.mp4"></head></html>
        """)]
        let pin = try await resolver.resolve("7")
        #expect(pin.title == "A clip")
        #expect(pin.items.map(\.url.absoluteString) == ["https://v1.pinimg.com/videos/mc/720p/x.mp4"])

        let imageOnly = FakePinterestHTTP()
        imageOnly.page = [.init(status: 200, body: #"<meta property="og:image" content="https://i.pinimg.com/736x/a.jpg">"#)]
        await #expect(throws: PinterestError.unreadable) {
            try await PinterestResolver(http: imageOnly, sleep: sleeper.sleep).resolve("7")
        }
    }

    @Test func aFailedLookupIsTriedOnceMore1point5SecondsLater() async throws {
        http.resource["unauth_react_main_pin"] = [.init(status: 500, body: ""), PinterestFixtures.resource(PinterestFixtures.imagePin())]
        let pin = try await resolver.resolve("123456789012345678")
        #expect(pin.items.count == 1)
        #expect(sleeper.waits == [.milliseconds(1500)])
    }

    @Test func aRateLimitWaitsFiveSecondsAndTwoAttemptsAreTheMost() async throws {
        http.resource["unauth_react_main_pin"] = [.init(status: 429, body: "")]
        http.resource["detailed"] = [.init(status: 429, body: "")]
        await #expect(throws: PinterestError.rateLimited) { try await resolver.resolve("1") }
        #expect(sleeper.waits == [.seconds(5)])
        #expect(http.resourceKeys == ["unauth_react_main_pin", "detailed", "unauth_react_main_pin", "detailed"])
    }

    @Test func aMissingPinIsNotTriedAgain() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.notFound]
        http.resource["detailed"] = [PinterestFixtures.notFound]
        await #expect(throws: PinterestError.notFound) { try await resolver.resolve("1") }
        #expect(sleeper.waits.isEmpty)
        #expect(http.resourceKeys == ["unauth_react_main_pin", "detailed"])
    }

    @Test func aVideoPinWithNoUsableFileResolvesAsMissingItsVideo() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(
            #"{"id": "1", "title": "x", "images": {"orig": {"url": "https://i.pinimg.com/originals/a.jpg"}}, "videos": {"video_list": {"V_DASH": {"url": "https://v1.pinimg.com/a.mpd"}}}}"#
        )]
        let pin = try await resolver.resolve("1")
        #expect(pin.items.isEmpty)
        #expect(pin.videoMissing)
    }

    // MARK: links

    @Test func aPinLinkNamesItsPinWithoutARequest() async throws {
        let id = try await resolver.pinID(for: URL(string: "https://ru.pinterest.com/pin/123456789012345678/")!)
        #expect(id == "123456789012345678")
        #expect(http.requests.isEmpty)
    }

    @Test func aShortLinkIsFollowedToItsPin() async throws {
        let short = URL(string: "https://pin.it/Ab3dE5f")!
        http.redirects[short] = URL(string: "https://www.pinterest.co.uk/pin/876543210987654321/sent/?invite_code=x")!
        #expect(try await resolver.pinID(for: short) == "876543210987654321")
        #expect(http.requests.map(\.url) == [short])
    }

    @Test func aShortLinkLeadingElsewhereIsNoPin() async throws {
        let short = URL(string: "https://pin.it/abc")!
        http.redirects[short] = URL(string: "https://www.pinterest.com/someone/board/")!
        await #expect(throws: PinterestError.notAPin) { try await resolver.pinID(for: short) }
        http.redirects[short] = URL(string: "https://evil.com/pin/123/")!
        await #expect(throws: PinterestError.notAPin) { try await resolver.pinID(for: short) }
    }
}

/// One real lookup against Pinterest, only with OVERHEAD_LIVE_PINTEREST=1 in the environment.
struct PinterestLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OVERHEAD_LIVE_PINTEREST"] == "1"))
    func aPublicVideoPinResolvesWithoutCookies() async throws {
        let pin = try await PinterestResolver().resolve("664281013778109217")
        #expect(pin.items.first?.kind == .video)
        #expect(pin.items.first?.url.pathExtension == "mp4")
    }
}
