import Foundation

/// Puts the vendored adapter library where the upstream script can load it: the script wants
/// a `Name.framework` folder holding a binary called `Name`, and the app carries the binary as
/// base64 text (see `Adapter/README.md`). Decoded once per version into Application Support.
enum AdapterInstaller {
    static let version = "0.9.1"
    static let libraryResource = "mediaremote-adapter-lib"
    static let frameworkName = "MediaRemoteAdapter"

    /// The framework folder, installed if it was missing or differs; nil when the app does not
    /// carry the library or it cannot be written.
    static func install(encodedLibrary: URL?, into support: URL, fileManager: FileManager = .default) -> URL? {
        guard let encodedLibrary,
              let text = try? Data(contentsOf: encodedLibrary),
              let binary = Data(base64Encoded: text, options: .ignoreUnknownCharacters), !binary.isEmpty
        else { return nil }
        let framework = support
            .appending(path: "MediaRemoteAdapter/\(version)/\(frameworkName).framework", directoryHint: .isDirectory)
        let target = framework.appending(path: frameworkName)
        if let existing = try? Data(contentsOf: target), existing == binary { return framework }
        do {
            try fileManager.createDirectory(at: framework, withIntermediateDirectories: true)
            try binary.write(to: target, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            return framework
        } catch {
            return nil
        }
    }

    static func applicationSupport(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Application Support")
        return base.appending(path: "Overhead", directoryHint: .isDirectory)
    }
}
