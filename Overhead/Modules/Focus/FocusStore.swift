import Foundation
import SwiftUI

/// The Focus that is on: what a peek shows.
struct FocusMode: Equatable {
    var id: String
    var name: String
    var symbol: String
    var colour: Color
}

/// Reads the private Focus store in ~/Library/DoNotDisturb/DB.
/// The shape is undocumented: anything unexpected gives nil, never a crash.
enum FocusStore {
    static let assertionsFile = "Assertions.json"
    static let configurationsFile = "ModeConfigurations.json"

    /// The active mode: the newest assertion record's mode, looked up in the configurations.
    static func activeMode(assertions: Data, configurations: Data) -> FocusMode? {
        guard let id = activeModeID(assertions: assertions) else { return nil }
        return mode(id: id, configurations: configurations)
    }

    /// The newest assertion's mode id; nil when no Focus is on or the shape is unknown.
    static func activeModeID(assertions: Data) -> String? {
        guard let root = firstData(assertions),
              let records = root["storeAssertionRecords"] as? [[String: Any]] else { return nil }
        let entries: [(id: String, start: Double)] = records.compactMap { record in
            guard let details = record["assertionDetails"] as? [String: Any],
                  let id = details["assertionDetailsModeIdentifier"] as? String,
                  let start = (record["assertionStartDateTimestamp"] as? NSNumber)?.doubleValue else { return nil }
            return (id, start)
        }
        return entries.max { $0.start < $1.start }?.id
    }

    static func mode(id: String, configurations: Data) -> FocusMode? {
        guard let root = firstData(configurations),
              let all = root["modeConfigurations"] as? [String: Any] else { return nil }
        for case let entry as [String: Any] in all.values {
            guard let mode = entry["mode"] as? [String: Any],
                  mode["modeIdentifier"] as? String == id,
                  let name = mode["name"] as? String else { continue }
            let stored = (mode["symbolImageName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return FocusMode(
                id: id,
                name: name,
                symbol: stored ?? builtInSymbols[id] ?? "moon.fill",
                colour: colour(named: mode["tintColorName"] as? String) ?? builtInColours[id] ?? .indigo
            )
        }
        return nil
    }

    private static func firstData(_ data: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["data"] as? [Any] else { return nil }
        return list.first as? [String: Any]
    }

    static let builtInSymbols: [String: String] = [
        "com.apple.donotdisturb.mode.default": "moon.fill",
        "com.apple.sleep.sleep-mode": "bed.double.fill",
        "com.apple.focus.work": "person.lanyardcard.fill",
        "com.apple.focus.personal-time": "person.fill",
        "com.apple.focus.mindfulness": "apple.meditate",
        "com.apple.focus.driving": "car.fill",
        "com.apple.donotdisturb.mode.driving": "car.fill",
        "com.apple.focus.fitness": "figure.run",
        "com.apple.focus.reading": "book.fill",
        "com.apple.focus.gaming": "gamecontroller.fill",
    ]

    static let builtInColours: [String: Color] = [
        "com.apple.donotdisturb.mode.default": .indigo,
        "com.apple.sleep.sleep-mode": .teal,
        "com.apple.focus.work": .teal,
        "com.apple.focus.personal-time": .purple,
        "com.apple.focus.mindfulness": .cyan,
        "com.apple.focus.driving": .blue,
        "com.apple.donotdisturb.mode.driving": .blue,
        "com.apple.focus.fitness": .green,
        "com.apple.focus.reading": .orange,
        "com.apple.focus.gaming": .blue,
    ]

    /// "systemTealColor" or "teal" to a SwiftUI colour; nil for an unknown name.
    static func colour(named raw: String?) -> Color? {
        guard var name = raw?.lowercased(), !name.isEmpty else { return nil }
        if name.hasPrefix("system") { name.removeFirst("system".count) }
        if name.hasSuffix("color") { name.removeLast("color".count) }
        switch name {
        case "red": return .red
        case "orange": return .orange
        case "yellow": return .yellow
        case "green": return .green
        case "mint": return .mint
        case "teal": return .teal
        case "cyan": return .cyan
        case "blue": return .blue
        case "indigo": return .indigo
        case "purple": return .purple
        case "pink": return .pink
        case "brown": return .brown
        case "gray", "grey": return .gray
        default: return nil
        }
    }
}
