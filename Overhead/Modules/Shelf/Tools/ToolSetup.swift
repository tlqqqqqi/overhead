import Foundation
import Observation

/// The Shelf's offer to fetch yt-dlp and ffmpeg when a download, transcript or conversion
/// needs them and neither Overhead's bin folder nor Homebrew has them: offered, downloading
/// (with progress), failed (with why; nothing placed) or hidden. A finished install runs the
/// actions that were waiting for the tools.
@MainActor
@Observable
final class ToolSetup {
    enum Phase: Equatable {
        case hidden
        case offered
        case downloading(Double)
        case failed(String)
    }

    typealias Install = @Sendable ([ToolBuild], _ progress: @escaping @Sendable (Double) -> Void) async throws -> Void

    private(set) var phase: Phase = .hidden
    /// What asked for the tools; it words the offer.
    private(set) var need: ToolNeed = .download
    /// The builds the offer fetches.
    private(set) var builds: [ToolBuild] = []

    @ObservationIgnored private let manifest: ToolManifest?
    @ObservationIgnored private let missing: (ToolNeed) -> [String]
    @ObservationIgnored private let install: Install
    @ObservationIgnored private var retries: [@MainActor () -> Void] = []
    /// The running install, awaited by tests.
    @ObservationIgnored private(set) var running: Task<Void, Never>?
    /// Told whenever the offer changes, so the shell redraws and resizes.
    @ObservationIgnored var changed: @MainActor () -> Void = {}

    init(manifest: ToolManifest?, missing: @escaping (ToolNeed) -> [String], install: @escaping Install) {
        self.manifest = manifest
        self.missing = missing
        self.install = install
    }

    /// The app's: the bundled manifest, the real folders, Application Support/Overhead/bin.
    static func system() -> ToolSetup {
        let bin = URL(fileURLWithPath: ToolLocator.appBinFolder, isDirectory: true)
        return ToolSetup(manifest: .bundled(), missing: { ToolNeed.missing(for: $0) }) { builds, progress in
            try await ToolInstaller(bin: bin).install(builds, progress: progress)
        }
    }

    /// Offers nothing: for tests that do not exercise the tools.
    static func none() -> ToolSetup {
        ToolSetup(manifest: nil, missing: { _ in [] }) { _, _ in }
    }

    var isShown: Bool { phase != .hidden }

    /// The builds `need` would fetch now: empty when nothing is missing or the manifest does
    /// not list every missing tool.
    func missingBuilds(for need: ToolNeed) -> [ToolBuild] {
        let names = missing(need)
        let builds = manifest?.builds(named: names) ?? []
        return builds.count == names.count ? builds : []
    }

    /// Shows the offer when `need` lacks tools; `retry` runs once they are installed (dropped
    /// on "Not now"). False when there is nothing to offer, so the caller's own message stands.
    @discardableResult
    func offer(_ need: ToolNeed, retry: (@MainActor () -> Void)? = nil) -> Bool {
        if case .downloading = phase {
            if let retry { retries.append(retry) }
            return true
        }
        let wanted = missingBuilds(for: need)
        guard !wanted.isEmpty else { return false }
        let names = Set(builds.map(\.name)).union(wanted.map(\.name))
        builds = manifest?.tools.filter { names.contains($0.name) } ?? wanted
        self.need = builds.contains { $0.name == "yt-dlp" } ? .download : need
        if let retry { retries.append(retry) }
        phase = .offered
        changed()
        return true
    }

    /// "Download" (or "Try again" after a failure).
    func accept() {
        switch phase {
        case .offered, .failed: break
        default: return
        }
        phase = .downloading(0)
        changed()
        let builds = builds
        let install = install
        let main: @Sendable (@escaping @MainActor () -> Void) -> Void = { work in
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
        running = Task { [weak self] in
            let result: Result<Void, any Error>
            do {
                try await install(builds) { fraction in main { self?.progressed(fraction) } }
                result = .success(())
            } catch {
                result = .failure(error)
            }
            self?.ended(result)
        }
    }

    /// "Not now": the offer goes and the waiting actions are forgotten.
    func decline() {
        guard phase != .hidden else { return }
        if case .downloading = phase { return }
        reset()
        changed()
    }

    private func progressed(_ fraction: Double) {
        guard case let .downloading(shown) = phase, (fraction * 100).rounded() != (shown * 100).rounded() else { return }
        phase = .downloading(fraction)
        changed()
    }

    private func ended(_ result: Result<Void, any Error>) {
        running = nil
        switch result {
        case .success:
            let waiting = retries
            reset()
            changed()
            for retry in waiting { retry() }
        case let .failure(error):
            phase = .failed((error as? ToolInstallError)?.message ?? "Couldn't download the tools; nothing was installed")
            changed()
        }
    }

    private func reset() {
        phase = .hidden
        builds = []
        retries = []
    }

    // MARK: Wording

    /// The download size in whole megabytes, at least 1.
    var megabytes: Int {
        max(Int((Double(builds.reduce(0) { $0 + $1.size }) / 1_000_000).rounded()), 1)
    }

    /// "yt-dlp", "ffmpeg" or "yt-dlp and ffmpeg": ffprobe is part of ffmpeg to the reader, and
    /// deno (yt-dlp's JavaScript runtime for YouTube) part of yt-dlp; their sizes still count.
    var toolNames: [String] {
        var names: [String] = []
        if builds.contains(where: { $0.name == "yt-dlp" }) { names.append("yt-dlp") }
        if builds.contains(where: { $0.name == "ffmpeg" || $0.name == "ffprobe" }) { names.append("ffmpeg") }
        return names
    }

    /// "Downloads need two free tools, yt-dlp and ffmpeg (about 95 MB). Download them?"
    var offerText: String {
        let names = toolNames
        let size = "about \(megabytes) MB"
        let subject = need == .download ? "Downloads need" : "Converting video and audio needs"
        if names.count == 2 {
            return "\(subject) two free tools, \(names[0]) and \(names[1]) (\(size)). Download them?"
        }
        return "\(subject) a free tool, \(names.first ?? "ffmpeg") (\(size)). Download it?"
    }

    /// "Downloading yt-dlp and ffmpeg"
    var progressText: String {
        "Downloading \(toolNames.joined(separator: " and "))"
    }
}
