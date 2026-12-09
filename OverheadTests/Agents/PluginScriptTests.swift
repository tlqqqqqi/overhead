import Foundation
import Testing

/// Runs the omp and OpenCode plugins' own node tests, so the project's one test command covers
/// them, and checks that both plugins ship in the app (plain .js: Xcode copies .js to Resources,
/// while a .ts would be typed as source and left out).
struct PluginScriptTests {
    /// Node 22.18+ strips TypeScript types itself; the usual install places come first.
    static let node: String? = {
        let fixed = ["/opt/homebrew/bin/node", "/usr/local/bin/node"]
        let fromPath = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map { "\($0)/node" }
        return (fixed + fromPath).first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    private static let testsFolder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Plugins")

    private static let sourceExtension = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Overhead/Modules/Agents/Resources/overhead-omp.js").path

    /// Connect copies the plugins out of the app bundle, so both must ship in Resources.
    @Test(arguments: ["overhead-omp", "overhead-opencode"])
    func thePluginShipsInTheApp(name: String) {
        #expect(Bundle.main.path(forResource: name, ofType: "js") != nil, "\(name).js is not in the app bundle")
    }

    @Test(.enabled(if: node != nil, "node is not installed (looked in /opt/homebrew/bin, /usr/local/bin and PATH)"))
    func theOmpExtensionPassesItsNodeTests() async throws {
        let node = try #require(Self.node)
        let tested = Bundle.main.path(forResource: "overhead-omp", ofType: "js") ?? Self.sourceExtension
        let run = try await Self.runNode(
            node,
            test: Self.testsFolder.appendingPathComponent("overhead-omp.test.ts").path,
            environment: ["OVERHEAD_OMP_EXTENSION": tested]
        )
        #expect(run.status == 0, "node --test failed:\n\(run.output)")
    }

    @Test(.enabled(if: node != nil, "node is not installed (looked in /opt/homebrew/bin, /usr/local/bin and PATH)"))
    func theOpenCodePluginPassesItsNodeTests() async throws {
        let node = try #require(Self.node)
        let run = try await Self.runNode(
            node,
            test: Self.testsFolder.appendingPathComponent("overhead-opencode.test.ts").path,
            environment: [:]
        )
        #expect(run.status == 0, "node --test failed:\n\(run.output)")
    }

    /// Runs `node --test <file>` and waits for it, at most two minutes.
    private static func runNode(_ node: String, test file: String, environment: [String: String]) async throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = ["--test", "--test-reporter=spec", file]
        process.environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": NSTemporaryDirectory(),
            "NO_COLOR": "1",
        ].merging(environment) { _, new in new }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        // Drain while it runs, so a full pipe never stalls node.
        let collected = Task.detached { output.fileHandleForReading.readDataToEndOfFile() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (exited: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in exited.resume() }
                do {
                    try process.run()
                } catch {
                    exited.resume(throwing: error)
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
                    if process.isRunning { process.terminate() }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        let data = await collected.value
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
