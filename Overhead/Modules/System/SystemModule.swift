import AppKit
import Foundation
import Observation
import SwiftUI

/// The system module: CPU and memory on Home, every readable group in the System tab,
/// and an alert in the notch when something is wrong. One sampler runs only as far as what is
/// on screen needs (docs/modules.md, "Visibility").
@MainActor
@Observable
final class SystemModule: NotchModule {
    let id = "system"

    /// The latest readings; the views observe it.
    private(set) var snapshot = StatsSnapshot()
    /// The tile whose detail is open in the System tab. Reset whenever the tab is not shown.
    var detail: SystemDetail? {
        didSet { if detail != oldValue { visibilityOrDetailChanged() } }
    }
    /// What is on screen, for the views (stale data, loading).
    private(set) var visibility: ModuleVisibility = .hidden
    /// The detail graphs' range: nil is the live two minutes, else a stored range.
    var range: HistoryRange? {
        didSet { if range != oldValue { refreshRange(force: true) } }
    }
    /// The stored range's columns, refreshed once per bucket while a detail shows them.
    private(set) var rangeColumns: [HistorySeries: [Double?]] = [:]

    @ObservationIgnored private let sampler: StatsSampler
    @ObservationIgnored private let runsSampler: Bool
    @ObservationIgnored private var context: ModuleContext?
    @ObservationIgnored private var rules = AlertRules()
    @ObservationIgnored private var batteryPeeks = BatteryPeeks()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var publishedShoulder: ShoulderContent?
    @ObservationIgnored private var restored = false
    @ObservationIgnored private var rangeRefreshedAt: TimeInterval?
    @ObservationIgnored private var rangeTask: Task<Void, Never>?
    /// Not in use (no tab, no widget, every notice off): no sampling.
    private(set) var isPaused = false
    /// The next snapshot after resuming is a silent baseline.
    @ObservationIgnored private var takesBaseline = false
    /// Alerts raised by the baseline: shown, never announced, until they clear.
    @ObservationIgnored private var silentAlerts: Set<SystemAlert> = []
    @ObservationIgnored private var settingsObservation: SettingsObservation?
    /// While Not in use: the hidden-cadence loop that only feeds the stored ranges.
    @ObservationIgnored private var recorder: Task<Void, Never>?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    static let alertNotice = Notice(id: "system.alert", title: "Alerts in the shoulders", defaultOn: true, kind: .live)
    static let alertPeekNotice = Notice(id: "system.alert.peek", title: "Peek when a CPU, memory or heat alert starts",
                                        defaultOn: true, kind: .peek)
    static let batteryNotice = Notice(id: "system.battery", title: "Peek when the battery runs low",
                                      defaultOn: true, kind: .peek)
    var notices: [Notice] { [Self.alertNotice, Self.alertPeekNotice, Self.batteryNotice] }

    /// Minutes of high CPU before the alert; in Settings.
    static let cpuAlertMinutesKey = "system.cpuAlertMinutes"
    static let cpuAlertChoices = [2, 3, 5, 10]
    var cpuAlertMinutes: Int {
        get { context?.settings.int(Self.cpuAlertMinutesKey) ?? Int(AlertRules.defaultCPURaiseAfter / 60) }
        set { context?.settings.set(Self.cpuAlertMinutesKey, .int(newValue)) }
    }

    convenience init() {
        self.init(readers: .live(), runsSampler: true, store: HistoryStore(url: HistoryStore.defaultURL()))
    }

    /// `runsSampler: false` leaves the timing to the caller (tests feed `apply`).
    init(readers: SystemReaders, runsSampler: Bool, store: HistoryStore? = nil) {
        sampler = StatsSampler(readers: readers, store: store)
        self.runsSampler = runsSampler
    }

    /// What the detail graphs draw: the live window or the chosen stored range.
    var graphData: GraphData {
        guard let range else { return .live(snapshot) }
        return GraphData.stored(rangeColumns, range: range)
    }

    func attach(_ context: ModuleContext) {
        self.context = context
        rules.cpuRaiseAfter = TimeInterval(cpuAlertMinutes * 60)
        settingsObservation = context.settings.observe { [weak self] _ in
            guard let self else { return }
            self.rules.cpuRaiseAfter = TimeInterval(self.cpuAlertMinutes * 60)
        }
        if runsSampler, terminationObserver == nil {
            // A quit writes what the batch has not (up to five minutes were lost).
            let sampler = sampler
            terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { _ in Self.flush(sampler) }
        }
        restartLoop()
    }

    /// Whether the sampler loop runs.
    var isSampling: Bool { loop != nil }
    /// Whether the record-only loop runs (Not in use).
    var isRecordingHistory: Bool { recorder != nil }

    /// Waits up to two seconds for the sampler to write the stored ranges. The quit
    /// notification is the last chance and returns before the process ends, so it blocks; the
    /// write runs on the sampler's and the store's actors, never on the main actor.
    nonisolated static func flush(_ sampler: StatsSampler) {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await sampler.persistNow()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    /// Stops both loops (tests).
    func stopLoops() {
        loop?.cancel()
        loop = nil
        recorder?.cancel()
        recorder = nil
    }

    /// Not in use: sampling stops and the alert goes. Resuming samples again; the first
    /// snapshot is a silent baseline, so what is already wrong shows without a peek.
    func usageChanged(_ inUse: Bool) {
        guard inUse == isPaused else { return }
        isPaused = !inUse
        if isPaused {
            loop?.cancel()
            loop = nil
            startRecorder()
            rangeTask?.cancel()
            rules = AlertRules()
            rules.cpuRaiseAfter = TimeInterval(cpuAlertMinutes * 60)
            silentAlerts = []
            if publishedShoulder != nil {
                publishedShoulder = nil
                context?.changed()
            }
        } else {
            takesBaseline = true
            restartLoop()
        }
    }

    var settingsContent: AnyView? { AnyView(SystemSettingsView(module: self)) }

    func visibilityChanged(_ visibility: ModuleVisibility) {
        self.visibility = visibility
        if visibility != .full { detail = nil }
        visibilityOrDetailChanged()
    }

    // MARK: Sampling

    private func visibilityOrDetailChanged() {
        restartLoop()
    }

    /// Not in use: sampling for the screen stops, but the stored ranges keep recording at the
    /// hidden cadence (about 0.2 ms of CPU per second), so the 1 h and 24 h graphs have a gap
    /// only for the time the app was not running. Nothing is published or alerted.
    private func startRecorder() {
        recorder?.cancel()
        recorder = nil
        guard runsSampler, let context else { return }
        let sampler = sampler
        let restore = !restored
        restored = true
        let interval = SamplingPlan.tick(for: .hidden)
        recorder = Task {
            if restore { await sampler.restoreHistory(visibility: .hidden) }
            await sampler.show(.hidden, detail: nil)
            while !Task.isCancelled {
                _ = await sampler.tick(at: context.now())
                await sampler.persistIfDue()
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval * SamplingPlan.tolerance))
            }
        }
    }

    /// One loop at the cadence of the current visibility; restarted on every change so a faster
    /// cadence starts at once.
    private func restartLoop() {
        loop?.cancel()
        loop = nil
        if isPaused {
            if recorder == nil { startRecorder() }
            return
        }
        recorder?.cancel()
        recorder = nil
        guard runsSampler, let context else { return }
        let sampler = sampler
        let visibility = visibility
        let detail = detail
        let interval = SamplingPlan.tick(for: visibility)
        let restore = !restored
        restored = true
        loop = Task { [weak self] in
            // The stored ranges load once, on the sampler's and the store's actors.
            if restore { await sampler.restoreHistory(visibility: visibility) }
            while !Task.isCancelled {
                // Every pass: a record-only loop cancelled just before may still set its own.
                await sampler.show(visibility, detail: detail)
                let snapshot = await sampler.tick(at: context.now())
                guard !Task.isCancelled, let self, !self.isPaused else { return }
                self.apply(snapshot)
                self.refreshRange(force: false)
                // Batched: writes at most once per StatsSampler.saveInterval, off the main actor.
                await sampler.persistIfDue()
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval * SamplingPlan.tolerance))
            }
        }
    }

    /// Pulls the stored range's columns when a range is shown: at once on a switch, then once
    /// per bucket, so a 24 h graph is not rebuilt every second.
    private func refreshRange(force: Bool) {
        guard let range, visibility == .full, detail != nil, let context else { return }
        let now = context.now()
        if !force, let last = rangeRefreshedAt, now - last < range.bucketSeconds { return }
        rangeRefreshedAt = now
        let sampler = sampler
        rangeTask?.cancel()
        rangeTask = Task { [weak self] in
            let columns = await sampler.columns(range)
            guard !Task.isCancelled, let self, self.range == range else { return }
            self.rangeColumns = columns
        }
    }

    /// Takes one sampler snapshot: publishes it to the views and runs the alert rules.
    func apply(_ snapshot: StatsSnapshot) {
        guard !isPaused else { return }
        self.snapshot = snapshot
        let baseline = takesBaseline
        takesBaseline = false
        let wasLive = !rules.active.isEmpty
        let raised = rules.update(AlertInputs(snapshot), at: snapshot.time)
        silentAlerts.formIntersection(rules.active)
        if baseline { silentAlerts.formUnion(raised) }
        // The shell peeks an urgent item when it first appears, with the item's own peek; an
        // alert raised while another is already live peeks on its own, once. The battery never
        // peeks on being raised: it peeks at fixed levels only (BatteryPeeks). Nothing peeks
        // for the baseline after resuming.
        let ownPeeks = (wasLive ? raised : Array(raised.dropLast())).filter { $0 != .battery && !baseline }
        if BatteryPeeks.resets(snapshot.battery) { context?.withdrawPeek("system.battery") }
        if let level = batteryPeeks.update(snapshot.battery), !baseline {
            var item = SystemAlertPresenter.peek(for: .battery, snapshot, cpuMinutes: cpuAlertMinutes)
            item.text = BatteryPeeks.text(for: level)
            item.key = "system.battery"
            item.notice = Self.batteryNotice.id
            context?.peek(item)
        }
        for alert in ownPeeks {
            var item = SystemAlertPresenter.peek(for: alert, snapshot, cpuMinutes: cpuAlertMinutes)
            item.key = "system.\(alert)"
            item.notice = Self.alertPeekNotice.id
            context?.peek(item)
        }
        let shoulder = primaryAlert.map { SystemAlertPresenter.shoulder(for: $0, snapshot) }
        if shoulder != publishedShoulder {
            publishedShoulder = shoulder
            context?.changed()
        }
    }

    // MARK: Live items

    /// The alert the notch shows: the last one raised.
    private var primaryAlert: SystemAlert? { rules.active.last }

    var liveItems: [LiveItem] {
        guard let alert = primaryAlert else { return [] }
        return [LiveItem(
            feature: LiveFeature(kind: .systemAlert),
            shoulder: SystemAlertPresenter.shoulder(for: alert, snapshot),
            peek: SystemAlertPresenter.peek(for: alert, snapshot, cpuMinutes: cpuAlertMinutes,
                                            notice: Self.alertPeekNotice.id),
            announces: alert != .battery && !silentAlerts.contains(alert),
            notice: Self.alertNotice.id
        )]
    }

    // MARK: Section and widget

    var section: ModuleSection? {
        ModuleSection(id: .system, title: "System", symbol: "cpu", size: SystemBody.section) {
            AnyView(SystemTab(module: self))
        }
    }

    /// Two narrow tiles, CPU and memory.
    var widgets: [ModuleWidget] {
        [ModuleWidget(id: "system", title: "CPU and Memory", width: SystemHomeWidget.width) {
            AnyView(SystemHomeWidget(module: self))
        }]
    }

    /// Seconds between snapshots now: graphs slide over this, staleness is judged by it.
    var sampleInterval: TimeInterval { SamplingPlan.tick(for: visibility) }

    /// Seconds since the last snapshot, on the shell clock; nil before the first one.
    var dataAge: TimeInterval? {
        guard let context, snapshot.time > 0 || snapshot.cpu != nil else { return nil }
        return context.now() - snapshot.time
    }

    /// The error state's one action: sample again now.
    func retry() {
        restartLoop()
    }
}

/// What an alert shows in the shoulder and its peek.
enum SystemAlertPresenter {
    static func isCritical(_ alert: SystemAlert, _ snapshot: StatsSnapshot) -> Bool {
        switch alert {
        case .cpu: false
        case .memory: snapshot.memory?.pressure == .critical
        case .thermal: snapshot.thermal == .critical
        case .battery: (snapshot.battery?.percent ?? 100) < 10
        }
    }

    static func tint(_ alert: SystemAlert, _ snapshot: StatsSnapshot) -> Color {
        isCritical(alert, snapshot) ? .red : .orange
    }

    static func shoulder(for alert: SystemAlert, _ snapshot: StatsSnapshot) -> ShoulderContent {
        let value: String?
        let symbol: String
        switch alert {
        case .cpu:
            symbol = "cpu"
            value = snapshot.cpu.map { Format.percent($0.total) }
        case .memory:
            symbol = "memorychip"
            value = snapshot.memory.map { Format.percent($0.usedFraction) }
        case .thermal:
            symbol = "thermometer.high"
            value = snapshot.sensors?.soc.map(Format.celsius)
        case .battery:
            symbol = "battery.25percent"
            value = snapshot.battery.map { "\($0.percent)%" }
        }
        return ShoulderContent(
            lead: .symbol(symbol),
            trail: value.map { .value($0) },
            tint: tint(alert, snapshot),
            alertDot: true,
            oneSided: true
        )
    }

    static func peek(for alert: SystemAlert, _ snapshot: StatsSnapshot, cpuMinutes: Int = 3,
                     notice: String? = nil) -> PeekItem {
        let text: String
        switch alert {
        case .cpu:
            text = "CPU above 85% for \(cpuMinutes) minutes"
        case .memory:
            text = snapshot.memory?.pressure == .critical ? "Memory pressure is critical" : "Memory pressure is high"
        case .thermal:
            text = snapshot.thermal == .critical ? "Mac is critically hot" : "Mac is running hot"
        case .battery:
            text = snapshot.battery.map { "Battery at \($0.percent)%" } ?? "Battery low"
        }
        return PeekItem(key: "live.systemAlert", text: text, symbol: "exclamationmark.triangle.fill", tint: tint(alert, snapshot),
                        notice: notice)
    }
}

/// Number formats for every system figure: tabular-friendly and short.
enum Format {
    static func percent(_ share: Double) -> String {
        "\(Int((min(max(share, 0), 9.99) * 100).rounded()))%"
    }

    static func celsius(_ value: Double) -> String { "\(Int(value.rounded()))°" }

    /// "1.2 MB/s"; bytes per second with one decimal above 10 KB.
    static func rate(_ bytesPerSecond: Double) -> String { bytes(bytesPerSecond) + "/s" }

    static func bytes(_ count: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = max(count, 0)
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        if unit == 0 { return "\(Int(value)) B" }
        return value < 10 ? String(format: "%.1f %@", value, units[unit]) : "\(Int(value.rounded())) \(units[unit])"
    }

    static func bytes(_ count: UInt64) -> String { bytes(Double(count)) }

    /// A covered span: "12 min", "3 h", "3 h 20 min".
    static func span(minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }

    /// A rate short enough for a tile line: "1.8M", "512K", "300B", "0" (per second implied).
    static func compactRate(_ bytesPerSecond: Double) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var value = max(bytesPerSecond, 0)
        guard value >= 1 else { return "0" }
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        if unit == 0 { return "\(Int(value))B" }
        return value < 10 ? String(format: "%.1f%@", value, units[unit]) : "\(Int(value.rounded()))\(units[unit])"
    }

    static func duration(minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60):" + String(format: "%02d", minutes % 60) : "\(minutes) min"
    }

    static func uptime(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        let days = minutes / 1440
        let hours = minutes % 1440 / 60
        if days > 0 { return "\(days)d \(hours)h" }
        return "\(hours)h \(minutes % 60)m"
    }
}
