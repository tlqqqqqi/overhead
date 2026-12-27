import AppKit
import Observation

/// Finds newer releases and, on a click, installs one: once a day by itself (a switch in
/// Settings) and on "Check for updates". A found update stays offered, also over a relaunch,
/// until it is installed. A restart waits for work in progress.
@MainActor
@Observable
final class Updater {
    enum Phase: Equatable {
        case idle, checking, upToDate, available
        /// A newer release exists, but it needs this macOS or later.
        case needsMacOS(String)
        /// 0...1.
        case downloading(Double)
        /// Checked and ready; the line says what the restart waits for.
        case waiting(String)
        case restarting
        case failed(String)
    }

    /// Everything outside the rules: the network, the disk, the clock and the app.
    struct Services {
        var latest: @MainActor () async throws -> Data
        var prepare: @MainActor (UpdateRelease, _ progress: @escaping @Sendable (Double) -> Void) async throws -> PreparedUpdate
        /// Starts the helper that waits for the app to quit.
        var swap: @MainActor (PreparedUpdate) throws -> Void
        var discard: @MainActor (PreparedUpdate) -> Void
        var takeFailedVersion: @MainActor () -> String?
        var canInstall: @MainActor () -> Bool
        /// Why the app should not restart now; nil when it may.
        var busy: @MainActor () -> String?
        var openReleasePage: @MainActor () -> Void
        var quit: @MainActor () -> Void
        /// The app quits now, and the new copy starts.
        var beforeRestart: @MainActor () -> Void = {}
        var now: @MainActor () -> Date
        var after: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void
    }

    static let interval: TimeInterval = 24 * 3600
    static let checksDailyKey = "updates.checksDaily"
    private static let lastCheckKey = "updates.lastCheck"
    private static let foundKey = "updates.found"

    let current: AppVersion
    private(set) var phase = Phase.idle
    /// The newer release on offer.
    private(set) var release: UpdateRelease?

    @ObservationIgnored private let system: AppVersion
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let backend: SettingsBackend
    @ObservationIgnored private let services: Services
    /// Update was clicked during a check: it starts when the check ends.
    @ObservationIgnored private var installsAfterCheck = false
    @ObservationIgnored private var prepared: PreparedUpdate?

    init(current: AppVersion, system: AppVersion, settings: SettingsStore, backend: SettingsBackend, services: Services) {
        self.current = current
        self.system = system
        self.settings = settings
        self.backend = backend
        self.services = services
        if let data = backend.data(forKey: Self.foundKey), let found = try? UpdateRelease.decode(data), offers(found) {
            release = found
            phase = .available
        }
        if let version = services.takeFailedVersion() { phase = .failed(UpdateError.didNotStart(version).message) }
    }

    var checksDaily: Bool {
        get { settings.bool(Self.checksDailyKey) ?? true }
        set { settings.set(Self.checksDailyKey, .bool(newValue)) }
    }

    /// An update is being downloaded or waits to restart: neither a check nor a click starts over.
    var isInstalling: Bool {
        switch phase {
        case .downloading, .waiting, .restarting: true
        default: false
        }
    }

    /// False for a copy that has to be replaced by hand: the button then opens the release page.
    var canInstall: Bool { services.canInstall() }

    private func offers(_ release: UpdateRelease) -> Bool {
        release.version > current && release.minimumSystemVersion <= system
    }

    // MARK: Checking

    /// Looks every hour whether a day has passed: a Mac that slept or was offline catches up.
    func startDailyChecks() {
        Task { await checkIfDue() }
        services.after(3600) { [weak self] in self?.startDailyChecks() }
    }

    func checkIfDue() async {
        let now = services.now()
        if let last = backend.object(forKey: Self.lastCheckKey) as? Date, last <= now,
           now.timeIntervalSince(last) < Self.interval { return }
        guard checksDaily else { return }
        await check(quietly: true)
    }

    /// `quietly`: a failure changes nothing on screen.
    func check(quietly: Bool = false) async {
        guard !isInstalling, phase != .checking else { return }
        let before = phase
        phase = .checking
        do {
            phase = try await readLatest()
        } catch {
            // An update already found is still worth more than the news that this check failed.
            phase = quietly ? before : release == nil ? .failed(UpdateError.check.message) : .available
        }
        if installsAfterCheck {
            installsAfterCheck = false
            await install()
        }
    }

    /// Reads the newest release, remembers it when it is on offer, and says where that leaves us.
    private func readLatest() async throws -> Phase {
        let data = try await services.latest()
        let found = try UpdateRelease.decode(data)
        backend.set(services.now(), forKey: Self.lastCheckKey)
        release = offers(found) ? found : nil
        backend.set(release == nil ? nil : data, forKey: Self.foundKey)
        if release != nil { return .available }
        return found.version > current ? .needsMacOS(found.minimumSystemVersion.text) : .upToDate
    }

    // MARK: Installing

    /// The Update button. It reads the newest release again first: the one on offer may be days
    /// old, withdrawn or replaced meanwhile.
    func install() async {
        guard release != nil, !isInstalling else { return }
        if phase == .checking {
            installsAfterCheck = true
            return
        }
        guard services.canInstall() else {
            services.openReleasePage()
            return
        }
        phase = .downloading(0)
        if let now = try? await readLatest(), now != .available {
            phase = now
            return
        }
        guard let release else { return }
        do {
            let update = try await services.prepare(release) { [weak self] fraction in
                Task { @MainActor in self?.downloaded(fraction) }
            }
            prepared = update
            restart(into: update)
        } catch {
            phase = .failed((error as? UpdateError ?? .download).message)
        }
    }

    /// The app quits: for the update, or before the restart it waited for, and then the staged
    /// copy goes too.
    func willQuit() {
        if phase == .restarting { services.beforeRestart() }
        if case .waiting = phase, let prepared { services.discard(prepared) }
    }

    func openReleasePage() { services.openReleasePage() }

    private func downloaded(_ fraction: Double) {
        if case .downloading(let shown) = phase, fraction > shown { phase = .downloading(fraction) }
    }

    /// Restarts now, or looks again every two seconds while something is under way.
    private func restart(into update: PreparedUpdate) {
        if let reason = services.busy() {
            phase = .waiting(reason)
            services.after(2) { [weak self] in self?.restart(into: update) }
            return
        }
        do {
            try services.swap(update)
            phase = .restarting
            services.quit()
            // Still here after the helper gave up: something kept the app from quitting.
            services.after(TimeInterval(UpdateSwap.patience + 5)) { [weak self] in
                guard let self, phase == .restarting else { return }
                _ = services.takeFailedVersion()
                phase = .failed(UpdateError.didNotQuit.message)
            }
        } catch {
            services.discard(update)
            phase = .failed((error as? UpdateError ?? .place).message)
        }
    }
}

// MARK: The app's own updater

extension Updater {
    /// Work a restart would cut off.
    static func busy(modules: [any NotchModule], keepAwake: KeepAwake? = nil) -> String? {
        // AppKit ignores a quit while a sheet or a modal dialog is open.
        if NSApplication.shared.modalWindow != nil || NSApplication.shared.windows.contains(where: { $0.attachedSheet != nil }) {
            return "Updates when you close the open dialog"
        }
        if keepAwake?.isHoldingClosedLid == true { return "Updates when you open the lid" }
        for module in modules {
            if let shelf = module as? ShelfModule {
                if shelf.downloads.cards.contains(where: { $0.isRunning || $0.isQueued }) { return "Updates when the download finishes" }
                if shelf.conversions.board.jobs.contains(where: { $0.isRunning || $0.isQueued }) { return "Updates when the conversion finishes" }
            }
            if let agents = module as? AgentsModule, !agents.sessions.approvals.isEmpty { return "Updates when you answer the agent" }
        }
        return nil
    }

    static func live(
        settings: SettingsStore, backend: SettingsBackend, modules: [any NotchModule],
        keepAwake: @escaping @MainActor () -> KeepAwake?
    ) -> Updater {
        let info = Bundle.main.infoDictionary
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let app = Bundle.main.bundleURL
        let requirement = UpdateInstaller.ownRequirement() ?? ""
        let installer = UpdateInstaller(app: app, bundleID: Bundle.main.bundleIdentifier ?? "", requirement: requirement)
        let swap = UpdateSwap(app: app, state: UpdateSwap.defaultState, requirement: requirement)
        return Updater(
            current: (info?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) ?? AppVersion("0.0")!,
            system: AppVersion("\(os.majorVersion).\(os.minorVersion)")!,
            settings: settings, backend: backend,
            services: Services(
                latest: fetchLatest,
                prepare: { release, progress in try await Task.detached { try await installer.prepare(release, progress: progress) }.value },
                swap: { try swap.start($0) },
                discard: { _ in installer.discard() },
                takeFailedVersion: { swap.takeFailedVersion() },
                canInstall: { installer.canReplaceApp },
                busy: { busy(modules: modules, keepAwake: keepAwake()) },
                openReleasePage: { NSWorkspace.shared.open(UpdateRelease.page) },
                quit: { NSApplication.shared.terminate(nil) },
                beforeRestart: { keepAwake()?.keepForUpdate() },
                now: { Date() },
                after: { delay, work in
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
                }
            )
        )
    }

    /// At launch: tells a waiting swap that this copy runs once it has for a few seconds, and
    /// begins the daily checks. A Debug build shares neither the app's id nor its releases.
    func launched() {
        guard Bundle.main.bundleIdentifier == "dev.overhead.Overhead" else { return }
        services.after(3) { [current] in
            UpdateSwap(app: Bundle.main.bundleURL, state: UpdateSwap.defaultState, requirement: "").reportStarted(current.text)
        }
        services.after(10) { [weak self] in self?.startDailyChecks() }
    }

    private static func fetchLatest() async throws -> Data {
        var request = URLRequest(url: UpdateRelease.latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Overhead", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1 << 20 else { throw UpdateError.check }
        return data
    }
}
