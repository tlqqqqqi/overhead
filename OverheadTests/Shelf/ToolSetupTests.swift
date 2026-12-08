import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import Overhead

/// Builds on disk for the installer: plain files and zips made with ditto, their SHA-256, and a
/// fetch that serves them by URL without the network.
private final class FakeBuilds: @unchecked Sendable {
    let temp: TempDir
    let served: Mutex<[URL: URL]> = Mutex([:])
    let fetched: Mutex<[URL]> = Mutex([])

    init() throws { temp = try TempDir() }

    var bin: URL { temp.url.appendingPathComponent("Support/Overhead/bin", isDirectory: true) }

    /// A tool served as itself.
    func plain(_ name: String, _ text: String, teamID: String? = nil) throws -> ToolBuild {
        let file = try write(name, text, in: "source-\(name)")
        return try serve(file, name: name, zipMember: nil, teamID: teamID)
    }

    /// A tool served as a zip holding `member` (with `text`) at its top.
    func zipped(_ name: String, member: String, _ text: String, teamID: String? = nil) throws -> ToolBuild {
        let folder = temp.url.appendingPathComponent("zip-source-\(name)", isDirectory: true)
        try write(member, text, in: "zip-source-\(name)")
        let zip = temp.url.appendingPathComponent("\(name).zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", folder.path, zip.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return try serve(zip, name: name, zipMember: name, teamID: teamID)
    }

    @discardableResult
    private func write(_ name: String, _ text: String, in folder: String) throws -> URL {
        let dir = temp.url.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        return file
    }

    private func serve(_ file: URL, name: String, zipMember: String?, teamID: String?) throws -> ToolBuild {
        let data = try Data(contentsOf: file)
        let url = URL(string: "https://tools.example/\(name)/\(file.lastPathComponent)")!
        served.withLock { $0[url] = file }
        return ToolBuild(
            name: name, version: "1.0", url: url,
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            size: Int64(data.count), zipMember: zipMember, teamID: teamID
        )
    }

    /// Copies the served file to a fresh temp file, as URLSession hands over a download.
    var fetch: ToolInstaller.Fetch {
        { [self] url, received in
            fetched.withLock { $0.append(url) }
            guard let source = served.withLock({ $0[url] }) else { throw URLError(.fileDoesNotExist) }
            let copy = temp.url.appendingPathComponent("fetched-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: source, to: copy)
            let size = (try FileManager.default.attributesOfItem(atPath: copy.path)[.size] as? Int64) ?? 0
            received(size / 2)
            received(size)
            return copy
        }
    }

    func installer(signed: @escaping @Sendable (URL, String) -> Bool = { _, _ in true }) -> ToolInstaller {
        ToolInstaller(bin: bin, fetch: fetch, verifySignature: signed)
    }

    var placed: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: bin.path)) ?? []).sorted()
    }

    /// What is left beside the bin folder: no staging folders after any install.
    var leftovers: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: bin.deletingLastPathComponent().path)) ?? [])
            .filter { $0 != "bin" }
    }

    func text(_ name: String) -> String? {
        (try? Data(contentsOf: bin.appendingPathComponent(name))).map { String(decoding: $0, as: UTF8.self) }
    }

    func permissions(_ name: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: bin.appendingPathComponent(name).path))?[.posixPermissions] as? Int
    }
}

private final class Fractions: Sendable {
    let values = Mutex<[Double]>([])
    func add(_ value: Double) { values.withLock { $0.append(value) } }
    var all: [Double] { values.withLock { $0 } }
}

struct ToolManifestTests {
    /// The app reads the same file the installer does, from its bundle's Resources.
    @Test func theManifestShipsInTheAppAndListsTheThreeTools() throws {
        let manifest = try #require(ToolManifest.bundled())
        #expect(manifest.tools.map(\.name) == ["yt-dlp", "deno", "ffmpeg", "ffprobe"])
        for build in manifest.tools {
            #expect(build.url.scheme == "https")
            #expect(build.sha256.count == 64 && build.sha256.allSatisfy(\.isHexDigit))
            #expect(build.size > 0)
        }
        #expect(manifest.tools.first { $0.name == "ffmpeg" }?.zipMember == "ffmpeg")
        #expect(manifest.tools.first { $0.name == "yt-dlp" }?.zipMember == nil)
        #expect(manifest.tools.first { $0.name == "deno" }?.zipMember == "deno")
    }

    @Test func optionalFieldsMayBeAbsent() throws {
        let json = #"{"tools":[{"name":"yt-dlp","version":"1","url":"https://a.example/y","sha256":"ab","size":5}]}"#
        let manifest = try ToolManifest.decode(Data(json.utf8))
        #expect(manifest.tools[0].zipMember == nil)
        #expect(manifest.tools[0].teamID == nil)
    }
}

struct ToolNeedTests {
    private let app = "/app/bin", brew = "/opt/homebrew/bin"

    private func missing(_ need: ToolNeed, _ present: Set<String>) -> [String] {
        ToolNeed.missing(for: need, in: [app, brew]) { present.contains($0) }
    }

    @Test func aDownloadNeedsAllThreeWhenNothingIsInstalled() {
        #expect(missing(.download, []) == ["yt-dlp", "deno", "ffmpeg", "ffprobe"])
        #expect(missing(.convert, []) == ["ffmpeg", "ffprobe"])
    }

    /// YouTube needs a JavaScript runtime beside yt-dlp: deno comes along with Overhead's own
    /// yt-dlp, unless a deno is already there. Homebrew's yt-dlp brings its own deno.
    @Test func denoComesAlongOnlyWithYtDlp() {
        #expect(missing(.download, ["\(brew)/deno"]) == ["yt-dlp", "ffmpeg", "ffprobe"])
        #expect(missing(.download, ["\(brew)/yt-dlp"]) == ["ffmpeg", "ffprobe"])
        #expect(!missing(.convert, []).contains("deno"))
    }

    @Test func homebrewsToolsCount() {
        let brewed: Set = ["\(brew)/yt-dlp", "\(brew)/ffmpeg", "\(brew)/ffprobe"]
        #expect(missing(.download, brewed).isEmpty)
        #expect(missing(.convert, brewed).isEmpty)
    }

    @Test func onlyWhatIsMissingIsNamed() {
        #expect(missing(.download, ["\(app)/yt-dlp"]) == ["ffmpeg", "ffprobe"])
        #expect(missing(.download, ["\(brew)/ffmpeg", "\(brew)/ffprobe"]) == ["yt-dlp", "deno"])
        // A conversion never asks for yt-dlp.
        #expect(missing(.convert, ["\(brew)/ffmpeg", "\(brew)/ffprobe"]).isEmpty)
    }

    /// The converter wants ffmpeg and ffprobe from one folder: half a pair fetches both.
    @Test func halfAnFFmpegPairFetchesBoth() {
        #expect(missing(.convert, ["\(app)/ffmpeg", "\(brew)/ffprobe"]) == ["ffmpeg", "ffprobe"])
    }
}

struct ToolInstallerTests {
    @Test func aPlainAndAZippedBuildArePlacedExecutable() async throws {
        let builds = try FakeBuilds()
        let ytDlp = try builds.plain("yt-dlp", "#!/bin/sh\necho yt-dlp\n")
        let ffmpeg = try builds.zipped("ffmpeg", member: "ffmpeg", "ffmpeg binary", teamID: "TEAM123")
        let checked = Mutex<[String]>([])
        let installer = builds.installer { file, team in
            checked.withLock { $0.append("\(file.lastPathComponent) \(team)") }
            return true
        }
        let fractions = Fractions()
        try await installer.install([ytDlp, ffmpeg]) { fractions.add($0) }
        #expect(builds.placed == ["ffmpeg", "yt-dlp"])
        #expect(builds.text("yt-dlp") == "#!/bin/sh\necho yt-dlp\n")
        #expect(builds.text("ffmpeg") == "ffmpeg binary")
        #expect(builds.permissions("yt-dlp") == 0o755)
        #expect(builds.permissions("ffmpeg") == 0o755)
        // Only a build with a team is checked, and with its own team.
        #expect(checked.withLock { $0 } == ["ffmpeg TEAM123"])
        #expect(builds.leftovers.isEmpty)
        let seen = fractions.all
        #expect(seen.last == 1)
        #expect(seen == seen.sorted())
        #expect(seen.contains { $0 > 0 && $0 < 1 })
    }

    @Test func aNewerBuildReplacesTheOldCopy() async throws {
        let builds = try FakeBuilds()
        try FileManager.default.createDirectory(at: builds.bin, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: builds.bin.appendingPathComponent("yt-dlp"))
        try await builds.installer().install([builds.plain("yt-dlp", "new")])
        #expect(builds.text("yt-dlp") == "new")
    }

    @Test func aChecksumMismatchPlacesNothingAndUnpacksNothing() async throws {
        let builds = try FakeBuilds()
        let good = try builds.plain("yt-dlp", "fine")
        var bad = try builds.zipped("ffmpeg", member: "ffmpeg", "tampered")
        bad.sha256 = String(repeating: "0", count: 64)
        let checked = Mutex(0)
        let installer = builds.installer { _, _ in checked.withLock { $0 += 1 }; return true }
        await #expect(throws: ToolInstallError.checksum("ffmpeg")) {
            try await installer.install([good, bad])
        }
        #expect(builds.placed.isEmpty)
        #expect(checked.withLock { $0 } == 0)
        #expect(builds.leftovers.isEmpty)
    }

    @Test func anUppercaseChecksumStillMatches() async throws {
        let builds = try FakeBuilds()
        var build = try builds.plain("yt-dlp", "fine")
        build.sha256 = build.sha256.uppercased()
        try await builds.installer().install([build])
        #expect(builds.placed == ["yt-dlp"])
    }

    @Test func aWrongSignaturePlacesNothing() async throws {
        let builds = try FakeBuilds()
        let first = try builds.plain("yt-dlp", "fine")
        let unsigned = try builds.zipped("ffprobe", member: "ffprobe", "probe", teamID: "TEAM123")
        await #expect(throws: ToolInstallError.signature("ffprobe")) {
            try await builds.installer { _, _ in false }.install([first, unsigned])
        }
        #expect(builds.placed.isEmpty)
        #expect(builds.leftovers.isEmpty)
    }

    @Test func aZipWithoutItsMemberPlacesNothing() async throws {
        let builds = try FakeBuilds()
        var build = try builds.zipped("ffmpeg", member: "ffmpeg", "x")
        build.zipMember = "ffmpeg-other"
        await #expect(throws: ToolInstallError.unpack("ffmpeg")) { try await builds.installer().install([build]) }
        build.zipMember = "../ffmpeg"
        await #expect(throws: ToolInstallError.unpack("ffmpeg")) { try await builds.installer().install([build]) }
        #expect(builds.placed.isEmpty)
    }

    @Test func aFailedDownloadPlacesNothing() async throws {
        let builds = try FakeBuilds()
        let good = try builds.plain("yt-dlp", "fine")
        let missing = ToolBuild(
            name: "ffmpeg", version: "1", url: URL(string: "https://tools.example/none")!,
            sha256: String(repeating: "0", count: 64), size: 10
        )
        await #expect(throws: ToolInstallError.download("ffmpeg")) {
            try await builds.installer().install([good, missing])
        }
        #expect(builds.placed.isEmpty)
    }

    @Test func theChecksumIsTheFilesSHA256() throws {
        let temp = try TempDir()
        let file = try temp.file("abc", bytes: 0)
        try Data("abc".utf8).write(to: file)
        #expect(try ToolInstaller.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    /// The real signature check refuses an unsigned file and a malformed team.
    @Test func theRealSignatureCheckRefusesAnUnsignedFile() throws {
        let temp = try TempDir()
        let file = try temp.file("tool")
        #expect(!ToolInstaller.codesign(file, "TEAM123"))
        #expect(!ToolInstaller.codesign(URL(fileURLWithPath: "/bin/ls"), "A\" or anchor apple"))
    }
}

@MainActor
struct ToolSetupTests {
    private static func build(_ name: String, _ size: Int64) -> ToolBuild {
        ToolBuild(name: name, version: "1", url: URL(string: "https://tools.example/\(name)")!,
                  sha256: String(repeating: "0", count: 64), size: size)
    }

    private let manifest = ToolManifest(tools: [
        build("yt-dlp", 37_491_008), build("deno", 38_770_795), build("ffmpeg", 28_623_086), build("ffprobe", 28_541_295),
    ])

    private func setup(
        missing: [String] = ["yt-dlp", "deno", "ffmpeg", "ffprobe"],
        install: @escaping ToolSetup.Install = { _, _ in }
    ) -> ToolSetup {
        ToolSetup(manifest: manifest, missing: { need in need == .convert ? missing.filter { $0 != "yt-dlp" && $0 != "deno" } : missing },
                  install: install)
    }

    @Test func theOfferNamesBothToolsAndTheirSize() {
        let tools = setup()
        #expect(tools.offer(.download))
        #expect(tools.phase == .offered)
        // deno is part of yt-dlp to the reader, as ffprobe is part of ffmpeg; its size counts.
        #expect(tools.offerText == "Downloads need two free tools, yt-dlp and ffmpeg (about 133 MB). Download them?")
        #expect(tools.builds.map(\.name) == ["yt-dlp", "deno", "ffmpeg", "ffprobe"])
    }

    @Test func aConversionOffersOnlyFFmpeg() {
        let tools = setup()
        #expect(tools.offer(.convert))
        #expect(tools.builds.map(\.name) == ["ffmpeg", "ffprobe"])
        #expect(tools.offerText == "Converting video and audio needs a free tool, ffmpeg (about 57 MB). Download it?")
    }

    @Test func onlyYtDlpMissing() {
        let tools = setup(missing: ["yt-dlp"])
        #expect(tools.offer(.download))
        #expect(tools.offerText == "Downloads need a free tool, yt-dlp (about 37 MB). Download it?")
    }

    @Test func nothingMissingOrNoManifestOffersNothing() {
        let tools = setup(missing: [])
        #expect(!tools.offer(.download))
        #expect(tools.phase == .hidden)
        let bare = ToolSetup(manifest: nil, missing: { _ in ["yt-dlp"] }) { _, _ in }
        #expect(!bare.offer(.download))
        #expect(bare.phase == .hidden)
    }

    @Test func acceptingInstallsTheOfferedBuildsThenRetriesEveryWaitingAction() async {
        let installed = Mutex<[[String]]>([])
        let tools = setup { builds, progress in
            installed.withLock { $0.append(builds.map(\.name)) }
            progress(1)
        }
        var retried: [String] = []
        tools.offer(.download) { retried.append("first") }
        tools.offer(.download) { retried.append("second") }
        tools.accept()
        #expect(tools.phase == .downloading(0))
        await tools.running?.value
        #expect(installed.withLock { $0 } == [["yt-dlp", "deno", "ffmpeg", "ffprobe"]])
        #expect(retried == ["first", "second"])
        #expect(tools.phase == .hidden)
    }

    @Test func progressReachesTheCard() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let tools = setup { _, progress in
            progress(0.42)
            for await _ in gate.stream { break }
        }
        tools.offer(.download)
        tools.accept()
        for _ in 0..<200 where tools.phase != .downloading(0.42) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(tools.phase == .downloading(0.42))
        gate.continuation.yield()
        await tools.running?.value
    }

    @Test func aFailureSaysWhyAndCanBeTriedAgain() async {
        let attempts = Mutex(0)
        let tools = setup { _, _ in
            if attempts.withLock({ $0 += 1; return $0 }) == 1 { throw ToolInstallError.checksum("ffmpeg") }
        }
        var retried = 0
        tools.offer(.download) { retried += 1 }
        tools.accept()
        await tools.running?.value
        #expect(tools.phase == .failed("ffmpeg did not match its checksum; nothing was installed"))
        #expect(retried == 0)
        tools.accept()
        await tools.running?.value
        #expect(tools.phase == .hidden)
        #expect(retried == 1)
    }

    @Test func notNowForgetsTheWaitingActions() async {
        let tools = setup()
        var retried = 0
        tools.offer(.download) { retried += 1 }
        tools.decline()
        #expect(tools.phase == .hidden)
        tools.offer(.download)
        tools.accept()
        await tools.running?.value
        #expect(retried == 0)
    }

    @Test func aDownloadOfferWidensAConversionOffer() {
        let tools = setup()
        tools.offer(.convert)
        tools.offer(.download)
        #expect(tools.builds.map(\.name) == ["yt-dlp", "deno", "ffmpeg", "ffprobe"])
        #expect(tools.need == .download)
    }
}
