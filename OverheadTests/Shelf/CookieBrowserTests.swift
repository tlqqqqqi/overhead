import Foundation
import Testing
@testable import Overhead

struct CookieBrowserTests {
    @Test(arguments: [
        ("com.brave.Browser", "brave"),
        ("com.google.Chrome", "chrome"),
        ("com.apple.Safari", "safari"),
        ("org.mozilla.firefox", "firefox"),
        ("com.microsoft.edgemac", "edge"),
    ])
    func knownBrowsersMapToYtDlpNames(_ bundleID: String, _ name: String) {
        #expect(CookieBrowser.name(forBundleID: bundleID) == name)
        #expect(CookieBrowser.name(forBundleID: bundleID.lowercased()) == name)
    }

    @Test func anUnknownBrowserHasNoName() {
        #expect(CookieBrowser.name(forBundleID: "com.example.browser") == nil)
    }

    @Test func theDefaultBrowserWinsWhenSupported() {
        let pick = CookieBrowser.resolve(defaultBundleID: "com.google.Chrome", isInstalled: { _ in true })
        #expect(pick == "chrome")
    }

    @Test func anUnsupportedDefaultFallsBackToTheFirstInstalledInOrder() {
        let installed: Set<String> = ["com.apple.Safari", "com.google.Chrome"]
        let pick = CookieBrowser.resolve(defaultBundleID: "com.example.browser", isInstalled: installed.contains)
        #expect(pick == "chrome")
        #expect(CookieBrowser.resolve(defaultBundleID: nil, isInstalled: installed.contains) == "chrome")
    }

    @Test func noSupportedBrowserMeansNoCookies() {
        #expect(CookieBrowser.resolve(defaultBundleID: "com.example.browser", isInstalled: { _ in false }) == nil)
    }
}

struct CookieArgumentTests {
    private let folder = URL(fileURLWithPath: "/tmp/Downloads")
    private let ffmpeg = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")

    @Test func aBrowserIsPassedToYtDlpBeforeTheLink() throws {
        let link = try #require(URL(string: "https://example.com/v"))
        let with = try YtDlpCommand.arguments(link: link, folder: folder, ffmpeg: ffmpeg, cookiesFrom: "brave")
        #expect(with.firstIndex(of: "--cookies-from-browser").map { with[$0 + 1] } == "brave")
        #expect(with.suffix(2) == ["--", "https://example.com/v"])
        let without = try YtDlpCommand.arguments(link: link, folder: folder, ffmpeg: ffmpeg)
        #expect(!without.contains("--cookies-from-browser"))
    }

    @Test(arguments: [
        "ERROR: could not find brave cookies database in \"/Users/someone/Library/Application Support/BraveSoftware/Brave-Browser\"",
        "ERROR: could not copy Chrome cookie database. See  https://github.com/yt-dlp/yt-dlp/issues/7271  for more info",
        "ERROR: [Errno 1] Operation not permitted: '/Users/someone/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies'",
    ])
    func cookieReadFailuresGetTheirOwnMessage(_ line: String) {
        #expect(YtDlpOutput.errorMessage(from: [line]) == YtDlpOutput.cookieFailure)
    }

    @Test func aKeychainFailureSaysToAllowAccess() {
        let lines = [
            "ERROR: Failed to decrypt cookies: cannot read the keychain password (find-generic-password failed)",
        ]
        #expect(YtDlpOutput.errorMessage(from: lines) == YtDlpOutput.keychainFailure)
    }

    @MainActor @Test func theDownloaderAsksForTheResolvedBrowser() throws {
        let runner = FakeRunner()
        let tools = DownloadTools(
            ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        )
        let temp = try TempDir()
        let downloader = YtDlpDownloader(
            runner: runner, folder: temp.url, locate: { .success(tools) }, cookieBrowser: { "safari" }, log: { _ in }
        )
        downloader.start(try #require(URL(string: "https://example.com/v"))) { _ in }
        let arguments = try #require(runner.runs.first).arguments
        #expect(arguments.firstIndex(of: "--cookies-from-browser").map { arguments[$0 + 1] } == "safari")
    }
}
