import CryptoKit
import Foundation
import Synchronization

/// One tool build Overhead can fetch, as the shared manifest lists it
/// (`overhead-tools.json`; scripts/install.sh reads the same file).
struct ToolBuild: Decodable, Equatable, Sendable {
    var name: String
    var version: String
    var url: URL
    /// Of the downloaded file (the zip, for a zipped build), lowercase hex.
    var sha256: String
    /// Of the downloaded file, in bytes.
    var size: Int64
    /// The file inside the zip; nil when the download is the tool itself.
    var zipMember: String?
    /// The Developer ID team that must have signed the tool; nil when the build is unsigned.
    var teamID: String?
}

/// The builds of yt-dlp, deno, ffmpeg and ffprobe the app and the installer fetch.
struct ToolManifest: Decodable, Equatable, Sendable {
    var tools: [ToolBuild]

    static let resource = "overhead-tools"

    static func decode(_ data: Data) throws -> ToolManifest {
        try JSONDecoder().decode(ToolManifest.self, from: data)
    }

    /// The copy in the app bundle's Resources; nil when it is missing or unreadable.
    static func bundled(_ bundle: Bundle = .main) -> ToolManifest? {
        guard let url = bundle.url(forResource: resource, withExtension: "json"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? decode(data)
    }

    /// The named tools' builds, in the manifest's order.
    func builds(named names: [String]) -> [ToolBuild] {
        tools.filter { names.contains($0.name) }
    }
}

/// What needs the tools: a download or transcript (yt-dlp with deno for YouTube, and ffmpeg
/// with ffprobe for merging and converting), or a video or audio conversion (ffmpeg and ffprobe).
enum ToolNeed: Equatable, Sendable {
    case download
    case convert

    /// The tools missing for this need from every folder `ToolLocator` searches, in the
    /// manifest's order. ffmpeg and ffprobe go together: the converter wants both from one
    /// folder.
    static func missing(
        for need: ToolNeed,
        in folders: [String] = ToolLocator.searchPaths,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> [String] {
        var names: [String] = []
        if need == .download, !folders.contains(where: { isExecutable("\($0)/yt-dlp") }) {
            names.append("yt-dlp")
            // YouTube needs a JavaScript runtime beside yt-dlp; Homebrew's yt-dlp brings its own.
            if !folders.contains(where: { isExecutable("\($0)/deno") }) { names.append("deno") }
        }
        if FFmpegLocator.locate(in: folders, isExecutable: isExecutable) == nil { names += ["ffmpeg", "ffprobe"] }
        return names
    }
}

/// Why the tools were not installed; nothing was placed in any case.
enum ToolInstallError: Error, Equatable {
    case download(String)
    case checksum(String)
    case unpack(String)
    case signature(String)
    case place

    var message: String {
        switch self {
        case let .download(name): "Couldn't download \(name); nothing was installed"
        case let .checksum(name): "\(name) did not match its checksum; nothing was installed"
        case let .unpack(name): "Couldn't unpack \(name); nothing was installed"
        case let .signature(name): "\(name) is not signed by its maker; nothing was installed"
        case .place: "Couldn't save the tools in Application Support"
        }
    }
}

/// Fetches tool builds into Overhead's bin folder. Every build is downloaded, checked against
/// its SHA-256 before anything is unpacked, unpacked, checked for its maker's signature and
/// made executable in a staging folder beside the bin folder; only when all of them passed is
/// each moved into place with one rename (atomic per file, replacing an older copy).
struct ToolInstaller: Sendable {
    /// Downloads `url` to a new local file; `received` gets the bytes so far.
    typealias Fetch = @Sendable (URL, _ received: @escaping @Sendable (Int64) -> Void) async throws -> URL

    var bin: URL
    var fetch: Fetch = ToolInstaller.urlSessionFetch
    /// Extracts the zip into the folder (`ditto -x -k`); false on failure.
    var unzip: @Sendable (URL, URL) -> Bool = ToolInstaller.ditto
    /// Whether the file is signed by the team (`codesign --verify --strict -R`).
    var verifySignature: @Sendable (URL, String) -> Bool = ToolInstaller.codesign

    /// `progress` gets the fraction of all the builds' bytes, ending at 1.
    func install(_ builds: [ToolBuild], progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let files = FileManager.default
        let parent = bin.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        do {
            try files.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            throw ToolInstallError.place
        }
        defer { try? files.removeItem(at: staging) }
        let total = Double(max(builds.reduce(0) { $0 + $1.size }, 1))
        var done: Int64 = 0
        var ready: [(name: String, file: URL)] = []
        for build in builds {
            let before = done
            let fetched: URL
            do {
                fetched = try await fetch(build.url) { received in
                    progress(min(Double(before + received) / total, 1))
                }
            } catch {
                throw ToolInstallError.download(build.name)
            }
            defer { try? files.removeItem(at: fetched) }
            guard (try? Self.sha256(of: fetched)) == build.sha256.lowercased() else {
                throw ToolInstallError.checksum(build.name)
            }
            let staged = staging.appendingPathComponent(build.name)
            if let member = build.zipMember {
                try unpack(member, of: build.name, from: fetched, into: staging, as: staged)
            } else {
                do { try files.moveItem(at: fetched, to: staged) } catch { throw ToolInstallError.place }
            }
            guard chmod(staged.path, 0o755) == 0 else { throw ToolInstallError.place }
            if let team = build.teamID, !verifySignature(staged, team) {
                throw ToolInstallError.signature(build.name)
            }
            done += build.size
            ready.append((build.name, staged))
        }
        do {
            try files.createDirectory(at: bin, withIntermediateDirectories: true)
        } catch {
            throw ToolInstallError.place
        }
        for (name, file) in ready {
            guard rename(file.path, bin.appendingPathComponent(name).path) == 0 else { throw ToolInstallError.place }
        }
        progress(1)
    }

    /// The zip's `member`: one plain file at the top of the archive (no folders, no links).
    private func unpack(_ member: String, of name: String, from zip: URL, into staging: URL, as staged: URL) throws {
        let folder = staging.appendingPathComponent("unzip-\(name)", isDirectory: true)
        guard !member.isEmpty, !member.contains("/"), member != ".", member != "..", unzip(zip, folder) else {
            throw ToolInstallError.unpack(name)
        }
        let file = folder.appendingPathComponent(member)
        let type = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType
        guard type == .typeRegular else { throw ToolInstallError.unpack(name) }
        do { try FileManager.default.moveItem(at: file, to: staged) } catch { throw ToolInstallError.unpack(name) }
    }

    /// The file's SHA-256 in lowercase hex, read a megabyte at a time.
    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The system's tools

    static func ditto(_ zip: URL, _ folder: URL) -> Bool {
        run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])
    }

    /// The build must be signed by `team` with an Apple-issued Developer ID certificate.
    static func codesign(_ file: URL, _ team: String) -> Bool {
        guard !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        let requirement = "=anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        return run("/usr/bin/codesign", ["--verify", "--strict", "-R", requirement, file.path])
    }

    private static func run(_ executable: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationReason == .exit && process.terminationStatus == 0
    }

    /// A download task whose delegate reports the bytes written; the file is moved out of
    /// URLSession's temporary location before the delegate call returns.
    static func urlSessionFetch(_ url: URL, received: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let delegate = FetchDelegate(received: received, continuation: continuation)
            let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
            session.downloadTask(with: url).resume()
            session.finishTasksAndInvalidate()
        }
    }
}

/// Resumes its continuation exactly once: with the moved file, or the first error.
private final class FetchDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    private let received: @Sendable (Int64) -> Void
    private let continuation: Mutex<CheckedContinuation<URL, any Error>?>

    init(received: @escaping @Sendable (Int64) -> Void, continuation: CheckedContinuation<URL, any Error>) {
        self.received = received
        self.continuation = Mutex(continuation)
    }

    private func finish(_ result: Result<URL, any Error>) {
        continuation.withLock { pending in
            pending?.resume(with: result)
            pending = nil
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        received(totalBytesWritten)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200 else {
            finish(.failure(URLError(.badServerResponse)))
            return
        }
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-tool-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: location, to: kept)
            finish(.success(kept))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        finish(.failure(error ?? URLError(.unknown)))
    }
}
