import Foundation

/// Something a module can show in the closed notch without being asked: a live state (a
/// shoulder, the island), a peek, or the level strip. Each has its own switch in Settings,
/// Notch & Notices.
struct Notice: Equatable, Identifiable {
    enum Kind: Equatable {
        /// Sits in a shoulder or the island while it lasts.
        case live
        /// A short message that drops down and goes.
        case peek
        /// The volume or brightness strip.
        case level
    }

    /// Stable and module-qualified ("timer.finished"); the key of its override in the
    /// settings document. Separate from peek coalescing keys.
    var id: String
    /// Its name in Settings.
    var title: String
    /// Whether it shows while untouched in Settings.
    var defaultOn: Bool
    var kind: Kind

    /// The notice an item without its own notice id belongs to: one per module, on by
    /// default, so a module that declares nothing behaves as before.
    static func catchAll(for moduleID: String, title: String? = nil) -> Notice {
        Notice(id: "\(moduleID).other", title: title ?? "Notices", defaultOn: true, kind: .peek)
    }
}
