import Foundation

/// Whether a backend can run on this Mac, asked each time the picker opens: ffmpeg is found
/// in Overhead's or Homebrew's folders, an Office or iWork app is installed; the built-in frameworks always
/// are.
enum ConvertAvailability {
    static func system(_ backend: ConvertBackend) -> Bool {
        switch backend {
        case .ffmpeg: FFmpegLocator.locate() != nil
        case let .office(app): WorkspaceLauncher().isInstalled(app.bundleID)
        default: true
        }
    }
}
