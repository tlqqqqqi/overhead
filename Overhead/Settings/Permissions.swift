import AppKit
import EventKit
import Foundation
import Observation
import ServiceManagement

// The Permissions page: every permission the code asks for, each
// checked passively. Opening or refreshing the page never prompts, never launches a target app
// and never reads a credential. Where macOS offers no passive check, the row shows the outcome
// the feature itself saw last ("Last seen"), or "Unknown".

/// Every permission Overhead's code asks for.
enum PermissionID: String, CaseIterable, Sendable {
    /// EventKit full access to events (CalendarSource).
    case calendars
    /// EventKit full access to reminders (CalendarSource).
    case reminders
    /// Focus reads ~/Library/DoNotDisturb/DB; Shelf's yt-dlp reads the browser's cookie database.
    case fullDiskAccess
    /// Level's active key tap (CGEvent.tapCreate, level.takeKeys, off by default).
    case accessibility
    /// Shelf's copied-link check (NSPasteboard.accessBehavior).
    case pasteFromOtherApps
    /// Music's osascript runs against Spotify.
    case automationSpotify
    /// Music's osascript runs against QuickTime Player.
    case automationQuickTime
    /// Shelf's Convert to PDF scripts each Office app it exports with (`OfficeExporter`).
    case automationWord
    case automationPowerPoint
    case automationExcel
    case automationPages
    case automationKeynote
    case automationNumbers
    /// yt-dlp reading the browser's "Safe Storage" Keychain item for its cookies (Shelf).
    case browserCookies
    /// SMAppService.mainApp, launch at login.
    case loginItems
}

/// What a row shows about one permission.
enum PermissionState: Equatable, Sendable {
    case granted
    case denied
    case notDetermined
    /// Login Items: registered, waiting for the user's OK in System Settings.
    case waitingForApproval
    /// Login Items: not registered (open at login is off).
    case off
    /// Login Items: the system cannot find this copy of the app.
    case unavailable
    /// Partly allowed, in the system's own words ("Add only", "Asks each time").
    case limited(String)
    /// No passive check: the feature's own last attempt.
    case lastSeen(allowed: Bool, at: Date)
    case unknown
    /// The check itself went wrong; the row offers Retry.
    case failed(String)

    func label(now: Date) -> String {
        switch self {
        case .granted: "Allowed"
        case .denied: "Not allowed"
        case .notDetermined: "Not asked yet"
        case .waitingForApproval: "Waiting for your OK"
        case .off: "Off"
        case .unavailable: "Unavailable"
        case .limited(let words): words
        case .lastSeen(let allowed, let at):
            "Last seen: \(allowed ? "allowed" : "denied") \(PermissionAge.text(since: at, now: now))"
        case .unknown: "Unknown"
        case .failed: "Check failed"
        }
    }

    var canRetry: Bool {
        if case .failed = self { return true }
        return false
    }

    enum Tone: Sendable { case good, bad, attention, neutral }

    var tone: Tone {
        switch self {
        case .granted: .good
        case .denied, .failed: .bad
        case .notDetermined, .waitingForApproval, .limited: .attention
        case .lastSeen(let allowed, _): allowed ? .good : .bad
        case .off, .unavailable, .unknown: .neutral
        }
    }
}

/// "3 min ago", short, for a Last seen row.
enum PermissionAge {
    static func text(since: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(since))
        switch seconds {
        case ..<60: return "just now"
        case ..<3_600: return "\(Int(seconds / 60)) min ago"
        case ..<86_400: return "\(Int(seconds / 3_600)) h ago"
        default:
            let days = Int(seconds / 86_400)
            return days == 1 ? "1 day ago" : "\(days) days ago"
        }
    }
}

/// Where a row's Open button goes.
enum PermissionPane: Equatable, Sendable {
    /// A Privacy & Security pane by its anchor. The anchors are those the installed System
    /// Settings extension (com.apple.settings.PrivacySecurity.extension, which allows the
    /// x-apple.systempreferences scheme) carries; Apple documents none of them.
    case privacy(String)
    /// Login Items, through `SMAppService.openSystemSettingsLoginItems()`.
    case loginItems

    var url: URL? {
        switch self {
        case .privacy(let anchor):
            URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(anchor)")
        case .loginItems: nil
        }
    }

    @MainActor static func openLive(_ pane: PermissionPane) {
        switch pane {
        case .privacy: if let url = pane.url { NSWorkspace.shared.open(url) }
        case .loginItems: SMAppService.openSystemSettingsLoginItems()
        }
    }
}

/// A row's fixed words: what the permission is, what it is for and how to fix it.
struct PermissionInfo: Sendable {
    enum Group: String, CaseIterable, Sendable {
        case privacy = "Privacy & Security"
        case automation = "Automation"
        case other = "Keychain and Login Items"
    }

    let id: PermissionID
    let group: Group
    let title: String
    let purpose: String
    let fix: String
    let pane: PermissionPane?

    static let all: [PermissionInfo] = [
        PermissionInfo(
            id: .calendars, group: .privacy, title: "Calendars",
            purpose: "Shows your day and month, adds events you create and the meeting notices.",
            fix: "Turn on Overhead in Privacy & Security > Calendars, or use Connect on the Calendar tab.",
            pane: .privacy("Privacy_Calendars")),
        PermissionInfo(
            id: .reminders, group: .privacy, title: "Reminders",
            purpose: "Shows your tasks next to the calendar and ticks them off.",
            fix: "Turn on Overhead in Privacy & Security > Reminders, or use Connect on the Calendar tab.",
            pane: .privacy("Privacy_Reminders")),
        PermissionInfo(
            id: .fullDiskAccess, group: .privacy, title: "Full Disk Access",
            purpose: "Focus notices read the Focus state; video downloads read your browser's cookies.",
            fix: "Turn on Overhead in Privacy & Security > Full Disk Access, then reopen Overhead.",
            pane: .privacy("Privacy_AllFiles")),
        PermissionInfo(
            id: .accessibility, group: .privacy, title: "Accessibility",
            purpose: "Lets Overhead take the volume and brightness keys. Only used when key takeover is on (off by default).",
            fix: "Turn on Overhead in Privacy & Security > Accessibility.",
            pane: .privacy("Privacy_Accessibility")),
        PermissionInfo(
            id: .pasteFromOtherApps, group: .privacy, title: "Paste from Other Apps",
            purpose: "Lets the Shelf see a copied link without asking each time.",
            fix: "Set Overhead to Allow in Privacy & Security > Paste from Other Apps.",
            pane: .privacy("Privacy_Pasteboard")),
        PermissionInfo(
            id: .automationSpotify, group: .automation, title: "Spotify",
            purpose: "Reads the cover and shuffle, and plays, pauses and seeks in Spotify.",
            fix: "Turn on Spotify under Overhead in Privacy & Security > Automation.",
            pane: .privacy("Privacy_Automation")),
        PermissionInfo(
            id: .automationQuickTime, group: .automation, title: "QuickTime Player",
            purpose: "Shows and controls a video playing in QuickTime Player.",
            fix: "Turn on QuickTime Player under Overhead in Privacy & Security > Automation.",
            pane: .privacy("Privacy_Automation")),
    ] + OfficeApp.allCases.map { app in
        PermissionInfo(
            id: app.permission, group: .automation, title: app.title,
            purpose: "Lets the Shelf's Convert save \(app.title) documents as PDF.",
            fix: "Turn on \(app.title) under Overhead in Privacy & Security > Automation.",
            pane: .privacy("Privacy_Automation"))
    } + [
        PermissionInfo(
            id: .browserCookies, group: .other, title: "Browser cookies in the Keychain",
            purpose: "Video downloads use your browser's sign-in to get past sign-in walls.",
            fix: "When a download shows the Keychain prompt for your browser's Safe Storage, choose Always Allow.",
            pane: nil),
        PermissionInfo(
            id: .loginItems, group: .other, title: "Login Items",
            purpose: "Lets Overhead open at login.",
            fix: "Turn on Open at login in General, then allow Overhead in Login Items.",
            pane: .loginItems),
    ]

    static func info(_ id: PermissionID) -> PermissionInfo {
        all.first { $0.id == id }!
    }
}

/// A check that went wrong (not a "no").
struct PermissionCheckError: Error, Equatable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// One passive check. A probe never prompts, never launches a target app and never reads a
/// credential.
@MainActor
protocol PermissionProbe: AnyObject {
    func check() async throws -> PermissionState
}

// MARK: Last seen

/// Where last-seen outcomes are kept: UserDefaults in the app, memory in tests.
protocol PermissionStorage: AnyObject, Sendable {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: PermissionStorage {}

final class InMemoryPermissionStorage: PermissionStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private(set) var writes = 0

    func object(forKey key: String) -> Any? { lock.withLock { values[key] } }

    func set(_ value: Any?, forKey key: String) {
        lock.withLock {
            writes += 1
            values[key] = value
        }
    }
}

/// The last allowed or denied a feature saw for a permission without a passive check. Safe
/// from any thread: osascript runs record from their own queues.
final class PermissionLog: @unchecked Sendable {
    /// The app's log; memory under tests, so test runs never write the app's defaults.
    static let shared = PermissionLog(
        storage: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            ? InMemoryPermissionStorage() : UserDefaults.standard)

    /// The same outcome again is written at most this often.
    static let repeatInterval: TimeInterval = 60

    private let storage: PermissionStorage
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    init(storage: PermissionStorage, now: @escaping @Sendable () -> Date = { Date() }) {
        self.storage = storage
        self.now = now
    }

    private static func key(_ id: PermissionID) -> String { "permission.lastSeen.\(id.rawValue)" }

    func record(_ id: PermissionID, allowed: Bool) {
        lock.withLock {
            let at = now()
            if let last = read(id), last.allowed == allowed, at.timeIntervalSince(last.at) < Self.repeatInterval {
                return
            }
            storage.set(["allowed": allowed, "at": at.timeIntervalSinceReferenceDate], forKey: Self.key(id))
        }
    }

    func lastSeen(_ id: PermissionID) -> (allowed: Bool, at: Date)? {
        lock.withLock { read(id) }
    }

    /// A recorder for one permission, for a feature's hook.
    func recorder(_ id: PermissionID) -> @Sendable (Bool) -> Void {
        { [self] allowed in record(id, allowed: allowed) }
    }

    private func read(_ id: PermissionID) -> (allowed: Bool, at: Date)? {
        guard let entry = storage.object(forKey: Self.key(id)) as? [String: Any],
              let allowed = entry["allowed"] as? Bool,
              let at = entry["at"] as? Double else { return nil }
        return (allowed, Date(timeIntervalSinceReferenceDate: at))
    }
}

// MARK: Probes

/// Calendars or Reminders: `EKEventStore.authorizationStatus(for:)`, which never prompts.
final class CalendarPermissionProbe: PermissionProbe {
    private let status: () -> EKAuthorizationStatus

    init(status: @escaping () -> EKAuthorizationStatus) { self.status = status }

    convenience init(entity: EKEntityType,
                     read: @escaping (EKEntityType) -> EKAuthorizationStatus = { EKEventStore.authorizationStatus(for: $0) }) {
        self.init(status: { read(entity) })
    }

    func check() async throws -> PermissionState { Self.state(status()) }

    static func state(_ status: EKAuthorizationStatus) -> PermissionState {
        switch status {
        case .fullAccess: .granted
        case .writeOnly: .limited("Add only")
        case .denied, .restricted: .denied
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }
}

/// Accessibility: `AXIsProcessTrusted()`, which never prompts (only the options variant with
/// the prompt key does).
final class AccessibilityProbe: PermissionProbe {
    private let isTrusted: () -> Bool

    init(isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() }) { self.isTrusted = isTrusted }

    func check() async throws -> PermissionState { isTrusted() ? .granted : .denied }
}

/// Login Items: `SMAppService.mainApp.status`, read only.
final class LoginItemsProbe: PermissionProbe {
    private let service: LoginItemService

    init(service: LoginItemService = SMAppService.mainApp) { self.service = service }

    func check() async throws -> PermissionState {
        switch LaunchAtLogin.state(for: service.status) {
        case .on: .granted
        case .needsApproval: .waitingForApproval
        case .off: .off
        case .unavailable: .unavailable
        }
    }
}

/// Paste from Other Apps: `NSPasteboard.general.accessBehavior`, which reads the setting, not
/// the clipboard.
final class PasteboardProbe: PermissionProbe {
    private let behavior: () -> NSPasteboard.AccessBehavior

    init(behavior: @escaping () -> NSPasteboard.AccessBehavior = { NSPasteboard.general.accessBehavior }) {
        self.behavior = behavior
    }

    func check() async throws -> PermissionState {
        switch behavior() {
        case .alwaysAllow: .granted
        case .alwaysDeny: .denied
        case .ask, .default: .limited("Asks each time")
        @unknown default: .unknown
        }
    }
}

/// No passive check exists: the feature's own last attempt, or Unknown.
final class LastSeenProbe: PermissionProbe {
    private let id: PermissionID
    private let log: PermissionLog

    init(id: PermissionID, log: PermissionLog) {
        self.id = id
        self.log = log
    }

    func check() async throws -> PermissionState {
        log.lastSeen(id).map { .lastSeen(allowed: $0.allowed, at: $0.at) } ?? .unknown
    }
}

/// The system's Automation answers, behind a seam for tests.
protocol AutomationChecking: Sendable {
    /// Whether an app with the bundle id runs now; never launches it.
    @MainActor func isRunning(_ bundleID: String) -> Bool
    /// `AEDeterminePermissionToAutomateTarget` without asking the user.
    func determine(_ bundleID: String) async -> OSStatus
}

/// The real Automation check. `AEDeterminePermissionToAutomateTarget` with `askUserIfNeeded`
/// false never prompts (AEAppleEventManager.h); it needs a running target and answers
/// `procNotFound` otherwise, and it is kept off the main thread as the header asks.
struct SystemAutomationChecker: AutomationChecking {
    @MainActor func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    func determine(_ bundleID: String) async -> OSStatus {
        await Task.detached(priority: .utility) {
            let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
            guard let desc = target.aeDesc else { return OSStatus(procNotFound) }
            return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, false)
        }.value
    }
}

/// Automation for one app: the system's answer while the app runs, otherwise the last osascript
/// run's outcome, or Unknown. A target that is not running is never addressed.
final class AutomationProbe: PermissionProbe {
    private let id: PermissionID
    private let bundleID: String
    private let log: PermissionLog
    private let checker: AutomationChecking

    init(id: PermissionID, bundleID: String, log: PermissionLog,
         checker: AutomationChecking = SystemAutomationChecker()) {
        self.id = id
        self.bundleID = bundleID
        self.log = log
        self.checker = checker
    }

    func check() async throws -> PermissionState {
        let fallback = LastSeenProbe(id: id, log: log)
        guard checker.isRunning(bundleID) else { return try await fallback.check() }
        let status = await checker.determine(bundleID)
        switch Int(status) {
        case Int(noErr): return .granted
        case errAEEventNotPermitted: return .denied
        case errAEEventWouldRequireUserConsent: return .notDetermined
        case procNotFound: return try await fallback.check()
        default: throw PermissionCheckError("The system answered \(status)")
        }
    }
}

// MARK: The page model

/// The Permissions page's rows. Checks run when the page appears, when Overhead becomes active
/// again (back from System Settings) and on Retry.
@MainActor
@Observable
final class PermissionsModel {
    struct Row: Identifiable, Equatable {
        let info: PermissionInfo
        /// Nil until the first check answers.
        var state: PermissionState?

        var id: PermissionID { info.id }

        static func == (a: Row, b: Row) -> Bool { a.id == b.id && a.state == b.state }
    }

    private(set) var rows: [Row]
    @ObservationIgnored private let probes: [PermissionID: any PermissionProbe]
    @ObservationIgnored private let opener: (PermissionPane) -> Void

    init(probes: [PermissionID: any PermissionProbe],
         open: @escaping (PermissionPane) -> Void = { PermissionPane.openLive($0) }) {
        self.probes = probes
        opener = open
        rows = PermissionInfo.all.map { Row(info: $0) }
    }

    /// The app's probes, one per permission.
    static func live(log: PermissionLog = .shared,
                     automation: AutomationChecking = SystemAutomationChecker()) -> PermissionsModel {
        var probes: [PermissionID: any PermissionProbe] = [
            .calendars: CalendarPermissionProbe(entity: .event),
            .reminders: CalendarPermissionProbe(entity: .reminder),
            .fullDiskAccess: LastSeenProbe(id: .fullDiskAccess, log: log),
            .accessibility: AccessibilityProbe(),
            .pasteFromOtherApps: PasteboardProbe(),
            .automationSpotify: AutomationProbe(id: .automationSpotify, bundleID: "com.spotify.client", log: log,
                                                checker: automation),
            .automationQuickTime: AutomationProbe(id: .automationQuickTime, bundleID: "com.apple.QuickTimePlayerX", log: log,
                                                  checker: automation),
            // yt-dlp's Keychain prompt for the browser's Safe Storage, as the Shelf's runs saw it.
            .browserCookies: LastSeenProbe(id: .browserCookies, log: log),
            .loginItems: LoginItemsProbe(),
        ]
        for app in OfficeApp.allCases {
            probes[app.permission] = AutomationProbe(id: app.permission, bundleID: app.bundleID, log: log, checker: automation)
        }
        return PermissionsModel(probes: probes)
    }

    func row(_ id: PermissionID) -> Row? { rows.first { $0.id == id } }

    func refresh() async {
        for row in rows { await check(row.id) }
    }

    func retry(_ id: PermissionID) async { await check(id) }

    func open(_ id: PermissionID) {
        guard let pane = PermissionInfo.info(id).pane else { return }
        opener(pane)
    }

    private func check(_ id: PermissionID) async {
        let state: PermissionState
        if let probe = probes[id] {
            do {
                state = try await probe.check()
            } catch let error as PermissionCheckError {
                state = .failed(error.message)
            } catch {
                state = .failed(error.localizedDescription)
            }
        } else {
            state = .unknown
        }
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].state = state
    }
}
