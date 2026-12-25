import Foundation

/// A release's version: two or three numbers ("1.2", "1.2.3"), compared as numbers.
struct AppVersion: Comparable, Sendable {
    let text: String
    private let numbers: [Int]

    init?(_ text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard (2...3).contains(parts.count), numbers.count == parts.count else { return nil }
        self.text = text
        self.numbers = numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool { a.numbers == b.numbers }
    static func < (a: AppVersion, b: AppVersion) -> Bool { a.numbers.lexicographicallyPrecedes(b.numbers) }
}

/// The newest release as its `latest.json` describes it (scripts/make-release.sh writes it).
struct UpdateRelease: Equatable, Sendable {
    var version: AppVersion
    var minimumSystemVersion: AppVersion
    /// Of the DMG, lowercase hex.
    var sha256: String
    /// Of the DMG, in bytes.
    var size: Int64
    /// What's new, plain text, one change per line.
    var notes: String

    private static let repository = "https://github.com/tlqqqqqi/overhead/releases"
    static let latest = URL(string: "\(repository)/latest/download/latest.json")!
    static let page = URL(string: "\(repository)/latest")!

    /// The version's own file, so a release published meanwhile cannot mix the two.
    var download: URL { URL(string: "\(Self.repository)/download/v\(version.text)/Overhead.dmg")! }

    private struct File: Decodable {
        var version, minimumSystemVersion, sha256, notes: String
        var size: Int64
    }

    static func decode(_ data: Data) throws -> UpdateRelease {
        let file = try JSONDecoder().decode(File.self, from: data)
        guard let version = AppVersion(file.version), let system = AppVersion(file.minimumSystemVersion),
              file.sha256.count == 64, file.sha256.allSatisfy({ $0.isASCII && $0.isHexDigit }), file.size > 0
        else { throw UpdateError.check }
        return UpdateRelease(version: version, minimumSystemVersion: system, sha256: file.sha256.lowercased(),
                             size: file.size, notes: file.notes)
    }
}

/// Why an update did not happen, in words for Settings.
enum UpdateError: Error, Equatable {
    case check, download, checksum, open, signature, wrongVersion, place, didNotQuit
    case didNotStart(String)

    var message: String {
        switch self {
        case .check: "Could not check for updates. Try again later."
        case .download: "The download did not finish. Check the connection and try again."
        case .checksum: "The download was damaged, so it was not installed."
        case .open: "The downloaded disk image does not open."
        case .signature: "The download is not signed like this copy of Overhead, so it was not installed."
        case .wrongVersion: "The download holds another version, so it was not installed."
        case .place: "Overhead could not be replaced where it is."
        case .didNotQuit: "Overhead could not quit to update. Close its open dialogs and try again."
        case .didNotStart(let version): "Overhead \(version) could not take over, so the previous version is back."
        }
    }
}
