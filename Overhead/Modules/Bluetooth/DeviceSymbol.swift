import Foundation

/// The SF Symbol for a device: by Apple product id (AirPods, Pro, Max, Beats), else by device
/// class, else a generic radio symbol.
///
/// Product ids: The Apple Wiki "Bluetooth PIDs" (from macOS CoreTypes bundles), cross-checked
/// with the librepods and AirPodsDesktop model tables; this Mac reports 0x2014 for AirPods Pro 2.
enum DeviceSymbol {
    static let appleVendor = 0x004C
    static let generic = "dot.radiowaves.left.and.right"

    static let byProduct: [Int: String] = [
        0x2002: "airpods",               // AirPods (1st generation)
        0x200F: "airpods",               // AirPods (2nd generation)
        0x2013: "airpods.gen3",          // AirPods (3rd generation)
        0x2019: "airpods.gen4",          // AirPods 4
        0x201B: "airpods.gen4",          // AirPods 4 (ANC)
        0x200E: "airpods.pro",           // AirPods Pro (1st generation)
        0x2014: "airpods.pro",           // AirPods Pro 2 (Lightning)
        0x2024: "airpods.pro",           // AirPods Pro 2 (USB-C)
        0x2027: "airpods.pro",           // AirPods Pro 3
        0x200A: "airpods.max",           // AirPods Max (Lightning)
        0x201F: "airpods.max",           // AirPods Max (USB-C)
        0x202D: "airpods.max",           // AirPods Max 2
        0x2003: "beats.powerbeats3",     // Powerbeats3
        0x200D: "beats.powerbeats",      // Powerbeats (4th generation)
        0x200B: "beats.powerbeats.pro",  // Powerbeats Pro
        0x201D: "beats.powerbeats.pro",  // Powerbeats Pro 2
        0x2005: "beats.earphones",       // BeatsX
        0x2010: "beats.earphones",       // Beats Flex
        0x2011: "beats.studiobuds",      // Beats Studio Buds
        0x2016: "beats.studiobuds",      // Beats Studio Buds +
        0x2012: "beats.fitpro",          // Beats Fit Pro
        0x2026: "beats.solobuds",        // Beats Solo Buds
        0x2006: "beats.headphones",      // Beats Solo3
        0x2009: "beats.headphones",      // Beats Studio3
        0x200C: "beats.headphones",      // Beats Solo Pro
        0x2017: "beats.headphones",      // Beats Studio Pro
        0x2025: "beats.headphones",      // Beats Solo 4
        0x201A: "beats.pill",            // Beats Pill
        0x2600: "beats.pill",            // Beats Pill+
    ]

    /// system_profiler's `device_minorType` words, matched case-insensitively.
    static let byClass: [(word: String, symbol: String)] = [
        ("headphone", "headphones"),
        ("headset", "headphones"),
        ("keyboard", "keyboard"),
        ("mouse", "computermouse"),
        ("gamepad", "gamecontroller"),
        ("joystick", "gamecontroller"),
        ("speaker", "hifispeaker"),
    ]

    static func name(vendorID: Int?, productID: Int?, minorType: String?) -> String {
        if vendorID == appleVendor, let productID, let symbol = byProduct[productID] {
            return symbol
        }
        if let minor = minorType?.lowercased(),
           let match = byClass.first(where: { minor.contains($0.word) }) {
            return match.symbol
        }
        return generic
    }

    static var allNames: Set<String> {
        Set(byProduct.values).union(byClass.map(\.symbol)).union([generic])
    }
}
