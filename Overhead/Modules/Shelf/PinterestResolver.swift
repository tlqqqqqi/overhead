import Foundation

// A pin's files, read the way the "Pinterest Media Downloader" extension reads them
// (`settings.js` `extractMedia`, `content.js` `resolvePinWhy`), without cookies.

enum PinterestMediaKind: Equatable, Sendable {
    case video, image, gif
}

struct PinterestMediaItem: Equatable, Sendable {
    var url: URL
    var kind: PinterestMediaKind

    /// An HLS stream (".m3u8"): a video pin with no MP4; saved through yt-dlp.
    var isStream: Bool { url.pathExtension.lowercased() == "m3u8" }
}

struct PinterestPin: Equatable, Sendable {
    var id: String
    /// The pin's title, "" when it has none.
    var title: String
    var items: [PinterestMediaItem]
    /// A video (or a video page of an idea pin) had no usable file; with no items at all, the
    /// pin is a video the rules could not read, never to be saved as its cover.
    var videoMissing: Bool
}

enum PinterestError: Error, Equatable {
    /// Pinterest says the pin does not exist (or is private): no retry.
    case notFound
    /// Pinterest answered 429 to the last attempt.
    case rateLimited
    /// Neither the API nor the pin page gave the pin's media.
    case unreadable
    /// The link (a pin.it link's redirect) leads to no pin.
    case notAPin
}

/// The pin JSON's media rules. Pinterest's JSON is untrusted: only https URLs on pinimg.com
/// hosts, without user or port, are ever taken.
enum PinterestMedia {
    /// The pin's files in order and how many videos had no usable file.
    static func extract(_ pin: [String: Any]) -> (items: [PinterestMediaItem], videoMissing: Int) {
        var items: [PinterestMediaItem] = []
        var videoMissing = 0
        let pinImages = pin["images"] as? [String: Any]
        // Idea-pin pages can list their original as ".jpg" when the file is really a PNG (that
        // URL is a 403). The pin's own "orig" has the right extension: use it for that picture.
        let pinOrig = (url(in: pinImages?["orig"]) ?? url(in: pinImages?["originals"]))
        let pinOrigID = pinOrig.flatMap { $0.path.contains("/originals/") ? pinimgID($0) : nil }
        let fixOrig = { (found: URL?) -> URL? in
            guard let found, let pinOrig, let pinOrigID, pinimgID(found) == pinOrigID else { return found }
            return pinOrig
        }
        let add = { (found: URL?, kind: PinterestMediaKind) in
            guard let found else {
                if kind == .video { videoMissing += 1 }
                return
            }
            if !items.contains(where: { $0.url == found }) { items.append(PinterestMediaItem(url: found, kind: kind)) }
        }
        let addImage = { (images: [String: Any]?) in
            let found = fixOrig(bestImage(images))
            add(found, found.map(imageKind) ?? .image)
        }

        // Idea (story) pins: pages of image or video blocks.
        let story = pin["story_pin_data"] as? [String: Any]
        for page in story?["pages"] as? [[String: Any]] ?? [] {
            for block in page["blocks"] as? [[String: Any]] ?? [] {
                if let list = (block["video"] as? [String: Any])?["video_list"] as? [String: Any] {
                    add(bestVideo(list), .video)
                } else if let images = (block["image"] as? [String: Any])?["images"] as? [String: Any] {
                    addImage(images)
                }
            }
        }
        // Carousels: several images or videos in one pin.
        let carousel = pin["carousel_data"] as? [String: Any]
        for slot in carousel?["carousel_slots"] as? [[String: Any]] ?? [] {
            if let list = (slot["videos"] as? [String: Any])?["video_list"] as? [String: Any] {
                add(bestVideo(list), .video)
            } else {
                addImage(slot["images"] as? [String: Any])
            }
        }
        // A plain video pin.
        if items.isEmpty, let list = (pin["videos"] as? [String: Any])?["video_list"] as? [String: Any] {
            add(bestVideo(list), .video)
        }
        // A plain image or GIF; never the cover of a video that had no file (the extension
        // saved the cover and flagged it; Overhead reports it instead).
        if items.isEmpty, videoMissing == 0 { addImage(pinImages) }
        return (items, videoMissing)
    }

    /// The pin record as the downloader uses it; nil when it has nothing to save.
    static func pin(from record: [String: Any], id: String) -> PinterestPin? {
        let (items, missing) = extract(record)
        guard !items.isEmpty || missing > 0 else { return nil }
        let title = ["title", "grid_title"].lazy
            .compactMap { (record[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        return PinterestPin(id: id, title: title, items: items, videoMissing: missing > 0)
    }

    /// The best MP4 of a video_list: H.264 before HEVC (plays everywhere), then the most pixels.
    static func bestMP4(_ list: [String: Any]) -> URL? {
        let variants = list.sorted { $0.key < $1.key }.compactMap { _, value -> (url: URL, pixels: Double)? in
            guard let variant = value as? [String: Any], let found = url(in: variant),
                  found.pathExtension.lowercased() == "mp4"
            else { return nil }
            return (found, number(variant["width"]) * number(variant["height"]))
        }
        let isHEVC = { (url: URL) in url.absoluteString.range(of: "hevc|h265", options: [.regularExpression, .caseInsensitive]) != nil }
        return variants.enumerated().min { a, b in
            let (ha, hb) = (isHEVC(a.element.url), isHEVC(b.element.url))
            if ha != hb { return !ha }
            if a.element.pixels != b.element.pixels { return a.element.pixels > b.element.pixels }
            return a.offset < b.offset
        }?.element.url
    }

    /// The best MP4, else an HLS stream on pinimg.com (some video pins have no MP4 at all).
    static func bestVideo(_ list: [String: Any]) -> URL? {
        if let mp4 = bestMP4(list) { return mp4 }
        return list.sorted { $0.key < $1.key }.lazy
            .compactMap { url(in: $0.value) }
            .first { $0.pathExtension.lowercased() == "m3u8" }
    }

    /// "orig" / "originals" first, else the widest.
    static func bestImage(_ images: [String: Any]?) -> URL? {
        guard let images else { return nil }
        if let direct = url(in: images["orig"]) ?? url(in: images["originals"]) { return direct }
        let all = images.sorted { $0.key < $1.key }.compactMap { _, value -> (url: URL, width: Double)? in
            guard let found = url(in: value) else { return nil }
            return (found, number((value as? [String: Any])?["width"]))
        }
        return all.enumerated().min { a, b in
            a.element.width != b.element.width ? a.element.width > b.element.width : a.offset < b.offset
        }?.element.url
    }

    /// The URLs to try for one file: an /originals/ picture refused under its extension is
    /// usually there under another one, then as the 736x copy. GIFs and videos: no fallback
    /// (a still frame is not the GIF).
    static func candidates(for url: URL) -> [URL] {
        let text = url.absoluteString
        let pattern = #"^(https://i\.pinimg\.com/)originals(/[^?#]+\.)(jpe?g|png|webp)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let host = Range(match.range(at: 1), in: text), let path = Range(match.range(at: 2), in: text),
              let extRange = Range(match.range(at: 3), in: text)
        else { return [url] }
        let ext = text[extRange].lowercased()
        let others = ["png", "jpg", "webp"].filter { $0 != ext && !(ext == "jpeg" && $0 == "jpg") }
        let alternatives = others.compactMap { URL(string: "\(text[host])originals\(text[path])\($0)") }
        return [url] + alternatives + [URL(string: "\(text[host])736x\(text[path])jpg")].compactMap { $0 }
    }

    /// An https URL on a pinimg.com host, with no user, password or port; nil for anything else.
    static func mediaURL(_ text: String) -> URL? {
        guard !text.contains("\\"), let components = URLComponents(string: text),
              components.scheme?.lowercased() == "https", components.user == nil, components.password == nil,
              components.port == nil, let host = components.host?.lowercased(),
              host.hasSuffix(".pinimg.com"),
              host.dropLast(".pinimg.com".count).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }),
              host.count > ".pinimg.com".count,
              let url = components.url
        else { return nil }
        return url
    }

    private static func url(in value: Any?) -> URL? {
        ((value as? [String: Any])?["url"] as? String).flatMap(mediaURL)
    }

    private static func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? 0 }

    private static func imageKind(_ url: URL) -> PinterestMediaKind {
        url.pathExtension.lowercased() == "gif" ? .gif : .image
    }

    /// The file id of a pinimg picture: ".../2b/43/4f/<32 hex>.jpg" -> "<32 hex>".
    private static func pinimgID(_ url: URL) -> String? {
        guard (url.host() ?? "").lowercased() == "i.pinimg.com" else { return nil }
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        let ext = url.pathExtension
        guard name.count == 32, name.allSatisfy(\.isHexDigit), (2...5).contains(ext.count) else { return nil }
        return name
    }
}

// MARK: - The web

/// What the resolver and the downloader ask of the web; a scripted fake in tests.
protocol PinterestHTTP: Sendable {
    func get(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// Follows `url`'s redirects until one names a pin (not loading that page); the last URL.
    func finalURL(following url: URL) async throws -> URL
    /// Saves the body of a 2xx answer to `file`; any other status throws `PinterestHTTPStatus`.
    func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws
}

struct PinterestHTTPStatus: Error, Equatable {
    var code: Int
}

/// Looks a pin up: Pinterest's PinResource endpoint (`unauth_react_main_pin`, then
/// `detailed`), then the pin page's own state or its og:video MP4. Two attempts 1.5 s apart
/// (5 s after a 429), none after a 404.
struct PinterestResolver: Sendable {
    static let fieldSets = ["unauth_react_main_pin", "detailed"]
    static let retryWait: Duration = .milliseconds(1500)
    static let rateLimitWait: Duration = .seconds(5)

    let http: any PinterestHTTP
    let sleep: @Sendable (Duration) async throws -> Void

    init(
        http: any PinterestHTTP = URLSessionPinterestHTTP.shared,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.http = http
        self.sleep = sleep
    }

    /// The pin a link names; a pin.it link's redirect is followed first.
    func pinID(for link: URL) async throws -> String {
        if let id = PinterestLink.pinID(of: link) { return id }
        guard PinterestLink.isShortLink(link) else { throw PinterestError.notAPin }
        let target: URL
        do {
            target = try await http.finalURL(following: link)
        } catch {
            try Task.checkCancellation()
            throw PinterestError.notAPin
        }
        guard let id = PinterestLink.pinID(of: target) else { throw PinterestError.notAPin }
        return id
    }

    func resolve(_ id: String) async throws -> PinterestPin {
        var status = 0
        for attempt in 1...2 {
            var notFound = false
            for key in Self.fieldSets {
                try Task.checkCancellation()
                let (pin, code) = await fromResource(id, fieldSet: key)
                if let pin { return pin }
                if code == 404 { notFound = true }
                if code != 0 { status = code }
            }
            try Task.checkCancellation()
            if let pin = await fromPage(id) { return pin }
            if notFound { throw PinterestError.notFound }
            if attempt == 1 { try await sleep(status == 429 ? Self.rateLimitWait : Self.retryWait) }
        }
        throw status == 429 ? PinterestError.rateLimited : PinterestError.unreadable
    }

    /// PinResource's answer: the pin, or nil and the status (0 when the request failed).
    private func fromResource(_ id: String, fieldSet: String) async -> (PinterestPin?, Int) {
        let source = "/pin/\(id)/"
        let options = ["options": ["id": id, "field_set_key": fieldSet]]
        guard let json = try? JSONSerialization.data(withJSONObject: options, options: [.sortedKeys]) else { return (nil, 0) }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.pinterest.com"
        components.path = "/resource/PinResource/get/"
        components.queryItems = [
            URLQueryItem(name: "source_url", value: source),
            URLQueryItem(name: "data", value: String(decoding: json, as: UTF8.self)),
        ]
        guard let url = components.url else { return (nil, 0) }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.setValue("application/json, text/javascript, */*, q=0.01", forHTTPHeaderField: "Accept")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("active", forHTTPHeaderField: "X-Pinterest-AppState")
        request.setValue("www/pin/[id].js", forHTTPHeaderField: "X-Pinterest-PWS-Handler")
        request.setValue(source, forHTTPHeaderField: "X-Pinterest-Source-Url")
        guard let (data, response) = try? await http.get(request) else { return (nil, 0) }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let answer = body?["resource_response"] as? [String: Any]
        let errorStatus = ((answer?["error"] as? [String: Any])?["http_status"] as? NSNumber)?.intValue
        let status = errorStatus == 404 ? 404 : response.statusCode
        guard (200..<300).contains(response.statusCode), let record = answer?["data"] as? [String: Any] else {
            return (nil, status == 200 ? 0 : status)
        }
        return (PinterestMedia.pin(from: record, id: id), status)
    }

    /// The pin page: its own record in `__PWS_INITIAL_PROPS__`, else an og:video MP4. Never
    /// og:image alone: it cannot tell a photo from a video's cover.
    private func fromPage(_ id: String) async -> PinterestPin? {
        var request = URLRequest(url: PinterestLink.pinPage(id))
        request.httpShouldHandleCookies = false
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await http.get(request), (200..<300).contains(response.statusCode) else { return nil }
        let html = String(decoding: data, as: UTF8.self)
        if let state = PinterestPage.initialProps(html),
           let pins = ((state["initialReduxState"] as? [String: Any])?["pins"] as? [String: Any]),
           let record = pins[id] as? [String: Any],
           let pin = PinterestMedia.pin(from: record, id: id) {
            return pin
        }
        let meta = PinterestPage.meta(html)
        let video = ["og:video:secure_url", "og:video:url", "og:video"].lazy
            .compactMap { meta[$0].flatMap(PinterestMedia.mediaURL) }
            .first { $0.pathExtension.lowercased() == "mp4" }
        guard let video else { return nil }
        let title = meta["og:title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return PinterestPin(id: id, title: title, items: [PinterestMediaItem(url: video, kind: .video)], videoMissing: false)
    }
}

/// Reads a pin page's HTML (untrusted text).
enum PinterestPage {
    /// The JSON of `<script id="__PWS_INITIAL_PROPS__">`.
    static func initialProps(_ html: String) -> [String: Any]? {
        let pattern = #"<script[^>]*\bid="__PWS_INITIAL_PROPS__"[^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html)
        else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(html[range].utf8))) as? [String: Any]
    }

    /// `<meta property|name="..." content="...">`, by property or name; the first one wins.
    static func meta(_ html: String) -> [String: String] {
        guard let tag = try? NSRegularExpression(pattern: #"<meta\b[^>]*>"#, options: .caseInsensitive),
              let attribute = try? NSRegularExpression(pattern: #"([A-Za-z:_-]+)\s*=\s*"([^"]*)""#)
        else { return [:] }
        var found: [String: String] = [:]
        for match in tag.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let text = String(html[range])
            var attributes: [String: String] = [:]
            for pair in attribute.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let name = Range(pair.range(at: 1), in: text), let value = Range(pair.range(at: 2), in: text) else { continue }
                attributes[text[name].lowercased()] = decode(String(text[value]))
            }
            guard let key = attributes["property"] ?? attributes["name"], let content = attributes["content"] else { continue }
            if found[key] == nil { found[key] = content }
        }
        return found
    }

    private static func decode(_ text: String) -> String {
        text.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
