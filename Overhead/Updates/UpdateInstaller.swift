import Foundation
import Security

/// An update checked and copied beside the app, ready to take its place.
struct PreparedUpdate: Equatable, Sendable {
    /// Holds the update as `new/<the app's name>`.
    var staging: URL
    var version: AppVersion
}

/// Downloads a release and copies its app beside the installed one (`staging`), so the swap
/// itself is a rename. The hash is checked before the disk image is opened; the signature, the
/// bundle id and the version are checked on the copy. The installed app is never touched, and a
/// failure leaves nothing behind.
struct UpdateInstaller: Sendable {
    var app: URL
    var bundleID: String
    /// What the update must be signed as: the running app's own designated requirement.
    var requirement: String
    var fetch: ToolInstaller.Fetch = ToolInstaller.urlSessionFetch

    private var folder: URL { app.deletingLastPathComponent() }
    var staging: URL { folder.appendingPathComponent(".Overhead-update", isDirectory: true) }

    /// False for a copy run from the disk image, from a folder of another user, or without a
    /// fixed signature: those update by hand.
    var canReplaceApp: Bool {
        let files = FileManager.default
        return Self.isFixed(requirement) && files.isWritableFile(atPath: folder.path) && files.isWritableFile(atPath: app.path)
    }

    /// An ad-hoc signature is matched by its own build only (`cdhash`), never by an update.
    static func isFixed(_ requirement: String) -> Bool { requirement.contains("certificate ") }

    func prepare(_ release: UpdateRelease, progress: @escaping @Sendable (Double) -> Void) async throws -> PreparedUpdate {
        let files = FileManager.default
        let dmg: URL
        do {
            dmg = try await fetch(release.download) { progress(min(Double($0) / Double(release.size), 1)) }
        } catch {
            throw UpdateError.download
        }
        defer { try? files.removeItem(at: dmg) }
        guard (try? ToolInstaller.sha256(of: dmg)) == release.sha256 else { throw UpdateError.checksum }

        let update = staging.appendingPathComponent("new/\(app.lastPathComponent)", isDirectory: true)
        do {
            try copyApp(from: dmg, to: update)
            guard Self.isSigned(update, as: requirement) else { throw UpdateError.signature }
            let info = NSDictionary(contentsOf: update.appendingPathComponent("Contents/Info.plist"))
            guard info?["CFBundleIdentifier"] as? String == bundleID,
                  (info?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) == release.version
            else { throw UpdateError.wrongVersion }
        } catch {
            discard()
            throw error
        }
        return PreparedUpdate(staging: staging, version: release.version)
    }

    func discard() { try? FileManager.default.removeItem(at: staging) }

    private func copyApp(from dmg: URL, to update: URL) throws {
        let files = FileManager.default
        let mount = files.temporaryDirectory.appendingPathComponent("overhead-update-\(UUID().uuidString)", isDirectory: true)
        do { try files.createDirectory(at: mount, withIntermediateDirectories: true) } catch { throw UpdateError.open }
        // Not recursive: were the image still mounted, its files are not ours to delete.
        defer { rmdir(mount.path) }
        guard Self.hdiutil(["attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        else { throw UpdateError.open }
        defer { if !Self.hdiutil(["detach", "-quiet", mount.path]) { _ = Self.hdiutil(["detach", "-quiet", "-force", mount.path]) } }
        let source = mount.appendingPathComponent("Overhead.app", isDirectory: true)
        let type = (try? files.attributesOfItem(atPath: source.path))?[.type] as? FileAttributeType
        guard type == .typeDirectory else { throw UpdateError.open }
        do {
            if files.fileExists(atPath: staging.path) { try files.removeItem(at: staging) }
            try files.createDirectory(at: update.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: source, to: update)
        } catch {
            throw UpdateError.place
        }
    }

    private static func hdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationReason == .exit && process.terminationStatus == 0
    }

    // MARK: Signatures

    /// Whether the app on disk is whole and meets the requirement, code inside it included.
    static func isSigned(_ app: URL, as requirement: String) -> Bool {
        var code: SecStaticCode?
        var rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
    }

    /// The running app's designated requirement; nil when it is not signed at all.
    static func ownRequirement() -> String? {
        var own: SecCode?
        var code: SecStaticCode?
        var rule: SecRequirement?
        var text: CFString?
        guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
              SecCodeCopyStaticCode(own, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &rule) == errSecSuccess, let rule,
              SecRequirementCopyString(rule, [], &text) == errSecSuccess
        else { return nil }
        return text as String?
    }
}
