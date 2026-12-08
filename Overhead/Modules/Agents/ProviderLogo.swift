import SwiftUI

/// Which logo stands for an agent and how it is coloured. The images live in
/// AgentLogos.xcassets: Claude's starburst in its own orange, the OpenAI knot as a template.
struct ProviderLogo: Equatable {
    enum Tint: Equatable {
        /// Drawn in the image's own colours.
        case original
        /// A template image, tinted to the label colour (or a given style).
        case label
    }

    let assetName: String
    let tint: Tint

    init(_ agent: AgentKind) {
        switch agent {
        case .claude: assetName = "AgentLogoClaude"; tint = .original
        case .codex: assetName = "AgentLogoOpenAI"; tint = .label
        }
    }
}

/// An agent's logo at a square size; `dimmed` for an unavailable state.
struct AgentLogoView: View {
    let agent: AgentKind
    let size: CGFloat
    var dimmed = false

    var body: some View {
        let logo = ProviderLogo(agent)
        Image(logo.assetName)
            .renderingMode(logo.tint == .label ? .template : .original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .foregroundStyle(.primary)
        .frame(width: size, height: size)
        .saturation(dimmed ? 0 : 1)
        .opacity(dimmed ? 0.4 : 1)
        .accessibilityHidden(true)
    }
}
