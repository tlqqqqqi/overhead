import Foundation
import Synchronization
import Testing
@testable import Overhead

@discardableResult
private func tool(_ path: String, _ arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

/// A sample app installed in a temporary folder, and disk images holding its update. They are
/// signed ad hoc, so the requirement asks for the bundle id alone; the certificate part is
/// checked by scripts/test-make-release.sh and by hand.
private final class Sample {
    static let id = "dev.overhead.sample"
    static let requirement = "identifier \"\(id)\""
    let temp: TempDir
    let applications: URL
    let app: URL
    let state: URL
    var staging: URL { applications.appendingPathComponent(".Overhead-update") }

    init() throws {
        temp = try TempDir()
        applications = temp.url.appendingPathComponent("Applications")
        app = applications.appendingPathComponent("Overhead.app")
        state = temp.url.appendingPathComponent("state")
        try Self.make(app, version: "1.2.0")
    }

    static func make(_ app: URL, version: String, id: String = Sample.id, signed: Bool = true) throws {
        let binary = app.appendingPathComponent("Contents/MacOS/Overhead")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binary)
        let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Overhead", "CFBundlePackageType": "APPL",
                    "CFBundleShortVersionString": version]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        if signed { #expect(try tool("/usr/bin/codesign", ["--force", "-s", "-", app.path]) == 0) }
        else { try? tool("/usr/bin/codesign", ["--remove-signature", app.path]) }
    }

    /// A disk image with the app made by `make`, and the release naming it.
    func image(_ make: (URL) throws -> Void) throws -> (dmg: URL, release: UpdateRelease) {
        let folder = temp.url.appendingPathComponent("image")
        try make(folder.appendingPathComponent("Overhead.app"))
        let dmg = temp.url.appendingPathComponent("Overhead.dmg")
        #expect(try tool("/usr/bin/hdiutil", ["create", "-quiet", "-srcfolder", folder.path, "-format", "UDZO", dmg.path]) == 0)
        return (dmg, UpdateRelease(version: AppVersion("1.3.0")!, minimumSystemVersion: AppVersion("26.0")!,
                                   sha256: try ToolInstaller.sha256(of: dmg), size: 10, notes: ""))
    }

    func installer(serving dmg: URL, app: URL? = nil) -> UpdateInstaller {
        let copy = temp.url.appendingPathComponent("download.dmg")
        return UpdateInstaller(app: app ?? self.app, bundleID: Self.id, requirement: Self.requirement) { _, received in
            try FileManager.default.copyItem(at: dmg, to: copy)
            received(10)
            return copy
        }
    }

    func version(of app: URL) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
    }
}

struct UpdateInstallerTests {
    @Test func aGoodUpdateIsStagedBesideTheAppWithoutTouchingIt() async throws {
        let sample = try Sample()
        let (dmg, release) = try sample.image { try Sample.make($0, version: "1.3.0") }
        let update = try await sample.installer(serving: dmg).prepare(release) { _ in }
        #expect(sample.version(of: update.staging.appendingPathComponent("new/Overhead.app")) == "1.3.0")
        #expect(sample.version(of: sample.app) == "1.2.0")
    }

    private func refused(_ expected: UpdateError, sample: Sample, release change: (inout UpdateRelease) -> Void = { _ in },
                         _ make: (URL) throws -> Void) async throws {
        var (dmg, release) = try sample.image(make)
        change(&release)
        await #expect(throws: expected) { try await sample.installer(serving: dmg).prepare(release) { _ in } }
        #expect(sample.version(of: sample.app) == "1.2.0")
        #expect(!FileManager.default.fileExists(atPath: sample.staging.path))
    }

    @Test func aWrongHashIsRefused() async throws {
        try await refused(.checksum, sample: Sample(), release: { $0.sha256 = String(repeating: "0", count: 64) }) {
            try Sample.make($0, version: "1.3.0")
        }
    }

    /// The right bundle id is not enough: the certificate must be the running copy's.
    @Test func anotherCertificateIsRefused() async throws {
        let sample = try Sample()
        let (dmg, release) = try sample.image { try Sample.make($0, version: "1.3.0") }
        var installer = sample.installer(serving: dmg)
        installer.requirement += " and certificate leaf = H\"\(String(repeating: "ab", count: 20))\""
        await #expect(throws: UpdateError.signature) { try await installer.prepare(release) { _ in } }
    }

    @Test func anotherAppIsRefused() async throws {
        try await refused(.signature, sample: Sample()) { try Sample.make($0, version: "1.3.0", id: "dev.other") }
    }

    @Test func anUnsignedUpdateIsRefused() async throws {
        try await refused(.signature, sample: Sample()) { try Sample.make($0, version: "1.3.0", signed: false) }
    }

    @Test func anUpdateChangedAfterSigningIsRefused() async throws {
        try await refused(.signature, sample: Sample()) { app in
            try Sample.make(app, version: "1.3.0")
            try Data("x".utf8).write(to: app.appendingPathComponent("Contents/extra"))
        }
    }

    /// An old signed release under a new number is not passed off as the update.
    @Test func anOldReleaseUnderANewNumberIsRefused() async throws {
        try await refused(.wrongVersion, sample: Sample()) { try Sample.make($0, version: "1.1.0") }
    }

    @Test func aFolderThatCannotBeWrittenFailsTheCopy() async throws {
        let sample = try Sample()
        let (dmg, release) = try sample.image { try Sample.make($0, version: "1.3.0") }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sample.applications.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sample.applications.path) }
        await #expect(throws: UpdateError.place) { try await sample.installer(serving: dmg).prepare(release) { _ in } }
        #expect(!sample.installer(serving: dmg).canReplaceApp)
        #expect(sample.version(of: sample.app) == "1.2.0")
    }

    @Test func aFailedDownloadIsReported() async throws {
        let sample = try Sample()
        let installer = UpdateInstaller(app: sample.app, bundleID: Sample.id, requirement: Sample.requirement) { _, _ in
            throw URLError(.networkConnectionLost)
        }
        let release = UpdateRelease(version: AppVersion("1.3.0")!, minimumSystemVersion: AppVersion("26.0")!,
                                    sha256: String(repeating: "a", count: 64), size: 10, notes: "")
        await #expect(throws: UpdateError.download) { try await installer.prepare(release) { _ in } }
    }

    /// Only a signature naming a certificate can be matched by the next release.
    @Test func anAdHocCopyCannotUpdateItself() {
        #expect(!UpdateInstaller.isFixed(#"cdhash H"0123""#))
        #expect(UpdateInstaller.isFixed(#"identifier "a" and certificate leaf = H"0123""#))
    }
}

/// The helper script itself, with `open` replaced so no app is launched.
struct UpdateSwapTests {
    /// Runs the swap against a process that has already quit. `opened` is what `open` does.
    private func swap(_ sample: Sample, opened: String, pid: Int32? = nil,
                      requirement: String = Sample.requirement, change: (URL) throws -> Void = { _ in }) throws -> Int32 {
        let update = sample.staging.appendingPathComponent("new/Overhead.app")
        try Sample.make(update, version: "1.3.0")
        try change(update)
        try FileManager.default.createDirectory(at: sample.state, withIntermediateDirectories: true)
        let open = sample.temp.url.appendingPathComponent("open")
        try Data("#!/bin/sh\necho x >>'\(sample.temp.url.path)/opens'\n\(opened)\n".utf8).write(to: open)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: open.path)
        let script = try #require(UpdateSwap.script()).replacingOccurrences(of: "/usr/bin/open", with: "'\(open.path)'")
        let quit = Process()
        quit.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try quit.run()
        quit.waitUntilExit()
        return try tool("/bin/sh", ["-c", script] + UpdateSwap.arguments(
            pid: pid ?? quit.processIdentifier, app: sample.app, staging: sample.staging, state: sample.state,
            version: "1.3.0", requirement: requirement, patience: 1
        ))
    }

    private func failed(_ sample: Sample) -> String? { UpdateSwap(app: sample.app, state: sample.state, requirement: "").takeFailedVersion() }

    @Test func theUpdateTakesThePlaceOnceItReportsItStarted() throws {
        let sample = try Sample()
        let status = try swap(sample, opened: "printf 1.3.0 >'\(sample.state.path)/started'")
        #expect(status == 0)
        #expect(sample.version(of: sample.app) == "1.3.0")
        #expect(!FileManager.default.fileExists(atPath: sample.staging.path))
        #expect(failed(sample) == nil)
    }

    @Test func anUpdateThatDoesNotStartGivesTheOldCopyBack() throws {
        let sample = try Sample()
        #expect(try swap(sample, opened: "") == 1)
        #expect(sample.version(of: sample.app) == "1.2.0")
        #expect(!FileManager.default.fileExists(atPath: sample.staging.path))
        #expect(failed(sample) == "1.3.0")
        #expect(failed(sample) == nil)   // told once
        let opens = try String(contentsOf: sample.temp.url.appendingPathComponent("opens"), encoding: .utf8)
        #expect(opens == "x\nx\n")       // the update, then the old copy
    }

    /// The update runs but never reports: it is stopped before the old copy returns.
    @Test func anUpdateThatHangsIsStopped() throws {
        let sample = try Sample()
        let sleeper = sample.app.appendingPathComponent("Contents/MacOS/sleeper").path
        let status = try swap(sample, opened: "[ ! -x '\(sleeper)' ] || { '\(sleeper)' 60 & echo $! >'\(sample.temp.url.path)/pid'; }") { update in
            try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: update.appendingPathComponent("Contents/MacOS/sleeper").path)
            for path in [update.appendingPathComponent("Contents/MacOS/sleeper").path, update.path] {
                #expect(try tool("/usr/bin/codesign", ["--force", "-s", "-", path]) == 0)
            }
        }
        #expect(status == 1)
        #expect(sample.version(of: sample.app) == "1.2.0")
        let text = try String(contentsOf: sample.temp.url.appendingPathComponent("pid"), encoding: .utf8)
        let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) != 0)
    }

    /// The folder turns read-only during the swap: the old copy is kept and opened where it is.
    @Test func anOldCopyThatCannotGoBackIsKeptAndOpened() throws {
        let sample = try Sample()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sample.applications.path) }
        let status = try swap(sample, opened: "echo \"$1\" >'\(sample.temp.url.path)/last'; chmod 555 '\(sample.applications.path)'")
        #expect(status == 1)
        let old = sample.staging.appendingPathComponent("old/Overhead.app")
        #expect(sample.version(of: old) == "1.2.0")
        let last = try String(contentsOf: sample.temp.url.appendingPathComponent("last"), encoding: .utf8)
        #expect(last == old.path + "\n")
    }

    @Test func anUpdateChangedWhileWaitingIsNotSwappedIn() throws {
        let sample = try Sample()
        let status = try swap(sample, opened: "") { try Data("x".utf8).write(to: $0.appendingPathComponent("Contents/extra")) }
        #expect(status == 1)
        #expect(sample.version(of: sample.app) == "1.2.0")
        #expect(failed(sample) == "1.3.0")
    }

    @Test func aCopyThatDoesNotQuitIsLeftAlone() throws {
        let sample = try Sample()
        #expect(try swap(sample, opened: "", pid: getpid()) == 1)
        #expect(sample.version(of: sample.app) == "1.2.0")
        #expect(!FileManager.default.fileExists(atPath: sample.temp.url.appendingPathComponent("opens").path))
    }

    @Test func theNewCopyReportsItsVersion() throws {
        let sample = try Sample()
        let swap = UpdateSwap(app: sample.app, state: sample.state, requirement: "")
        swap.reportStarted("1.3.0")   // no update under way: nothing is written
        #expect(!FileManager.default.fileExists(atPath: sample.state.path))
        try FileManager.default.createDirectory(at: sample.state, withIntermediateDirectories: true)
        swap.reportStarted("1.3.0")
        #expect(try String(contentsOf: sample.state.appendingPathComponent("started"), encoding: .utf8) == "1.3.0")
    }
}
