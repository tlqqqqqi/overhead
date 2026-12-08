import Foundation
import Testing
@testable import Overhead

struct AdapterInstallerTests {
    private func temp() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "adapter-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func encoded(_ bytes: [UInt8], in dir: URL) throws -> URL {
        let url = dir.appending(path: "lib.b64")
        // Wrapped lines, as the `base64` tool writes them.
        try Data(Data(bytes).base64EncodedString(options: .lineLength64Characters).utf8).write(to: url)
        return url
    }

    @Test func installsTheDecodedLibraryWhereTheScriptLooksForIt() throws {
        let dir = try temp()
        let bytes = [UInt8](repeating: 7, count: 300)
        let framework = try #require(AdapterInstaller.install(encodedLibrary: encoded(bytes, in: dir), into: dir))
        #expect(framework.lastPathComponent == "MediaRemoteAdapter.framework")
        let binary = framework.appending(path: "MediaRemoteAdapter")
        #expect(try Data(contentsOf: binary) == Data(bytes))
        #expect(FileManager.default.isExecutableFile(atPath: binary.path))
    }

    @Test func aSecondInstallKeepsTheSameFileAndAChangedLibraryReplacesIt() throws {
        let dir = try temp()
        let first = try #require(AdapterInstaller.install(encodedLibrary: encoded([1, 2, 3], in: dir), into: dir))
        let again = try #require(AdapterInstaller.install(encodedLibrary: encoded([1, 2, 3], in: dir), into: dir))
        #expect(first == again)
        _ = AdapterInstaller.install(encodedLibrary: try encoded([9, 9], in: dir), into: dir)
        #expect(try Data(contentsOf: first.appending(path: "MediaRemoteAdapter")) == Data([9, 9]))
    }

    @Test func aMissingOrBrokenResourceInstallsNothing() throws {
        let dir = try temp()
        #expect(AdapterInstaller.install(encodedLibrary: nil, into: dir) == nil)
        let broken = dir.appending(path: "broken.b64")
        try Data("not base64 !!!".utf8).write(to: broken)
        #expect(AdapterInstaller.install(encodedLibrary: broken, into: dir) == nil)
    }

    /// The real resource in the app: it decodes to an arm64 Mach-O library.
    @Test func theAppCarriesAnAdapterLibraryThatDecodes() throws {
        let url = try #require(Bundle.main.url(forResource: AdapterInstaller.libraryResource, withExtension: "b64"))
        let dir = try temp()
        let framework = try #require(AdapterInstaller.install(encodedLibrary: url, into: dir))
        let binary = try Data(contentsOf: framework.appending(path: "MediaRemoteAdapter"))
        #expect(binary.prefix(4) == Data([0xCF, 0xFA, 0xED, 0xFE]))   // 64-bit Mach-O
        #expect(Bundle.main.url(forResource: "mediaremote-adapter", withExtension: "pl") != nil)
    }
}
