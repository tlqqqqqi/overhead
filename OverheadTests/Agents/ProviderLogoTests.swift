import Testing
@testable import Overhead

struct ProviderLogoTests {
    @Test func claudeKeepsItsOwnColours() {
        let logo = ProviderLogo(.claude)
        #expect(logo.assetName == "AgentLogoClaude")
        #expect(logo.tint == .original)
    }

    @Test func codexShowsTheOpenAILogoTintedToTheLabelColour() {
        let logo = ProviderLogo(.codex)
        #expect(logo.assetName == "AgentLogoOpenAI")
        #expect(logo.tint == .label)
    }

    @Test func everyAgentHasADistinctLogo() {
        let names = Set(AgentKind.allCases.map { ProviderLogo($0).assetName })
        #expect(names.count == AgentKind.allCases.count)
    }
}
