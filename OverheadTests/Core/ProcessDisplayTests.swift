import Darwin
import Foundation
import Testing
@testable import Overhead

/// How a process is named and drawn wherever processes are listed (VPN connections, System's
/// top processes and per-app network): pure rules over (executable path, process name, cwd).
struct ProcessNamingTests {
    private static let claude = "/Users/x/.local/share/claude/versions/2.1.337"
    private static let helper = "/Applications/Browsy.app/Contents/Frameworks/Browsy Framework.framework/Versions/1.0/Helpers/Browsy Helper (Renderer).app/Contents/MacOS/Browsy Helper (Renderer)"
    private static let appex = "/Applications/Tunnel.app/Contents/PlugIns/PacketTunnelProvider.appex/Contents/MacOS/PacketTunnelProvider"

    @Test func claudeCodeIsNamedAfterItsWorkingFolderWithTheClaudeLogo() {
        for scope in [ProcessNaming.Scope.app, .process] {
            let display = ProcessNaming.display(path: Self.claude, processName: "2.1.337", cwd: "/Users/x/Projects/Overhead", scope: scope)
            #expect(display.name == "Claude Code \u{00B7} Overhead")
            #expect(display.icon == .logo(ProviderLogo(.claude).assetName, template: false))
        }
    }

    @Test func claudeCodeWithoutAReadableFolderIsJustClaudeCode() {
        #expect(ProcessNaming.display(path: Self.claude, processName: "2.1.337", cwd: nil, scope: .app).name == "Claude Code")
        #expect(ProcessNaming.display(path: Self.claude, processName: "2.1.337", cwd: "/", scope: .app).name == "Claude Code")
        // A Homebrew or npm-linked binary named claude counts too.
        #expect(ProcessNaming.display(path: "/opt/homebrew/bin/claude", processName: "claude", cwd: "/tmp/w", scope: .app).name
            == "Claude Code \u{00B7} w")
    }

    @Test func codexIsNamedAfterItsFolderWithTheOpenAILogo() {
        let path = "/opt/homebrew/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex"
        let display = ProcessNaming.display(path: path, processName: "codex", cwd: "/Users/x/Projects/Atlas/", scope: .app)
        #expect(display.name == "Codex \u{00B7} Atlas")
        #expect(display.icon == .logo(ProviderLogo(.codex).assetName, template: true))
    }

    @Test func ompAndOpenCodeAreNamedAfterTheirFolderWithTheirMarks() {
        let omp = ProcessNaming.display(path: "/Users/x/.bun/bin/omp", processName: "omp", cwd: "/Users/x/Projects/Atlas", scope: .app)
        #expect(omp.name == "omp \u{00B7} Atlas")
        #expect(omp.icon == .logo(ProviderLogo(.omp).assetName, template: ProviderLogo(.omp).tint == .label))
        let opencode = ProcessNaming.display(path: "/opt/homebrew/bin/opencode", processName: "opencode", cwd: nil, scope: .process)
        #expect(opencode.name == "OpenCode")
        #expect(opencode.icon == .logo(ProviderLogo(.opencode).assetName, template: ProviderLogo(.opencode).tint == .label))
    }

    @Test func theFolderIsReadForEveryAgentNamedAfterIt() {
        for path in ["/Users/x/.local/share/claude/versions/2.1.337", "/opt/homebrew/bin/claude", "/usr/local/bin/codex",
                     "/Users/x/.bun/bin/omp", "/opt/homebrew/bin/opencode"] {
            #expect(ProcessLookup.needsFolder(path), "\(path)")
        }
        #expect(!ProcessLookup.needsFolder("/usr/bin/ssh"))
    }

    @Test func aNestedHelperTakesItsOutermostAppsNameAndIconInTheAppScope() {
        let display = ProcessNaming.display(path: Self.helper, processName: "Browsy Helper (Renderer)", cwd: "/", scope: .app)
        #expect(display.name == "Browsy")
        #expect(display.icon == .bundle("/Applications/Browsy.app"))
    }

    @Test func aHelperKeepsItsOwnNameButTheAppsIconInTheProcessScope() {
        let display = ProcessNaming.display(path: Self.helper, processName: "Browsy Helper (Renderer)", cwd: "/", scope: .process)
        #expect(display.name == "Browsy Helper (Renderer)")
        #expect(display.icon == .bundle("/Applications/Browsy.app"))
    }

    @Test func anExtensionIsNamedAfterTheAppThatCarriesIt() {
        let display = ProcessNaming.display(path: Self.appex, processName: "PacketTunnelPro", cwd: nil, scope: .app)
        #expect(display.name == "Tunnel extension")
        #expect(display.icon == .bundle("/Applications/Tunnel.app"))
        // A stray extension outside any app keeps its own name.
        let stray = ProcessNaming.display(path: "/Library/X/Filter.appex/Contents/MacOS/Filter", processName: "Filter", cwd: nil, scope: .app)
        #expect(stray.name == "Filter")
        #expect(stray.icon == .bundle("/Library/X/Filter.appex"))
    }

    @Test func aPlainCommandLineToolShowsItsFullNameWithATerminal() {
        let display = ProcessNaming.display(path: "/usr/local/bin/some-long-tool-name", processName: "some-long-tool-", cwd: "/tmp", scope: .app)
        #expect(display.name == "some-long-tool-name")
        #expect(display.icon == .terminal)
        #expect(ProcessNaming.display(path: "/bin/zsh", processName: "zsh", cwd: nil, scope: .process).name == "zsh")
    }

    @Test func anUnreadablePathFallsBackToTheProcessName() {
        let display = ProcessNaming.display(path: nil, processName: "mailer", cwd: nil, scope: .app)
        #expect(display.name == "mailer")
        #expect(display.icon == .terminal)
    }

    @Test func bundleLookupFindsTheOutermostAppAndTheExtension() {
        #expect(ProcessNaming.outerApp(in: Self.helper) == "/Applications/Browsy.app")
        #expect(ProcessNaming.appex(in: Self.appex) == "/Applications/Tunnel.app/Contents/PlugIns/PacketTunnelProvider.appex")
        #expect(ProcessNaming.outerApp(in: "/usr/bin/curl") == nil)
    }
}

/// The libproc readers behind the live lookup, on this test process and a pid that is gone.
struct ProcessLookupTests {
    @Test func readsThisProcessesPathNameAndWorkingFolder() {
        let pid = getpid()
        let executable = ProcessInfo.processInfo.arguments[0]
        #expect(ProcessLookup.path(of: pid).map { ($0 as NSString).lastPathComponent } == (executable as NSString).lastPathComponent)
        #expect(ProcessLookup.name(of: pid)?.isEmpty == false)
        let cwd = FileManager.default.currentDirectoryPath
        #expect(ProcessLookup.workingDirectory(of: pid).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            == URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path)
    }

    @Test func aGonePidReadsNothing() {
        #expect(ProcessLookup.path(of: 99_999_999) == nil)
        #expect(ProcessLookup.name(of: 99_999_999) == nil)
        #expect(ProcessLookup.workingDirectory(of: 99_999_999) == nil)
    }

    @Test func theLiveDisplayOfAGonePidIsItsGivenName() {
        #expect(ProcessLookup.display(pid: 99_999_999, name: "ghost", scope: .process) == ProcessDisplay(name: "ghost", icon: .terminal))
    }
}
