import AppKit
import Foundation
import Testing
@testable import Overhead

/// The workspace as the test sets it up: which files exist, what folders hold, and what was
/// opened. Never touches real apps.
@MainActor
final class FakeWorkspace: PlayerWorkspace {
    var files: Set<String> = []
    var folders: [String: [String]] = [:]
    private(set) var launched: [URL] = []
    private(set) var opened: [URL] = []
    private(set) var iconRequests: [String] = []

    func fileExists(_ url: URL) -> Bool { files.contains(url.path) }

    func contents(of directory: URL) -> [URL] {
        (folders[directory.path] ?? []).map { directory.appending(path: $0) }
    }

    func icon(forFile path: String) -> NSImage {
        iconRequests.append(path)
        return NSImage(size: NSSize(width: 64, height: 64))
    }

    func openApplication(at url: URL) { launched.append(url) }
    func open(_ url: URL) { opened.append(url) }
}

@MainActor
struct PlayerShortcutsTests {
    private let home = URL(filePath: "/tmp/overhead-test-home")
    private let brave = "/tmp/overhead-test-home/Applications/Brave Browser Apps.localized"
    private let chrome = "/tmp/overhead-test-home/Applications/Chrome Apps.localized"

    private func workspace(spotify: Bool = true) -> FakeWorkspace {
        let workspace = FakeWorkspace()
        workspace.files = ["/System/Applications/Music.app"]
        if spotify { workspace.files.insert("/Applications/Spotify.app") }
        return workspace
    }

    // MARK: Which players

    @Test func musicSpotifyAndYouTubeInThatOrder() {
        let shortcuts = PlayerShortcuts.find(in: workspace(), home: home)
        #expect(shortcuts.map(\.kind) == [.music, .spotify, .youtube, .yandexMusic])
        #expect(shortcuts[0].target == .app(URL(filePath: "/System/Applications/Music.app")))
        #expect(shortcuts[1].target == .app(URL(filePath: "/Applications/Spotify.app")))
    }

    @Test func spotifyOnlyWhenInstalled() {
        let shortcuts = PlayerShortcuts.find(in: workspace(spotify: false), home: home)
        #expect(shortcuts.map(\.kind) == [.music, .youtube, .yandexMusic])
    }

    @Test func youTubeOpensTheInstalledWebApp() {
        let workspace = workspace()
        workspace.folders[brave] = ["Notes Helper.app", "YouTube.app", "Icon\r"]
        let youtube = PlayerShortcuts.find(in: workspace, home: home).first { $0.kind == .youtube }
        #expect(youtube?.target == .app(URL(filePath: brave).appending(path: "YouTube.app")))
    }

    @Test func aChromeWebAppIsFoundToo() {
        let workspace = workspace()
        workspace.folders[chrome] = ["youtube.app"]
        let youtube = PlayerShortcuts.find(in: workspace, home: home).first { $0.kind == .youtube }
        #expect(youtube?.target == .app(URL(filePath: chrome).appending(path: "youtube.app")))
    }

    @Test func withoutAWebAppYouTubeOpensInTheBrowser() {
        let workspace = workspace()
        workspace.folders[brave] = ["YouTube Music.app", "NotYouTube.app"]
        let youtube = PlayerShortcuts.find(in: workspace, home: home).first { $0.kind == .youtube }
        #expect(youtube?.target == .web(URL(string: "https://www.youtube.com")!))
    }

    // MARK: Yandex Music

    private func yandex(_ workspace: FakeWorkspace) -> PlayerShortcut? {
        PlayerShortcuts.find(in: workspace, home: home).first { $0.kind == .yandexMusic }
    }

    @Test(arguments: ["Yandex Music.app", "yandex music.app", "Яндекс Музыка.app", "Яндекс.Музыка.app"])
    func yandexMusicOpensTheInstalledAppByName(_ name: String) {
        let workspace = workspace()
        workspace.folders["/Applications"] = ["Safari.app", name]
        #expect(yandex(workspace)?.target == .app(URL(filePath: "/Applications").appending(path: name)))
    }

    @Test func yandexMusicInTheUsersApplicationsFolder() {
        let workspace = workspace()
        workspace.folders["/tmp/overhead-test-home/Applications"] = ["Yandex Music.app"]
        #expect(yandex(workspace)?.target == .app(URL(filePath: "/tmp/overhead-test-home/Applications/Yandex Music.app")))
    }

    @Test func yandexMusicWebAppWhenNoApp() {
        let workspace = workspace()
        workspace.folders[brave] = ["Yandex Music.app"]
        #expect(yandex(workspace)?.target == .app(URL(filePath: brave).appending(path: "Yandex Music.app")))
    }

    @Test func withoutAnAppYandexMusicOpensTheSite() {
        let workspace = workspace()
        workspace.folders["/Applications"] = ["Yandex Browser.app", "Music.app"]
        #expect(yandex(workspace)?.target == .web(URL(string: "https://music.yandex.ru")!))
    }

    @Test func yandexMusicIconIsTheAppsOwnWhenAnApp() throws {
        let workspace = workspace()
        workspace.folders["/Applications"] = ["Yandex Music.app"]
        let model = PlayerShortcutsModel(workspace: workspace, home: home)
        model.refresh()
        #expect(workspace.iconRequests.contains("/Applications/Yandex Music.app"))
        #expect(model.icon(for: .yandexMusic) != nil)
    }

    @Test func yandexMusicSiteShowsTheBundledIcon() throws {
        let bundled = try #require(NSImage(named: "MusicYandex"))
        let model = PlayerShortcutsModel(workspace: workspace(), home: home)
        model.refresh()
        let icon = try #require(model.icon(for: .yandexMusic))
        #expect(icon.tiffRepresentation == bundled.tiffRepresentation)
        model.open(.yandexMusic)
    }

    @Test func aClickOnYandexMusicOpensTheSite() {
        let workspace = workspace()
        let model = PlayerShortcutsModel(workspace: workspace, home: home)
        model.refresh()
        model.open(.yandexMusic)
        #expect(workspace.opened == [URL(string: "https://music.yandex.ru")!])
    }

    // MARK: Icons and opening

    @Test func appIconsComeFromTheAppsThemselves() {
        let workspace = workspace()
        workspace.folders[brave] = ["YouTube.app"]
        let model = PlayerShortcutsModel(workspace: workspace, home: home)
        model.refresh()
        #expect(workspace.iconRequests == ["/System/Applications/Music.app", "/Applications/Spotify.app"])
        #expect(model.shortcuts.allSatisfy { model.icon(for: $0.kind) != nil })
    }

    @Test func youTubeAlwaysShowsTheBundledIcon() throws {
        let bundled = try #require(NSImage(named: "MusicYouTube"))
        for webApp in [true, false] {
            let workspace = workspace()
            if webApp { workspace.folders[brave] = ["YouTube.app"] }
            let model = PlayerShortcutsModel(workspace: workspace, home: home)
            model.refresh()
            let icon = try #require(model.icon(for: .youtube))
            #expect(icon.tiffRepresentation == bundled.tiffRepresentation)
        }
    }

    @Test func aClickOpensTheAppOrTheWebsite() {
        let workspace = workspace()
        let model = PlayerShortcutsModel(workspace: workspace, home: home)
        model.refresh()
        model.open(.spotify)
        model.open(.youtube)
        #expect(workspace.launched == [URL(filePath: "/Applications/Spotify.app")])
        #expect(workspace.opened == [URL(string: "https://www.youtube.com")!])
    }

    // MARK: In the module

    @Test func theModuleOffersPlayersWhenNothingPlays() {
        let workspace = workspace()
        let shortcuts = PlayerShortcutsModel(workspace: workspace, home: home)
        let module = MusicModule(source: FakeNowPlayingSource(), outputs: FakeAudioOutputs(), shortcuts: shortcuts)
        #expect(module.shortcuts === shortcuts)
    }
}
