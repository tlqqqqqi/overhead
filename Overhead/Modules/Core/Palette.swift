import SwiftUI

/// The feature hues (DESIGN.md, Colour roles): every module and metric has its own colour, so
/// Home and the notch read at a glance by colour. System colours only, so
/// they follow light/dark and Increase Contrast. Use a hue for the feature's value, graph,
/// ring, dial and its one prominent button (hue text on a 22% hue fill); labels stay gray.
enum Palette {
    // Modules
    static let timer = Color.orange
    static let music = Color.pink          // until the artwork gives its own tint
    static let calendar = Color.red
    static let shelf = Color.cyan
    static let download = Color.blue
    static let vpn = Color.teal
    static let agentApproval = Color.blue  // calm, never red
    static let keepAwake = Color(red: 0.55, green: 0.54, blue: 1)

    // Agents
    static let claude = Color.orange
    static let codex = Color.blue
    static let omp = Color.pink
    static let opencode = Color.yellow
    static let devin = Color.green
    static let antigravity = Color.cyan
    static let copilot = Color.purple

    // System metrics
    static let cpu = Color.green
    static let memory = Color.yellow
    static let gpu = Color.purple
    static let network = Color.cyan
    static let disk = Color.indigo
    static let battery = Color.mint
    static let temperature = Color.pink

    // Status, overriding a hue when a value needs attention
    static let warning = Color.orange
    static let critical = Color.red

    /// A load value's colour: the metric's own hue while calm, `warning` from 75%, `critical`
    /// from 90%.
    static func load(_ fraction: Double, hue: Color) -> Color {
        fraction >= 0.9 ? critical : fraction >= 0.75 ? warning : hue
    }

    /// The low-opacity fill behind hue-coloured text (prominent buttons, selected chips).
    static func fill(_ hue: Color) -> Color { hue.opacity(0.22) }
}
