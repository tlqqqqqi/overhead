import AppKit

/// Which browser yt-dlp reads cookies from, so YouTube's bot check sees a signed-in visitor.
/// Only the browser's name is passed; cookie values never pass through the app.
enum CookieBrowser {
    /// Bundle ids to yt-dlp's `--cookies-from-browser` names, in fallback order.
    static let known: [(bundleID: String, name: String)] = [
        ("com.brave.Browser", "brave"),
        ("com.google.Chrome", "chrome"),
        ("com.apple.Safari", "safari"),
        ("org.mozilla.firefox", "firefox"),
        ("com.microsoft.edgemac", "edge"),
    ]

    /// "Brave" for "brave", as the browser's own name reads; a generic phrase when unknown.
    static func displayName(of name: String?) -> String {
        switch name {
        case "brave": "Brave"
        case "chrome": "Chrome"
        case "safari": "Safari"
        case "firefox": "Firefox"
        case "edge": "Edge"
        case let other?: other.prefix(1).uppercased() + other.dropFirst()
        case nil: "the browser's"
        }
    }

    static func name(forBundleID bundleID: String) -> String? {
        let id = bundleID.lowercased()
        return known.first { $0.bundleID.lowercased() == id }?.name
    }

    /// The default browser if yt-dlp supports it, else the first installed one in `known` order.
    static func resolve(defaultBundleID: String?, isInstalled: (String) -> Bool) -> String? {
        if let defaultBundleID, let name = name(forBundleID: defaultBundleID) { return name }
        return known.first { isInstalled($0.bundleID) }?.name
    }

    /// The system's answer: the app that opens https links, and the installed browsers.
    @MainActor static func system() -> String? {
        let workspace = NSWorkspace.shared
        let app = URL(string: "https://example.com").flatMap(workspace.urlForApplication(toOpen:))
        return resolve(
            defaultBundleID: app.flatMap { Bundle(url: $0)?.bundleIdentifier },
            isInstalled: { workspace.urlForApplication(withBundleIdentifier: $0) != nil }
        )
    }
}
