import AppKit
import EventKit
import Foundation
import ServiceManagement
import Testing
@testable import Overhead

/// A probe that answers whatever the test sets, counting its checks.
@MainActor
final class FakePermissionProbe: PermissionProbe {
    var answer: Result<PermissionState, PermissionCheckError>
    private(set) var checks = 0

    init(_ state: PermissionState) { answer = .success(state) }
    init(failing message: String) { answer = .failure(PermissionCheckError(message)) }

    func check() async throws -> PermissionState {
        checks += 1
        return try answer.get()
    }
}

/// Answers for the Automation check: which apps run and what the system says about each.
final class FakeAutomationChecker: AutomationChecking, @unchecked Sendable {
    var running: Set<String> = []
    var answers: [String: OSStatus] = [:]
    private(set) var determined: [String] = []

    func isRunning(_ bundleID: String) -> Bool { running.contains(bundleID) }

    func determine(_ bundleID: String) async -> OSStatus {
        determined.append(bundleID)
        return answers[bundleID] ?? noErr
    }
}

@MainActor
struct PermissionsTests {
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func log(now: Date? = nil) -> (PermissionLog, Clock) {
        let clock = Clock(now ?? start)
        return (PermissionLog(storage: InMemoryPermissionStorage(), now: { clock.now }), clock)
    }

    final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    // MARK: Probes map system answers to row states

    @Test(arguments: [
        (EKAuthorizationStatus.fullAccess, PermissionState.granted),
        (.denied, .denied),
        (.restricted, .denied),
        (.notDetermined, .notDetermined),
        (.writeOnly, .limited("Add only")),
    ])
    func calendarStatusesMap(status: EKAuthorizationStatus, state: PermissionState) async throws {
        let probe = CalendarPermissionProbe(status: { status })
        #expect(try await probe.check() == state)
    }

    @Test func calendarsAndRemindersAskTheirOwnEntity() async throws {
        var asked: [EKEntityType] = []
        let answers: [EKEntityType: EKAuthorizationStatus] = [.event: .fullAccess, .reminder: .notDetermined]
        let read: (EKEntityType) -> EKAuthorizationStatus = { asked.append($0); return answers[$0]! }
        #expect(try await CalendarPermissionProbe(entity: .event, read: read).check() == .granted)
        #expect(try await CalendarPermissionProbe(entity: .reminder, read: read).check() == .notDetermined)
        #expect(asked == [.event, .reminder])
    }

    @Test func accessibilityIsTrustedOrNot() async throws {
        #expect(try await AccessibilityProbe(isTrusted: { true }).check() == .granted)
        #expect(try await AccessibilityProbe(isTrusted: { false }).check() == .denied)
    }

    @Test(arguments: [
        (SMAppService.Status.enabled, PermissionState.granted),
        (.requiresApproval, .waitingForApproval),
        (.notRegistered, .off),
        (.notFound, .unavailable),
    ])
    func loginItemsFollowTheServiceStatus(status: SMAppService.Status, state: PermissionState) async throws {
        let probe = LoginItemsProbe(service: FakeLoginItemService(status: status))
        #expect(try await probe.check() == state)
    }

    @Test(arguments: [
        (NSPasteboard.AccessBehavior.alwaysAllow, PermissionState.granted),
        (.alwaysDeny, .denied),
        (.ask, .limited("Asks each time")),
        (.default, .limited("Asks each time")),
    ])
    func pasteFromOtherAppsFollowsTheAccessBehavior(behavior: NSPasteboard.AccessBehavior, state: PermissionState) async throws {
        #expect(try await PasteboardProbe(behavior: { behavior }).check() == state)
    }

    @Test func noPassiveCheckShowsLastSeenOrUnknown() async throws {
        let (log, _) = log()
        let probe = LastSeenProbe(id: .fullDiskAccess, log: log)
        #expect(try await probe.check() == .unknown)
        log.record(.fullDiskAccess, allowed: false)
        #expect(try await probe.check() == .lastSeen(allowed: false, at: start))
    }

    @Test func automationAsksTheSystemOnlyWhileTheTargetRuns() async throws {
        let (log, _) = log()
        let checker = FakeAutomationChecker()
        let probe = AutomationProbe(id: .automationSpotify, bundleID: "com.spotify.client", log: log, checker: checker)

        #expect(try await probe.check() == .unknown)
        #expect(checker.determined.isEmpty, "a target that is not running is never addressed")

        log.record(.automationSpotify, allowed: true)
        #expect(try await probe.check() == .lastSeen(allowed: true, at: start))

        checker.running = ["com.spotify.client"]
        checker.answers["com.spotify.client"] = noErr
        #expect(try await probe.check() == .granted)
        checker.answers["com.spotify.client"] = OSStatus(errAEEventNotPermitted)
        #expect(try await probe.check() == .denied)
        checker.answers["com.spotify.client"] = OSStatus(errAEEventWouldRequireUserConsent)
        #expect(try await probe.check() == .notDetermined)
        checker.answers["com.spotify.client"] = OSStatus(procNotFound)
        #expect(try await probe.check() == .lastSeen(allowed: true, at: start), "quit between the two checks")
    }

    @Test func anUnexpectedAutomationAnswerFails() async {
        let (log, _) = log()
        let checker = FakeAutomationChecker()
        checker.running = ["com.apple.QuickTimePlayerX"]
        checker.answers["com.apple.QuickTimePlayerX"] = -50
        let probe = AutomationProbe(id: .automationQuickTime, bundleID: "com.apple.QuickTimePlayerX", log: log, checker: checker)
        await #expect(throws: PermissionCheckError.self) { try await probe.check() }
    }

    // MARK: Last seen

    @Test func lastSeenKeepsTheLatestOutcomeAndItsTime() {
        let (log, clock) = log()
        log.record(.automationSpotify, allowed: true)
        clock.now = start.addingTimeInterval(3_600)
        log.record(.automationSpotify, allowed: false)
        #expect(log.lastSeen(.automationSpotify)?.allowed == false)
        #expect(log.lastSeen(.automationSpotify)?.at == start.addingTimeInterval(3_600))
        #expect(log.lastSeen(.automationQuickTime) == nil)
    }

    @Test func aRepeatedOutcomeIsWrittenAtMostOnceAMinute() {
        let storage = InMemoryPermissionStorage()
        let clock = Clock(start)
        let log = PermissionLog(storage: storage, now: { clock.now })
        log.record(.automationSpotify, allowed: true)
        clock.now = start.addingTimeInterval(20)
        log.record(.automationSpotify, allowed: true)
        #expect(log.lastSeen(.automationSpotify)?.at == start)
        #expect(storage.writes == 1)
        clock.now = start.addingTimeInterval(90)
        log.record(.automationSpotify, allowed: true)
        #expect(log.lastSeen(.automationSpotify)?.at == start.addingTimeInterval(90))
    }

    @Test func lastSeenSurvivesANewLogOnTheSameStorage() {
        let storage = InMemoryPermissionStorage()
        PermissionLog(storage: storage, now: { start }).record(.fullDiskAccess, allowed: true)
        #expect(PermissionLog(storage: storage).lastSeen(.fullDiskAccess)?.allowed == true)
    }

    @Test(arguments: [
        (0.0, "just now"),
        (59.0, "just now"),
        (60.0, "1 min ago"),
        (45 * 60.0, "45 min ago"),
        (3_600.0, "1 h ago"),
        (23 * 3_600.0, "23 h ago"),
        (86_400.0, "1 day ago"),
        (3 * 86_400.0, "3 days ago"),
        (-30.0, "just now"),
    ])
    func agesReadShort(seconds: Double, text: String) {
        #expect(PermissionAge.text(since: start, now: start.addingTimeInterval(seconds)) == text)
    }

    @Test func labelsNameEachState() {
        let now = start.addingTimeInterval(7_200)
        #expect(PermissionState.granted.label(now: now) == "Allowed")
        #expect(PermissionState.denied.label(now: now) == "Not allowed")
        #expect(PermissionState.notDetermined.label(now: now) == "Not asked yet")
        #expect(PermissionState.waitingForApproval.label(now: now) == "Waiting for your OK")
        #expect(PermissionState.off.label(now: now) == "Off")
        #expect(PermissionState.unavailable.label(now: now) == "Unavailable")
        #expect(PermissionState.limited("Add only").label(now: now) == "Add only")
        #expect(PermissionState.lastSeen(allowed: true, at: start).label(now: now) == "Last seen: allowed 2 h ago")
        #expect(PermissionState.lastSeen(allowed: false, at: start).label(now: now) == "Last seen: denied 2 h ago")
        #expect(PermissionState.unknown.label(now: now) == "Unknown")
        #expect(PermissionState.failed("boom").label(now: now) == "Check failed")
    }

    // MARK: The page model

    @Test func everyPermissionHasARowInCatalogueOrder() {
        let model = PermissionsModel(probes: [:])
        #expect(model.rows.map(\.id) == PermissionInfo.all.map(\.id))
        #expect(Set(PermissionInfo.all.map(\.id)) == Set(PermissionID.allCases))
        #expect(model.rows.allSatisfy { $0.state == nil }, "nothing is known before the first check")
    }

    @Test func refreshFillsEveryRowFromItsProbe() async {
        let calendars = FakePermissionProbe(.granted)
        let disk = FakePermissionProbe(.lastSeen(allowed: false, at: start))
        let model = PermissionsModel(probes: [.calendars: calendars, .fullDiskAccess: disk])
        await model.refresh()
        #expect(model.row(.calendars)?.state == .granted)
        #expect(model.row(.fullDiskAccess)?.state == .lastSeen(allowed: false, at: start))
        #expect(model.row(.reminders)?.state == .unknown, "a permission without a probe is unknown")
        #expect(calendars.checks == 1)
    }

    @Test func aFailedCheckShowsRetryAndRetryChecksOnlyThatRow() async {
        let accessibility = FakePermissionProbe(failing: "no answer")
        let calendars = FakePermissionProbe(.granted)
        let model = PermissionsModel(probes: [.accessibility: accessibility, .calendars: calendars])
        await model.refresh()
        #expect(model.row(.accessibility)?.state == .failed("no answer"))
        #expect(model.row(.accessibility)?.state?.canRetry == true)
        #expect(model.row(.calendars)?.state?.canRetry == false)

        accessibility.answer = .success(.granted)
        await model.retry(.accessibility)
        #expect(model.row(.accessibility)?.state == .granted)
        #expect(accessibility.checks == 2)
        #expect(calendars.checks == 1)
    }

    @Test func openGoesToTheRowsPane() {
        var opened: [PermissionPane] = []
        let model = PermissionsModel(probes: [:], open: { opened.append($0) })
        model.open(.accessibility)
        model.open(.loginItems)
        model.open(.browserCookies)
        #expect(opened == [.privacy("Privacy_Accessibility"), .loginItems])
    }

    // MARK: Panes

    @Test func privacyPanesUseTheSettingsExtensionAnchors() {
        let base = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?"
        let expected: [PermissionID: String?] = [
            .calendars: "Privacy_Calendars",
            .reminders: "Privacy_Reminders",
            .fullDiskAccess: "Privacy_AllFiles",
            .accessibility: "Privacy_Accessibility",
            .pasteFromOtherApps: "Privacy_Pasteboard",
            .automationSpotify: "Privacy_Automation",
            .automationQuickTime: "Privacy_Automation",
            .browserCookies: nil,
        ]
        for (id, anchor) in expected {
            let info = PermissionInfo.info(id)
            #expect(info.pane?.url?.absoluteString == anchor.map { base + $0 }, "\(id)")
        }
        #expect(PermissionInfo.info(.loginItems).pane == .loginItems)
        #expect(PermissionPane.loginItems.url == nil, "Login Items opens through SMAppService")
    }

    @Test func everyRowSaysWhatItIsForAndHowToFixIt() {
        for info in PermissionInfo.all {
            #expect(!info.title.isEmpty)
            #expect(!info.purpose.isEmpty, "\(info.id)")
            #expect(!info.fix.isEmpty, "\(info.id)")
        }
    }
}
