import AppKit
import Foundation
import Observation

/// A player the empty music widget offers to open: Music, Spotify when it is
/// installed, YouTube - its installed web app, else the website - and Yandex Music:
/// its app, else its web app, else the website.
struct PlayerShortcut: Identifiable, Equatable {
    enum Kind: Equatable, Hashable { case music, spotify, youtube, yandexMusic }
    enum Target: Equatable {
        case app(URL)
        case web(URL)
    }

    let kind: Kind
    let name: String
    let target: Target
    var id: Kind { kind }
}

/// What the shortcuts need from the system: `NSWorkspace` and the file system in the app, a
/// fake in tests, so no test opens an app.
@MainActor
protocol PlayerWorkspace: AnyObject {
    func fileExists(_ url: URL) -> Bool
    /// The items directly in `directory`; empty when it cannot be read.
    func contents(of directory: URL) -> [URL]
    func icon(forFile path: String) -> NSImage
    func openApplication(at url: URL)
    func open(_ url: URL)
}

@MainActor
final class SystemPlayerWorkspace: PlayerWorkspace {
    func fileExists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func contents(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    func icon(forFile path: String) -> NSImage { NSWorkspace.shared.icon(forFile: path) }

    func openApplication(at url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }
}

enum PlayerShortcuts {
    static let music = URL(filePath: "/System/Applications/Music.app")
    static let spotify = URL(filePath: "/Applications/Spotify.app")
    static let youtube = URL(string: "https://www.youtube.com")!
    static let yandexMusic = URL(string: "https://music.yandex.ru")!
    /// Yandex Music's app names, lowercased and NFC (Cyrillic names can sit on disk decomposed).
    /// No bundle id is matched: none is known.
    static let yandexMusicNames: Set<String> = ["yandex music", "яндекс музыка", "яндекс.музыка"]

    /// An app's name, lowercased and NFC, for comparing against known names.
    static func appName(_ url: URL) -> String? {
        guard url.pathExtension == "app" else { return nil }
        return url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Where browsers install web apps ("Install YouTube as an app"): Brave, Chrome, Edge, and
    /// Safari's Add to Dock, which puts them in ~/Applications itself.
    static func webAppFolders(home: URL) -> [URL] {
        let applications = home.appending(path: "Applications", directoryHint: .isDirectory)
        return [
            applications.appending(path: "Brave Browser Apps.localized", directoryHint: .isDirectory),
            applications.appending(path: "Chrome Apps.localized", directoryHint: .isDirectory),
            applications.appending(path: "Edge Apps.localized", directoryHint: .isDirectory),
            applications,
        ]
    }

    @MainActor
    static func find(in workspace: PlayerWorkspace, home: URL) -> [PlayerShortcut] {
        var shortcuts: [PlayerShortcut] = []
        if workspace.fileExists(music) {
            shortcuts.append(PlayerShortcut(kind: .music, name: "Music", target: .app(music)))
        }
        if workspace.fileExists(spotify) {
            shortcuts.append(PlayerShortcut(kind: .spotify, name: "Spotify", target: .app(spotify)))
        }
        let webApp = webAppFolders(home: home).lazy
            .flatMap { workspace.contents(of: $0) }
            .first { $0.pathExtension == "app" && $0.deletingPathExtension().lastPathComponent.lowercased() == "youtube" }
        shortcuts.append(PlayerShortcut(kind: .youtube, name: "YouTube", target: webApp.map { .app($0) } ?? .web(youtube)))
        let appFolders = [URL(filePath: "/Applications", directoryHint: .isDirectory),
                          home.appending(path: "Applications", directoryHint: .isDirectory)]
        let yandexApp = appFolders.lazy
            .flatMap { workspace.contents(of: $0) }
            .first { appName($0).map(yandexMusicNames.contains) ?? false }
        // The web app folders are read only when no native app was found.
        let yandexFound = yandexApp ?? webAppFolders(home: home).lazy
            .flatMap { workspace.contents(of: $0) }
            .first { appName($0).map(yandexMusicNames.contains) ?? false }
        let yandexTarget: PlayerShortcut.Target = yandexFound.map { .app($0) } ?? .web(yandexMusic)
        shortcuts.append(PlayerShortcut(kind: .yandexMusic, name: "Yandex Music", target: yandexTarget))
        return shortcuts
    }
}

/// The shortcuts and their icons. App icons come from the apps; YouTube always shows the
/// bundled `MusicYouTube` picture the user chose, web app or not, so no network.
/// Yandex Music shows its app's icon when it is an app, else the bundled `MusicYandex`.
@MainActor
@Observable
final class PlayerShortcutsModel {
    private(set) var shortcuts: [PlayerShortcut] = []
    private var icons: [PlayerShortcut.Kind: NSImage] = [:]

    @ObservationIgnored private let workspace: PlayerWorkspace
    @ObservationIgnored private let home: URL

    init(
        workspace: PlayerWorkspace = SystemPlayerWorkspace(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.workspace = workspace
        self.home = home
    }

    func icon(for kind: PlayerShortcut.Kind) -> NSImage? { icons[kind] }

    /// Looks for the players again (cheap: a few file checks); called when the empty state shows.
    func refresh() {
        shortcuts = PlayerShortcuts.find(in: workspace, home: home)
        var icons: [PlayerShortcut.Kind: NSImage] = [:]
        for shortcut in shortcuts {
            if shortcut.kind == .youtube {
                icons[shortcut.kind] = NSImage(named: "MusicYouTube")
            } else if case .app(let url) = shortcut.target {
                icons[shortcut.kind] = workspace.icon(forFile: url.path)
            } else if shortcut.kind == .yandexMusic {
                icons[shortcut.kind] = NSImage(named: "MusicYandex")
            }
        }
        self.icons = icons
    }

    func open(_ kind: PlayerShortcut.Kind) {
        guard let shortcut = shortcuts.first(where: { $0.kind == kind }) else { return }
        switch shortcut.target {
        case .app(let url): workspace.openApplication(at: url)
        case .web(let url): workspace.open(url)
        }
    }
}
