import AppKit
import SwiftUI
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

    @Test func theNewHarnessesShowTheirOwnMarks() {
        #expect(ProviderLogo(.omp).assetName == "AgentLogoOmp" && ProviderLogo(.omp).tint == .label)
        #expect(ProviderLogo(.opencode).assetName == "AgentLogoOpenCode" && ProviderLogo(.opencode).tint == .label)
        #expect(ProviderLogo(.devin).assetName == "AgentLogoDevin" && ProviderLogo(.devin).tint == .label)
        #expect(ProviderLogo(.antigravity).assetName == "AgentLogoAntigravity" && ProviderLogo(.antigravity).tint == .original)
        #expect(ProviderLogo(.copilot).assetName == "AgentLogoCopilot" && ProviderLogo(.copilot).tint == .label)
    }

    @Test func everyLogoIsInTheAppsAssets() {
        for agent in AgentKind.allCases {
            #expect(NSImage(named: ProviderLogo(agent).assetName) != nil, "\(agent)")
        }
    }

    @Test func onlyClaudeAndCodexReportUsage() {
        #expect(AgentKind.withUsage == [.claude, .codex])
    }

    @Test func theKindsAreTheWireNames() {
        #expect(AgentKind.allCases.map(\.rawValue) == ["claude", "codex", "omp", "opencode", "devin", "antigravity", "copilot"])
        #expect(AgentKind.allCases.map(\.name) == ["Claude", "Codex", "omp", "OpenCode", "Devin", "Antigravity", "Copilot"])
    }

    @Test func everyAgentHasItsOwnHueAndARealSymbol() {
        let hues = AgentKind.allCases.map(\.hue)
        for (index, hue) in hues.enumerated() {
            #expect(!hues[(index + 1)...].contains(hue), "\(AgentKind.allCases[index])")
        }
        for agent in AgentKind.allCases {
            #expect(NSImage(systemSymbolName: agent.symbol, accessibilityDescription: nil) != nil, "\(agent)")
        }
    }
}
