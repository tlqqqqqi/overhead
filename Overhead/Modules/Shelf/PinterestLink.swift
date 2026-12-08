import Foundation

/// Pinterest links the Shelf downloads itself: one pin on pinterest.<any country
/// domain> or its subdomains ("ru.pinterest.com", "www.pinterest.co.uk"), and the app's
/// "pin.it/<code>" share links, which name a pin only after their redirect is followed.
enum PinterestLink {
    static let shortHost = "pin.it"

    /// The pin's id: "/pin/<id>/..." or "/pin/<title slug>--<id>/...".
    static func pinID(of url: URL) -> String? {
        guard isWeb(url), isPinterestHost(url.host() ?? "") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2, parts[0] == "pin" else { return nil }
        let id = parts[1].components(separatedBy: "--").last ?? ""
        guard !id.isEmpty, id.count <= 32, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return id
    }

    /// "pin.it/<code>": a pin's share link, resolved by its redirect.
    static func isShortLink(_ url: URL) -> Bool {
        guard isWeb(url), (url.host() ?? "").lowercased() == shortHost else { return false }
        return !url.pathComponents.filter { $0 != "/" }.isEmpty
    }

    /// A link the Pinterest downloader takes: a pin or a short link.
    static func handles(_ url: URL) -> Bool { pinID(of: url) != nil || isShortLink(url) }

    /// The pin's own page, the form yt-dlp's extractor and the page fallback read.
    static func pinPage(_ id: String) -> URL {
        URL(string: "https://www.pinterest.com/pin/\(id)/")!
    }

    /// "pinterest.<tld>", "pinterest.co.<cc>" or "pinterest.com.<cc>", or a subdomain of one.
    /// "pinterest.evil.com" is not: a two-label suffix must start with "co" or "com".
    static func isPinterestHost(_ host: String) -> Bool {
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let at = labels.lastIndex(of: "pinterest"), labels.allSatisfy({ !$0.isEmpty }) else { return false }
        let suffix = labels[(at + 1)...]
        let isLetters = { (label: String) in label.allSatisfy { $0.isASCII && $0.isLetter } }
        switch suffix.count {
        case 1: return isLetters(suffix[suffix.startIndex]) && suffix[suffix.startIndex].count >= 2
        case 2:
            let first = suffix[suffix.startIndex], last = suffix[suffix.startIndex + 1]
            return ["co", "com"].contains(first) && isLetters(last) && last.count == 2
        default: return false
        }
    }

    private static func isWeb(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}
