import Foundation

/// A small value a module keeps in the settings document (a sound name, a switch).
enum SettingValue: Codable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }
}

/// Everything Settings stores, as one versioned document (`SettingsStore.key`). Ids are plain
/// strings: section ids, widget ids, `FeatureKind.wireID`, `MotionPreset.id`. Ids this version
/// does not know are kept, so a downgrade loses nothing.
///
/// Decoding is tolerant field by field: a missing or wrongly typed field takes its default,
/// lists are de-duplicated keeping the first, and the rest of the document survives.
struct SettingsDocument: Codable, Equatable {
    static let currentVersion = 1

    var version = SettingsDocument.currentVersion
    /// Pill order as configured; Home is pinned first whatever this says. Empty: the modules'
    /// own order.
    var tabOrder: [String] = []
    var hiddenTabs: [String] = []
    /// Home's configured order; widgets not named here join by their default.
    var homeOrder: [String] = []
    var hiddenWidgets: [String] = []
    /// Explicit switches; an untouched notice follows its default.
    var noticeOverrides: [String: Bool] = [:]
    /// The live features' ranking for the shoulders. Empty: `FeatureKind.defaultOrder`.
    var priorityOrder: [String] = []
    var motion: String?
    /// Modules' small values, by module-qualified key.
    var values: [String: SettingValue] = [:]
    /// Legacy UserDefaults keys already moved in, so a migration runs once.
    var migratedKeys: [String] = []

    init() {}

    private enum Keys: String, CodingKey {
        case version, tabOrder, hiddenTabs, homeOrder, hiddenWidgets, noticeOverrides, priorityOrder,
             motion, values, migratedKeys
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        func list(_ key: Keys) -> [String] {
            ((try? c.decodeIfPresent([String].self, forKey: key)) ?? nil)?.uniqued() ?? []
        }
        version = ((try? c.decodeIfPresent(Int.self, forKey: .version)) ?? nil) ?? Self.currentVersion
        tabOrder = list(.tabOrder)
        hiddenTabs = list(.hiddenTabs)
        homeOrder = list(.homeOrder)
        hiddenWidgets = list(.hiddenWidgets)
        priorityOrder = list(.priorityOrder)
        migratedKeys = list(.migratedKeys)
        noticeOverrides = ((try? c.decodeIfPresent([String: Bool].self, forKey: .noticeOverrides)) ?? nil) ?? [:]
        motion = (try? c.decodeIfPresent(String.self, forKey: .motion)) ?? nil
        values = ((try? c.decodeIfPresent([String: SettingValue].self, forKey: .values)) ?? nil) ?? [:]
    }
}

extension Array where Element: Hashable {
    /// The elements in order, each kept the first time it appears.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
