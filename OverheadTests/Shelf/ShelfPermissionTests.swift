import Foundation
import Testing
@testable import Overhead

/// What the Shelf learns about permissions on its own, recorded for the Permissions page
///: the cookie database (Full Disk Access) and the browser's Keychain item from
/// yt-dlp runs, and Automation for each Office app from the export scripts.
@MainActor
struct ShelfPermissionTests {
    final class Outcomes: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String] = []
        func add(_ value: String) { lock.withLock { values.append(value) } }
        var all: [String] { lock.withLock { values } }
    }

    private static func text(_ outcomes: [(PermissionID, Bool)]) -> [String] {
        outcomes.map { "\($0.0.rawValue)=\($0.1)" }
    }

    // MARK: yt-dlp runs

    @Test func aBlockedCookieDatabaseIsFullDiskAccessDenied() {
        let stderr = ["ERROR: could not find chrome cookies database in \"/Users/someone/Library\""]
        #expect(Self.text(YtDlpOutput.permissionOutcomes(status: 1, stderr: stderr, browser: "chrome"))
            == ["fullDiskAccess=false"])
        let refused = ["ERROR: [Errno 1] Operation not permitted: '/Users/someone/Library/Cookies/Cookies.binarycookies'"]
        #expect(Self.text(YtDlpOutput.permissionOutcomes(status: 1, stderr: refused, browser: "safari"))
            == ["fullDiskAccess=false"])
    }

    @Test func aKeychainRefusalIsBrowserCookiesDenied() {
        let stderr = ["ERROR: Failed to decrypt with keychain password: the user cancelled"]
        #expect(Self.text(YtDlpOutput.permissionOutcomes(status: 1, stderr: stderr, browser: "brave"))
            == ["browserCookies=false"])
    }

    @Test func aRunThatReadCookiesRecordsWhatItProved() {
        #expect(Self.text(YtDlpOutput.permissionOutcomes(status: 0, stderr: [], browser: "chrome")) == ["browserCookies=true"])
        #expect(Self.text(YtDlpOutput.permissionOutcomes(status: 0, stderr: [], browser: "safari")) == ["fullDiskAccess=true"])
        #expect(YtDlpOutput.permissionOutcomes(status: 0, stderr: [], browser: "firefox").isEmpty,
                "Firefox needs neither")
    }

    @Test func aRunWithoutCookiesOrAnUnrelatedFailureRecordsNothing() {
        #expect(YtDlpOutput.permissionOutcomes(status: 0, stderr: [], browser: nil).isEmpty)
        #expect(YtDlpOutput.permissionOutcomes(status: 1, stderr: ["ERROR: Video unavailable"], browser: "chrome").isEmpty)
    }

    @Test func theDownloaderReportsItsRunsOutcome() async throws {
        let temp = try TempDir()
        let runner = FakeRunner()
        let outcomes = Outcomes()
        let downloader = YtDlpDownloader(
            runner: runner, folder: temp.url,
            locate: { .success(DownloadTools(ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
                                             ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"))) },
            cookieBrowser: { "brave" }, log: { _ in },
            onPermission: { outcomes.add("\($0.rawValue)=\($1)") }
        )
        downloader.start(URL(string: "https://example.com/v")!, options: DownloadOptions(kind: .audio),
                         probe: VideoProbe()) { _ in }
        let run = try #require(runner.runs.first)
        run.stderr("ERROR: Failed to decrypt with keychain password")
        run.exit(1)
        await drainMain()
        #expect(outcomes.all == ["browserCookies=false"])
    }

    // MARK: Office scripts

    private func exporter(_ scripts: FakeScripts, folder: URL, outcomes: Outcomes) -> OfficeExporter {
        var exporter = OfficeExporter(
            scripts: scripts, launcher: FakeLauncher(), folder: folder, queue: OfficeQueue(),
            limit: 30, slowNotice: 10, poll: .milliseconds(10)
        )
        exporter.onAutomation = { app, allowed in outcomes.add("\(app.permission.rawValue)=\(allowed)") }
        return exporter
    }

    @Test func anAnsweredExportRecordsAutomationAllowedForItsApp() async throws {
        let temp = try TempDir()
        let outcomes = Outcomes()
        for app in [OfficeApp.word, .keynote] {
            let input = try temp.file("In.\(app.fileExtension)")
            try await exporter(FakeScripts(), folder: temp.url.appendingPathComponent("Office"), outcomes: outcomes)
                .export(input, app: app, to: temp.url.appendingPathComponent("\(app).pdf")) { _ in }
        }
        #expect(Set(outcomes.all) == ["automationWord=true", "automationKeynote=true"])
    }

    @Test func aRefusedExportRecordsAutomationDenied() async throws {
        let temp = try TempDir()
        let outcomes = Outcomes()
        let scripts = FakeScripts()
        scripts.exportFailures = [.failed(code: OfficeExporter.notAllowed, message: "Not authorized to send Apple events to Numbers. (-1743)")]
        let input = try temp.file("In.numbers")
        await #expect(throws: ConversionError.self) {
            try await exporter(scripts, folder: temp.url.appendingPathComponent("Office"), outcomes: outcomes)
                .export(input, app: .numbers, to: temp.url.appendingPathComponent("out.pdf")) { _ in }
        }
        #expect(outcomes.all.contains("automationNumbers=false"))
        #expect(!outcomes.all.contains("automationNumbers=true"))
    }

    // MARK: Permissions page

    @Test func everyOfficeAppHasAnAutomationRow() {
        for app in OfficeApp.allCases {
            let info = PermissionInfo.info(app.permission)
            #expect(info.group == .automation, "\(app)")
            #expect(info.title == app.title)
            #expect(info.pane == .privacy("Privacy_Automation"))
        }
    }

    @Test func officeRowsAskTheSystemOnlyWhileTheAppRuns() async {
        let checker = FakeAutomationChecker()
        checker.running = [OfficeApp.excel.bundleID]
        checker.answers[OfficeApp.excel.bundleID] = OSStatus(errAEEventNotPermitted)
        let log = PermissionLog(storage: InMemoryPermissionStorage())
        log.record(.automationPages, allowed: true)
        let model = PermissionsModel.live(log: log, automation: checker)
        await model.refresh()
        #expect(model.row(.automationExcel)?.state == .denied)
        #expect(model.row(.automationWord)?.state == .unknown)
        if case .lastSeen(true, _)? = model.row(.automationPages)?.state {} else {
            Issue.record("Pages shows its last osascript outcome")
        }
        #expect(checker.determined.filter { $0 != OfficeApp.excel.bundleID }.allSatisfy { !OfficeApp.allCases.map(\.bundleID).contains($0) })
    }
}
